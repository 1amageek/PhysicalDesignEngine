import PhysicalDesignModel

/// Routes nets one after another and routes those that conflict again until none does.
///
/// A net can cross the metal of another one at a price. The price rises from round to round and with
/// every earlier conflict at the same place, so a net that has another way takes it.
final class RoutingNegotiation {
    struct Pin {
        var accesses: [PinAccess]
        /// How often each access took part in a conflict with each of its via masters.
        var history: [[Int64]]
        /// How often each way from an access to a node did.
        var leaveHistory: [[Int64]]
        var center: Point
        /// The area that the metal of any access can touch.
        var reach: Rect
    }

    /// A pin with an earlier pin nearby.
    struct Join {
        let pin: Int
        let near: Int
    }

    struct Job {
        /// The index of the net in the state.
        let net: Int
        var pins: [Pin]
        /// The pins in the order in which they join, each with an earlier pin nearby.
        var order: [Join] = []
        var extent: Int64 = 0
        var route = NetRoute()
        var metal = NetMetal()
        var numbers: [(layer: Int, number: Int32)] = []
        /// The antenna values and shapes of the pins, or `nil` for ports.
        var terminals: [NetAntenna.Terminal?]
        /// The number of protection cells for each pin.
        var protections: [Int: Int] = [:]
        /// The highest process layer on which wires should not leave the surroundings of a pin, and the elements that do.
        var guards: [Int: Int] = [:]
        var guarded: Set<Int> = []
        /// Whether long wires should not use the highest layer.
        var avoidsTop = false
        /// The largest length of the net.
        var longest: Int64 = 0
        /// How often the net was routed again because of a conflict.
        var tries = 0
        /// How often the net was longer than that.
        var relief = 0
        var length: Int64 { metal.wires.reduce(0) { $0 + abs($1.from.x - $1.to.x) + abs($1.from.y - $1.to.y) } }
    }

    /// The base with the protection cells inserted so far.
    var state: PhysicalState
    /// The free sites for protection cells, when the request names their master.
    var protection: ProtectionSites?
    var instanceNames: Set<String>
    /// The antenna values of the pins used so far, by master and pin.
    var pinAntennas: [String: LayeredPinAntenna] = [:]
    let rules: ProcessRules
    let budget: ExecutionBudget
    let graph: TrackGraph
    let vias: [ViaDefinition]
    let leaveMetal: LeaveMetal
    /// The metal and the prices that the searches read.
    var field: RoutingField
    private let workspaces = WorkspacePool()
    let maximumDetour: Int64
    var jobs: [Job] = []
    var jobOfNet: [Int32: Int] = [:]
    /// The number of rounds without fewer conflicts after which the search ends.
    static let patience = 40
    /// The price of a conflict after one more round or one more conflict at the same place, in percent of the last one.
    static let growthPercent: Int64 = 110
    /// The weight of the nets that are routed against the same metal, and of a long one among them.
    ///
    /// All of them see the same free tiles. Many long nets would fill the same ones.
    private static let groupWeight = 64
    private static let longWeight = Int(RoutingTrace.batch)
    private let searchCount: Int
    let unit: Int64

    init(state: PhysicalState, nets: [Int], parameters: RoutingParameters, rules: ProcessRules, budget: ExecutionBudget, searchCount: Int) throws {
        RoutingTrace.mark("init")
        self.searchCount = searchCount
        self.state = state
        self.rules = rules
        self.budget = budget
        instanceNames = Set(state.instances.map(\.name))
        protection = try parameters.protection.map { name in
            guard let master = rules.masters[name] else {
                throw Refusal.input("unknown_master", field: "parameters.protection", "The technology defines no cell \(name).",
                                    correction: "Name an antenna cell of the technology or omit the field.")
            }
            return try ProtectionSites(master, state: state, rules: rules, budget: budget)
        }
        graph = try TrackGraph(state: state, layers: parameters.layers.map(\.layer), rules: rules)
        let vias = try parameters.vias.enumerated().map { index, name in
            guard let via = rules.vias[name] else {
                throw Refusal.input("unknown_via", field: "parameters.vias[\(index)]", "The technology defines no via \(name).",
                                    correction: "Name via masters of the technology.")
            }
            return via
        }
        self.vias = vias
        let assumed = try Self.assumedVias(graph, vias, rules)
        leaveMetal = LeaveMetal(graph: graph, rules: rules, vias: assumed.map { vias[$0] })
        let first = graph.layers[0].process, last = graph.layers[graph.layers.count - 1].process
        let pitch = graph.layers.map { $0.tracks.count > 1 ? $0.tracks[1] - $0.tracks[0] : $0.width }.min() ?? 1
        unit = pitch
        maximumDetour = parameters.maximumDetour
        field = RoutingField(
            die: state.die, rules: rules, graph: graph, vias: vias, builder: NetBuilder(die: state.die, graph: graph, rules: rules, vias: vias, assumed: assumed),
            leaveMetal: leaveMetal, unit: pitch, margin: 20 * pitch,
            store: MetalStore(area: state.die, rules: rules, layers: Set(max(0, first - 2)...min(rules.layers.count - 1, last + 2))),
            occupancy: TrackOccupancy(graph: graph, vias: leaveMetal.vias, rules: rules),
            tiles: try TileUse(state: state, graph: graph, parameters: parameters, rules: rules, budget: budget),
            history: Array(repeating: 0, count: graph.elementCount), prices: .init(via: 4 * pitch, conflict: RoutingTrace.initial * pitch, jog: 2))
        RoutingTrace.mark("fixed")
        try addFixedMetal(routed: Set(nets))
        RoutingTrace.mark("jobs")
        try addJobs(nets)
        RoutingTrace.mark("jobs done")
        jobOfNet = Dictionary(uniqueKeysWithValues: jobs.enumerated().map { (Int32($1.net), $0) })
    }

    /// Returns the master of each cut layer between selected layers that needs the least room beside its tracks.
    private static func assumedVias(_ graph: TrackGraph, _ vias: [ViaDefinition], _ rules: ProcessRules) throws -> [Int] {
        try graph.layers.indices.dropLast().map { index in
            let lower = graph.layers[index], upper = graph.layers[index + 1]
            func room(_ index: Int) -> (Int64, Int64, Int) {
                let via = vias[index]
                let low = via.lower.rect, high = via.upper.rect
                let across = (lower.isHorizontal ? max(-low.y0, low.y1) : max(-low.x0, low.x1))
                    + (upper.isHorizontal ? max(-high.y0, high.y1) : max(-high.x0, high.x1))
                return (across, low.area + high.area, index)
            }
            let names = (rules.layers[lower.process].name, rules.layers[upper.process].name)
            let usable = vias.indices.filter { (vias[$0].lower.layer, vias[$0].upper.layer) == names }
            guard let best = usable.min(by: { room($0) < room($1) }) else {
                throw Refusal.input("missing_via", field: "parameters.vias", "No listed via joins \(names.0) and \(names.1).",
                                    correction: "List a via for every pair of neighboring layers.")
            }
            return best
        }
    }

    // MARK: Rounds

    /// Connects all nets.
    ///
    /// - Throws: `Refusal` with the nets without a legal connection, also when a limit ends the work.
    func run() async throws {
        do {
            try await connect()
        } catch let limit as ExecutionBudget.Exhausted {
            throw failure(jobs.indices.filter { jobs[$0].numbers.isEmpty || isOpen($0) }, .exhaustedLimit, code: "exhausted_limit", subject: "limits.\(limit.limit)",
                          "The limit \(limit.limit) of \(limit.value) ended the work after \(limit.used).")
        }
    }

    private func connect() async throws {
        try await reroute(Array(jobs.indices))
        var changed = Array(jobs.indices)
        while !changed.isEmpty {
            let open = changed.filter(isOpen)
            changed = try raiseGuards(try await negotiate(open, changed: Set(changed)).sorted())
            try await reroute(changed)
        }
        RoutingTrace.mark("vias")
        try preferVias()
        RoutingTrace.mark("end")
    }

    /// Routes nets in conflict again until none is left.
    ///
    /// - Returns: `changed` with every net that was routed again.
    private func negotiate(_ first: [Int], changed: Set<Int>) async throws -> Set<Int> {
        var changed = changed
        var open = Array(Set(first)).sorted(), best = open.count, idle = 0, round = 0, before = Int.max / 200
        while !open.isEmpty {
            round += 1
            RoutingTrace.mark("round")
            if RoutingTrace.isVerbose {
                let now = Set(open), old = RoutingTrace.last
                let kind = { (jobs: Set<Int>) in "big \(jobs.filter { self.isWide($0) && self.jobs[$0].pins.count >= 9 }.count) wide \(jobs.filter { self.isWide($0) && self.jobs[$0].pins.count < 9 }.count) small \(jobs.filter { !self.isWide($0) }.count)" }
                RoutingTrace.write("OPENS still \(kind(now.intersection(old))) broken \(kind(now.subtracting(old))) solved \(kind(old.subtracting(now)))")
                RoutingTrace.write("LEVELS [nets, longer um, clean, partners] \(RoutingTrace.levels.sorted { $0.key < $1.key })")
                (RoutingTrace.last, RoutingTrace.levels) = (now, [:])
            }
            if RoutingTrace.isVerbose { RoutingTrace.write("AFTER [nets, clean, conflicts, partners, unpriced] \(RoutingTrace.after.sorted { $0.key < $1.key })"); RoutingTrace.after = [:] }
            RoutingTrace.write("BATCH \(RoutingTrace.batches) discarded \(RoutingTrace.discarded) kept \(RoutingTrace.kept)")
            RoutingTrace.write("round \(round) conflicts \(open.count) work \(budget.usedWork) length \(jobs.reduce(0) { $0 + $1.metal.wires.reduce(0) { $0 + $1.rect.longSide } } / 1000)")
            if RoutingTrace.isVerbose {
                var layers: [String: Int] = [:], places: [Int: Int] = [:], kinds: [String: Int] = [:]
                for job in open {
                    var seen: Set<String> = []
                    for c in conflicts(of: job) {
                        if seen.insert(rules.layers[c.layer].name).inserted { layers[rules.layers[c.layer].name, default: 0] += 1 }
                        if seen.count == 1 { places[Int(c.region.y0 * 24 / state.die.height) * 24 + Int(c.region.x0 * 24 / state.die.width), default: 0] += 1 }
                    }
                    kinds["pins \(min(9, jobs[job].pins.count)) extent \(String(jobs[job].extent / unit).count)", default: 0] += 1
                }
                for (index, layer) in field.tiles.layers.enumerated() {
                    var bins = Array(repeating: 0, count: 14)
                    for (used, free) in zip(field.tiles.use[index], layer.free) where free > 0 { bins[min(13, Int(used * 10 / free))] += 1 }
                    let first = field.graph.layers[index].firstNode, last = first + field.graph.layers[index].tracks.count * field.graph.layers[index].positions.count
                    var steps = Array(repeating: 0, count: 10), sum: Int64 = 0
                    for element in first..<last { let h = Int64(field.history[element]); sum += h / unit; if h > 0 { steps[min(9, String(h / unit, radix: 4).count)] += 1 } }
                    RoutingTrace.write("HIST \(rules.layers[layer.process].name) \(steps) sum \(sum) elements \(last - first) price \(field.prices.conflict / unit)")
                    RoutingTrace.write("USE \(rules.layers[layer.process].name) \(bins) total \(field.tiles.use[index].reduce(0, +) * 100 / max(1, layer.free.reduce(0, +)))%")
                }
                let big = open.filter { jobs[$0].pins.count >= 9 && isWide($0) }
                var hist: [Int: Int] = [:], with: [String: Int] = [:], keptPart = 0, all = 0, none = 0, layersOf: [String: Int] = [:]
                for job in big {
                    let own = conflicts(of: job), kept = reusableRoute(of: job, own)
                    hist[min(12, own.count), default: 0] += 1
                    if kept.elements.isEmpty { none += 1 }
                    keptPart += kept.elements.count; all += jobs[job].route.elements.count
                    for c in own { with[c.net.map { jobs[$0].pins.count >= 9 && isWide($0) ? "big" : "small" } ?? (c.reach == 0 ? "tile/fault" : "fixed"), default: 0] += 1; layersOf[rules.layers[c.layer].name, default: 0] += 1 }
                }
                RoutingTrace.write("BIG \(big.count) of \(jobs.indices.filter { jobs[$0].pins.count >= 9 && isWide($0) }.count) conflicts/net \(hist.sorted { $0 < $1 }) with \(with) kept \(keptPart * 100 / max(1, all))% none \(none) layers \(layersOf.sorted { $0 < $1 }) pins \(big.reduce(0) { $0 + jobs[$1].pins.count } / max(1, big.count)) length \(big.reduce(0) { $0 + jobs[$1].length } / 1000)")
                for (index, layer) in field.tiles.layers.enumerated() {
                    RoutingTrace.write("UMAP \(rules.layers[layer.process].name)")
                    let grid = field.tiles.tiles, lines = layer.free.count / grid.columns
                    for y in (0..<24).reversed() {
                        RoutingTrace.write("UMAP " + (0..<24).map { x in
                            var used: Int64 = 0, free: Int64 = 0
                            for line in (y * lines / 24)..<((y + 1) * lines / 24) { for column in (x * grid.columns / 24)..<((x + 1) * grid.columns / 24) {
                                used += field.tiles.use[index][line * grid.columns + column]; free += layer.free[line * grid.columns + column]
                            } }
                            let text = String(free > 0 ? used * 100 / free : 0)
                            return String(repeating: " ", count: max(0, 4 - text.count)) + text
                        }.joined())
                    }
                }
                if open.count < 30 {
                    for job in open {
                        let own = conflicts(of: job)
                        RoutingTrace.write("WHO \(state.nets[jobs[job].net].name) tries \(jobs[job].tries) pins \(jobs[job].pins.count) len \(jobs[job].length / 1000)/\(jobs[job].longest / 1000) n \(own.count) " + own.prefix(3).map { "\(rules.layers[$0.layer].name) \($0.region.x0),\($0.region.y0),\($0.region.x1),\($0.region.y1) with \($0.net.map { state.nets[jobs[$0].net].name } ?? ($0.reach == 0 ? "tile" : "fixed"))" }.joined(separator: "; "))
                    }
                }
                RoutingTrace.write("LAYERS \(layers.sorted { $0 < $1 }) KINDS \(kinds.sorted { $0 < $1 })")
                for y in (0..<24).reversed() { RoutingTrace.write("MAP " + (0..<24).map { String(places[y * 24 + $0] ?? 0) }.map { String(repeating: " ", count: max(0, 5 - $0.count)) + $0 }.joined()) }
            }
            if RoutingTrace.isOpenShown, open.count < 6 {
                for job in open {
                    if round == 45, state.nets[jobs[job].net].name == "n129" {
                        var prices = field.prices; prices.relief = 0
                        for (node, door) in field.doors(jobs[job].pins[0], net: Int32(jobs[job].net), prices).sorted(by: { $0.key < $1.key }) {
                            RoutingTrace.write("DOOR \(node) at \(graph.point(ofNode: node)) layer \(door.exit.leave.layer) turn \(door.exit.leave.turn) cost \(door.cost / unit) history \(field.history[node] / Int32(unit)) used \(field.occupancy.counts[node])")
                        }
                        RoutingTrace.write("PRICE \(field.prices.conflict / unit) unit \(unit) accesses \(jobs[job].pins[0].accesses.map { ($0.at, $0.across, $0.layer) }) histories \(jobs[job].pins[0].leaveHistory.map { $0.map { $0 / unit } }) relief \(jobs[job].relief)")
                        for layer in 0..<3 { let process = rules.layerIndex(["m1", "m2", "m3"][layer])!
                            var seen: [Rect] = []
                            field.store.forEachConflict(of: .init(rect: Rect(27200, 3000, 28800, 4300), net: -99, width: 100, statedSpacing: nil, instance: -99), on: process) { seen.append($0.rect); RoutingTrace.write("NEAR \(layer + 1) \($0.net) \($0.isFixed) \($0.rect)"); return true }
                        }
                    }
                    let own = conflicts(of: job)
                    RoutingTrace.write("SEE \(round) \(state.nets[jobs[job].net].name) tries \(jobs[job].tries) leaves " + jobs[job].route.exits.map { "\($0.access.at),\($0.access.across)>\($0.leave.layer):\($0.leave.turn),\($0.leave.position)" }.prefix(3).joined(separator: " ") + " n \(own.count) " + own.prefix(3).map { "\(rules.layers[$0.layer].name) \($0.region.x0),\($0.region.y0),\($0.region.x1),\($0.region.y1) with \($0.net.map { state.nets[jobs[$0].net].name } ?? ($0.reach == 0 ? "tile" : "fixed"))" }.joined(separator: "; "))
                }
            }
            if open.count < best { (best, idle) = (open.count, 0) } else { idle += 1 }
            guard idle < Self.patience else {
                throw failure(open, .unresolved, code: "unresolved_conflicts", subject: "routing", "No round of the last \(Self.patience) improved the result.")
            }
            if RoutingTrace.fade < 100, open.count * 100 < before * RoutingTrace.progress { // fades
                let fade = Int32(RoutingTrace.fade)
                for index in field.history.indices where field.history[index] > 0 { field.history[index] = Int32(Int64(field.history[index]) * Int64(fade) / 100) }
                for job in jobs.indices { for pin in jobs[job].pins.indices {
                    for index in jobs[job].pins[pin].history.indices { for k in jobs[job].pins[pin].history[index].indices { jobs[job].pins[pin].history[index][k] = jobs[job].pins[pin].history[index][k] * Int64(fade) / 100 } }
                    for index in jobs[job].pins[pin].leaveHistory.indices { for k in jobs[job].pins[pin].leaveHistory[index].indices { jobs[job].pins[pin].leaveHistory[index][k] = jobs[job].pins[pin].leaveHistory[index][k] * Int64(fade) / 100 } }
                } }
            }
            before = open.count
            field.prices.conflict = min(field.prices.conflict * RoutingTrace.growth / 100, 64 * unit)
            // A net without another way can only move its neighbors, so these take their turn in the same round.
            var queue = JobQueue(open), queued = Set(open), touched = queued, waiting: [Attempt] = []
            while !queue.isEmpty || !waiting.isEmpty {
                for (job, places) in queue.next(Self.groupWeight - waiting.reduce(0) { $0 + weight(of: $1.job) }, weight: weight, besides: Set(waiting.flatMap(\.places)), places: places) where isOpen(job) {
                    let conflicts = conflicts(of: job)
                    raiseHistory(of: job, conflicts)
                    if RoutingTrace.isVerbose { RoutingTrace.before[job] = jobs[job].length }
                    waiting.append(Attempt(job: job, kept: reusableRoute(of: job, conflicts), places: places))
                    if jobs[job].length > jobs[job].longest { try shorten(job) }
                    jobs[job].tries += 1
                }
                let connected = try await connect(&waiting)
                changed.formUnion(connected)
                for job in connected {
                    if RoutingTrace.isVerbose {
                        let level = min(6, (jobs[job].tries) / RoutingTrace.period)
                        RoutingTrace.levels[level, default: [0, 0, 0, 0]][0] += 1
                        RoutingTrace.levels[level]![1] += Int(jobs[job].length - (RoutingTrace.before[job] ?? 0)) / 1000
                        let left = conflicts(of: job)
                        RoutingTrace.levels[level]![2] += left.isEmpty ? 1 : 0
                        RoutingTrace.levels[level]![3] += Set(left.compactMap(\.net)).count
                        let own = conflicts(of: job), kind = (isWide(job) ? (jobs[job].pins.count >= 9 ? "big" : "wide") : "small")
                        RoutingTrace.after[kind, default: [0, 0, 0, 0, 0]][0] += 1
                        if own.isEmpty { RoutingTrace.after[kind]![1] += 1 }
                        RoutingTrace.after[kind]![2] += own.count
                        RoutingTrace.after[kind]![3] += Set(own.compactMap(\.net)).count
                        // How much of the net lies on elements that metal of others marks.
                        RoutingTrace.after[kind]![4] += own.filter { c in !jobs[job].route.elements.contains { field.occupancy.counts[$0] > 1 && field.metal(of: $0, on: c.layer).contains { $0.overlaps(c.metal) } } }.count
                    }
                    for conflict in conflicts(of: job) {
                        guard let other = conflict.net else { continue }
                        touched.insert(other)
                        if queued.insert(other).inserted { queue.append(other) }
                    }
                }
            }
            open = touched.sorted().filter(isOpen)
        }
        return changed
    }

    /// Whether a net breaks a rule, uses a tile beyond its limit or is too long.
    func isOpen(_ job: Int) -> Bool { jobs[job].length > jobs[job].longest || !conflicts(of: job).isEmpty }

    /// Lets a net that is too long pass others at a lower price, which these then leave.
    private func shorten(_ job: Int) throws {
        guard jobs[job].relief < 40 else {
            throw Refusal(.infeasible, code: "detour", subject: state.nets[jobs[job].net].name,
                          "The net exceeds the spanning tree of its pins by more than \(maximumDetour) also on the shortest way past the fixed metal.", nets: [state.nets[jobs[job].net].name])
        }
        jobs[job].relief += 1
    }

    /// Returns the refusal that names the open nets and the tiles in which they found no free track.
    private func failure(_ open: [Int], _ reason: Refusal.Reason, code: String, subject: String, _ message: String) -> Refusal {
        let names = open.map { state.nets[jobs[$0].net].name }.sorted()
        for job in open.prefix(4) where RoutingTrace.isOpenShown { RoutingTrace.write("OPEN \(state.nets[jobs[job].net]) exits \(jobs[job].route.exits.map { ($0.access, $0.leave) }) wires \(jobs[job].metal.wires.map { "\($0.layer) \($0.rect)" }) vias \(jobs[job].metal.vias.map(\.at)) patches \(jobs[job].metal.patches) faults \(jobs[job].metal.faults) conflicts \(conflicts(of: job))") }
        var tiles: Set<LayerRect> = []
        for job in open {
            for conflict in conflicts(of: job) {
                field.tiles.tiles.forEachTile(overlapping: conflict.region) { tile, _ in tiles.insert(LayerRect(rules.layers[conflict.layer].name, field.tiles.tiles.rect(column: tile % field.tiles.tiles.columns, line: tile / field.tiles.tiles.columns))) }
            }
        }
        return Refusal(reason, code: code, subject: subject, "\(names.count) nets are not connected. \(message)", nets: names, tiles: tiles.sorted())
    }

    func results() -> [(net: Int, metal: NetMetal)] { jobs.map { ($0.net, $0.metal) } }

    func remove(_ job: Int) {
        for (index, entry) in jobs[job].numbers.enumerated() {
            field.occupancy.add(jobs[job].metal.shapes[index].shape, on: entry.layer, by: -1)
            field.store.remove(entry.number, from: entry.layer)
        }
        if !jobs[job].numbers.isEmpty { for wire in jobs[job].metal.wires { field.tiles.add(wire, rules: rules, by: -1) } }
        jobs[job].numbers = []
    }

    /// Routes nets again.
    private func reroute(_ nets: [Int]) async throws {
        var queue = JobQueue(nets), waiting: [Attempt] = []
        while !queue.isEmpty || !waiting.isEmpty {
            waiting += queue.next(Self.groupWeight - waiting.reduce(0) { $0 + weight(of: $1.job) }, weight: weight, besides: Set(waiting.flatMap(\.places)), places: places)
                .map { Attempt(job: $0.job, kept: NetRoute(), places: $0.places) }
            _ = try await connect(&waiting)
        }
    }

    /// A net that waits for its route, with the connections that keep their place.
    private struct Attempt {
        let job: Int
        let kept: NetRoute
        /// The tiles in which it competes with others.
        let places: [Int]
    }

    /// Returns the tiles of the pins of a net, or all between them when they lie close together, and those of its conflicts.
    private func places(of job: Int) -> [Int] {
        let grid = field.tiles.tiles
        var found: [Int] = []
        func add(_ rect: Rect) { grid.forEachTile(overlapping: rect) { tile, _ in found.append(tile) } }
        if isWide(job) { for pin in jobs[job].pins { add(pin.reach) } } else { add(area(of: job)) }
        if !jobs[job].numbers.isEmpty { for conflict in conflicts(of: job) { add(conflict.region) } }
        return found
    }

    /// Routes nets at the same time against the metal of all others and then adds their metal in order.
    ///
    /// These nets do not see each other, so several can take the same free way. The first one gets it. The others stay
    /// in `waiting` and look again.
    ///
    /// - Returns: The nets that got their metal, at least the first one.
    private func connect(_ waiting: inout [Attempt]) async throws -> [Int] {
        guard !waiting.isEmpty else { return [] }
        for attempt in waiting { remove(attempt.job) }
        let found = try await routes(waiting.map(request))
        var connected: [Int] = [], rest: [Attempt] = [], owners: Set<Int32> = []
        for (attempt, result) in zip(waiting, found) {
            let job = attempt.job
            try budget.spend(Int(result.work))
            do {
                let (route, metal) = try result.found.get()
                guard !meets(owners, metal) else {
                    rest.append(attempt)
                    continue
                }
                jobs[job].route = route
                add(metal, to: job)
                owners.insert(Int32(jobs[job].net))
                connected.append(job)
            } catch let error as RoutingField.Unreachable {
                let net = state.nets[jobs[job].net]
                throw Refusal(.infeasible, code: "unreachable_pin", subject: net.name,
                              "Fixed metal separates pin \(net.terminals[error.pin]) from the rest of the net on the selected layers.", nets: [net.name])
            }
        }
        RoutingTrace.discarded += rest.count; RoutingTrace.batches += 1; RoutingTrace.kept += connected.count
        waiting = rest
        return connected
    }

    /// Returns whether metal is too close to that of some nets.
    private func meets(_ owners: Set<Int32>, _ metal: NetMetal) -> Bool {
        guard !owners.isEmpty else { return false }
        return metal.shapes.contains { layer, shape in
            var isFound = false
            field.store.forEachConflict(of: shape, on: layer) { other in
                isFound = owners.contains(other.net)
                return !isFound
            }
            return isFound
        }
    }

    private struct Outcome: Sendable {
        let found: Result<(route: NetRoute, metal: NetMetal), any Error>
        let work: Int64
    }

    /// Returns one outcome for each request. They do not depend on the number of searches at a time.
    private func routes(_ requests: [RoutingField.Request]) async throws -> [Outcome] {
        let field = field, workspaces = workspaces, budget = budget
        @Sendable func outcome(_ request: RoutingField.Request) -> Outcome {
            var meter = budget.meter()
            let found = Result { try workspaces.withWorkspace(for: field) { try field.connect(request, in: &$0, meter: &meter) } }
            return Outcome(found: found, work: meter.used)
        }
        if requests.count == 1 { return [outcome(requests[0])] }
        var outcomes: [Outcome?] = Array(repeating: nil, count: requests.count)
        await withTaskGroup(of: (Int, Outcome).self) { group in
            var next = 0
            func start() {
                guard next < requests.count else { return }
                let index = next, request = requests[next]
                next += 1
                group.addTask { (index, outcome(request)) }
            }
            for _ in 0..<searchCount { start() }
            while let (index, outcome) = await group.next() {
                outcomes[index] = outcome
                start()
            }
        }
        return outcomes.compactMap { $0 }
    }

    private func area(of job: Int) -> Rect { jobs[job].pins.dropFirst().reduce(jobs[job].pins[0].reach) { $0.union($1.reach) } }

    /// Whether the pins of a net lie in more than a few neighboring tiles.
    func isWide(_ job: Int) -> Bool {
        let all = area(of: job)
        return max(all.width, all.height) > 4 * field.tiles.tiles.side
    }

    private func weight(of job: Int) -> Int { isWide(job) ? Self.longWeight : 1 }

    func urgency(of job: Int) -> Int { min(RoutingTrace.cap, jobs[job].tries / RoutingTrace.period) }

    private func request(_ attempt: Attempt) -> RoutingField.Request {
        let urgency = urgency(of: attempt.job), job = jobs[attempt.job]
        return .init(net: Int32(job.net), pins: job.pins, order: job.order, urgency: urgency, relief: job.relief, emphasis: min(RoutingTrace.capPrice, job.tries / RoutingTrace.pricePeriod), guarded: job.guarded, avoidsTop: job.avoidsTop, kept: attempt.kept)
    }

    /// Adds the metal of a route to a net, which has none.
    func add(_ metal: NetMetal, to job: Int) {
        jobs[job].metal = metal
        for (layer, shape) in metal.shapes {
            field.occupancy.add(shape, on: layer, by: 1)
            jobs[job].numbers.append((layer, field.store.insert(shape, on: layer)))
        }
        for wire in metal.wires { field.tiles.add(wire, rules: rules, by: 1) }
    }
}
