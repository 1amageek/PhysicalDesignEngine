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

    struct Job {
        /// The index of the net in the state.
        let net: Int
        var pins: [Pin]
        /// The pins in the order in which they join, each with an earlier pin nearby.
        var order: [(pin: Int, near: Int)] = []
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
    let builder: NetBuilder
    let leaveMetal: LeaveMetal
    var search: PathSearch
    private var corridors: CorridorSearch
    var store: MetalStore
    var occupancy: TrackOccupancy
    var tiles: TileUse
    let maximumDetour: Int64
    /// What earlier conflicts add to the price of each element.
    var history: [Int32]
    var jobs: [Job] = []
    var jobOfNet: [Int32: Int] = [:]
    var prices: PathSearch.Prices
    let margin: Int64
    /// The number of rounds without fewer conflicts after which the search ends.
    static let patience = 40
    /// The price of a conflict after one more round or one more conflict at the same place, in percent of the last one.
    static let growthPercent: Int64 = 110
    let unit: Int64

    init(state: PhysicalState, nets: [Int], parameters: RoutingParameters, rules: ProcessRules, budget: ExecutionBudget) throws {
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
        builder = NetBuilder(die: state.die, graph: graph, rules: rules, vias: vias, assumed: assumed)
        leaveMetal = LeaveMetal(graph: graph, rules: rules, vias: assumed.map { vias[$0] })
        search = PathSearch(graph: graph, vias: assumed.map { vias[$0] }, rules: rules)
        occupancy = TrackOccupancy(graph: graph, vias: assumed.map { vias[$0] }, rules: rules)
        history = Array(repeating: 0, count: graph.elementCount)
        let first = graph.layers[0].process, last = graph.layers[graph.layers.count - 1].process
        store = MetalStore(area: state.die, rules: rules, layers: Set(max(0, first - 2)...min(rules.layers.count - 1, last + 2)))
        let pitch = graph.layers.map { $0.tracks.count > 1 ? $0.tracks[1] - $0.tracks[0] : $0.width }.min() ?? 1
        prices = .init(via: 4 * pitch, conflict: 4 * pitch, jog: 2)
        unit = pitch
        margin = 20 * pitch
        maximumDetour = parameters.maximumDetour
        tiles = try TileUse(state: state, graph: graph, parameters: parameters, rules: rules, budget: budget)
        corridors = CorridorSearch(tiles: tiles)
        try addFixedMetal(routed: Set(nets))
        try addJobs(nets)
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
    func run() throws {
        do {
            try connect()
        } catch let limit as ExecutionBudget.Exhausted {
            throw failure(jobs.indices.filter { jobs[$0].numbers.isEmpty || isOpen($0) }, .exhaustedLimit, code: "exhausted_limit", subject: "limits.\(limit.limit)",
                          "The limit \(limit.limit) of \(limit.value) ended the work after \(limit.used).")
        }
    }

    var heavy: [(Int, String)] = []
    var roundNumber = 0, stats: [String: [Int]] = [:]
    private func connect() throws {
        defer { for (key, s) in stats.sorted(by: { $0.key < $1.key }) { RoutingTrace.write("STAT \(key) \(s)") } }
        for job in jobs.indices { try reroute(job) }
        if RoutingTrace.isFirstOnly {
            for (visits, line) in heavy.sorted(by: { $0.0 > $1.0 }).prefix(25) { RoutingTrace.write("HEAVY \(visits) \(line)") }
            RoutingTrace.write("HEAVYSUM \(heavy.reduce(0) { $0 + $1.0 }) of \(heavy.count)")
            throw Refusal(.infeasible, code: "trace", subject: "trace", "trace")
        }
        var changed = Array(jobs.indices)
        while !changed.isEmpty {
            let open = changed.filter(isOpen)
            changed = try raiseGuards(try negotiate(open, changed: Set(changed)).sorted())
            for job in changed { try reroute(job) }
        }
        try preferVias()
    }

    /// Routes nets in conflict again until none is left.
    ///
    /// - Returns: `changed` with every net that was routed again.
    private func negotiate(_ first: [Int], changed: Set<Int>) throws -> Set<Int> {
        var changed = changed
        var open = Array(Set(first)).sorted(), best = open.count, idle = 0, round = 0
        while !open.isEmpty {
            round += 1
            roundNumber += 1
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
                RoutingTrace.write("LAYERS \(layers.sorted { $0 < $1 }) KINDS \(kinds.sorted { $0 < $1 })")
                for y in (0..<24).reversed() { RoutingTrace.write("MAP " + (0..<24).map { String(places[y * 24 + $0] ?? 0) }.map { String(repeating: " ", count: max(0, 5 - $0.count)) + $0 }.joined()) }
            }
            if open.count < best { (best, idle) = (open.count, 0) } else { idle += 1 }
            guard idle < Self.patience else {
                throw failure(open, .unresolved, code: "unresolved_conflicts", subject: "routing", "No round of the last \(Self.patience) improved the result.")
            }
            prices.conflict = min(prices.conflict * Self.growthPercent / 100, 64 * unit)
            // A net without another way can only move its neighbors, so these take their turn in the same round.
            var queue = open, next = 0, queued = Set(open), touched = queued
            while next < queue.count {
                let job = queue[next]
                next += 1
                guard isOpen(job) else { continue }
                raiseHistory(of: job, conflicts(of: job))
                if jobs[job].length > jobs[job].longest { try shorten(job) }
                jobs[job].tries += 1
                try reroute(job)
                changed.insert(job)
                for conflict in conflicts(of: job) {
                    guard let other = conflict.net else { continue }
                    touched.insert(other)
                    if queued.insert(other).inserted { queue.append(other) }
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
        for job in open.prefix(4) where RoutingTrace.isVerbose { RoutingTrace.write("OPEN \(state.nets[jobs[job].net]) exits \(jobs[job].route.exits.map { ($0.access, $0.leave) }) wires \(jobs[job].metal.wires.map { "\($0.layer) \($0.rect)" }) vias \(jobs[job].metal.vias.map(\.at)) patches \(jobs[job].metal.patches) faults \(jobs[job].metal.faults) conflicts \(conflicts(of: job))") }
        var tiles: Set<LayerRect> = []
        for job in open {
            for conflict in conflicts(of: job) {
                self.tiles.tiles.forEachTile(overlapping: conflict.region) { tile, _ in tiles.insert(LayerRect(rules.layers[conflict.layer].name, self.tiles.tiles.rect(column: tile % self.tiles.tiles.columns, line: tile / self.tiles.tiles.columns))) }
            }
        }
        return Refusal(reason, code: code, subject: subject, "\(names.count) nets are not connected. \(message)", nets: names, tiles: tiles.sorted())
    }

    func results() -> [(net: Int, metal: NetMetal)] { jobs.map { ($0.net, $0.metal) } }

    func remove(_ job: Int) {
        for (index, entry) in jobs[job].numbers.enumerated() {
            occupancy.add(jobs[job].metal.shapes[index].shape, on: entry.layer, by: -1)
            store.remove(entry.number, from: entry.layer)
        }
        if !jobs[job].numbers.isEmpty { for wire in jobs[job].metal.wires { tiles.add(wire, rules: rules, by: -1) } }
        jobs[job].numbers = []
    }

    private func reroute(_ job: Int) throws {
        remove(job)
        jobs[job].route = try route(job, Int32(jobs[job].net))
        try place(job)
    }

    /// Adds the metal of the route of a net, which has none.
    func place(_ job: Int) throws {
        let net = Int32(jobs[job].net)
        jobs[job].metal = builder.metal(of: jobs[job].route, net: net, store: store) { layer, rect in
            edges(on: layer, under: rect).reduce(0) { sum, edge in
                sum + (occupancy.counts[edge] > 0 ? prices.conflict : 0) + Int64(history[edge])
            }
        }
        for (layer, shape) in jobs[job].metal.shapes {
            occupancy.add(shape, on: layer, by: 1)
            jobs[job].numbers.append((layer, store.insert(shape, on: layer)))
        }
        for wire in jobs[job].metal.wires { tiles.add(wire, rules: rules, by: 1) }
        try budget.spend(jobs[job].metal.shapes.count + 1)
    }

    private func route(_ job: Int, _ net: Int32) throws -> NetRoute {
        // A net that keeps its conflicts looks for ways farther around them.
        let urgency = min(6, jobs[job].tries / 2)
        let order = jobs[job].order, margin = margin << Int64(urgency)
        var route = NetRoute(), tree: [Int] = [], isInTree: Set<Int> = []
        var prices = prices
        // It also accepts a longer way for each conflict that it avoids. Prices keep their proportions among each other.
        prices.relief = jobs[job].relief - urgency
        prices.guarded = jobs[job].guarded
        prices.guardPrice = 4096 * unit
        prices.topFactor = jobs[job].avoidsTop ? 8 : 0
        let first = doors(jobs[job].pins[order[0].pin], net: net, prices)
        for (pin, near) in order.dropFirst() {
            let targets = doors(jobs[job].pins[pin], net: net, prices)
            var window = box(jobs[job].pins[pin]).union(box(jobs[job].pins[near])).expanded(x: margin, y: margin)
            var path: PathSearch.Path?, isBounded = RoutingTrace.reach >= 0
            while path == nil {
                let starts = tree.isEmpty ? first.map { ($0.key, $0.value.cost) }.sorted { $0 < $1 } : tree.filter { isInside(window, $0) }.map { ($0, 0) }
                // A search over the whole window of a long connection would visit its area instead of its length.
                let corridor = !isBounded ? nil : try corridors.corridor(from: starts.map { graph.point(ofNode: $0.0) }, to: targets.keys.map { graph.point(ofNode: $0) }, window: window,
                                                                         reach: Int(RoutingTrace.reach + 1) << urgency - 1, tiles: tiles, viaPrice: prices.via, budget: budget)
                (search.statPush, search.statPop, search.statStale, search.statVisit) = (0, 0, 0, 0)
                path = try search.path(net: net, from: starts.map { (node: $0.0, cost: $0.1) }, to: targets.mapValues(\.cost), window: window, corridor: corridor,
                                       prices: prices, startsInTree: !tree.isEmpty, occupancy: occupancy, history: history, tiles: tiles, budget: budget)
                let key = "phase \(roundNumber == 0 ? "first" : roundNumber < 4 ? "early" : "late") extent \(String(Int((Double(max(1, jobs[job].extent)) / Double(unit)).rounded(.down)).description.count)) urgency \(urgency)"
                stats[key, default: Array(repeating: 0, count: 8)].withUnsafeMutableBufferPointer { s in
                    s[0] += 1; s[1] += path == nil ? 1 : 0; s[2] += search.statPush; s[3] += search.statPop; s[4] += search.statStale; s[5] += search.statVisit
                    s[6] += path?.nodes.count ?? 0; s[7] += path.map { p in max(0, starts.count) } ?? 0
                }
                if roundNumber == 0, search.statVisit > 200_000 {
                    heavy.append((search.statVisit, "\(state.nets[jobs[job].net].name) pins \(jobs[job].pins.count) window \(window.width / unit)x\(window.height / unit) starts \(starts.count) targets \(targets.count) nodes \(path?.nodes.count ?? -1) distance \(box(jobs[job].pins[pin]).center) \(box(jobs[job].pins[near]).center) push \(search.statPush)"))
                }
                if path == nil, corridor != nil {
                    isBounded = false
                    continue
                }
                if window.contains(state.die) { break }
                window = window.expanded(x: 4 * margin + window.width, y: 4 * margin + window.height)
            }
            guard let path, let start = path.nodes.first, let end = path.nodes.last, let door = targets[end] else {
                throw Refusal(.infeasible, code: "unreachable_pin", subject: state.nets[jobs[job].net].name,
                              "Fixed metal separates pin \(state.nets[jobs[job].net].terminals[pin]) from the rest of the net on the selected layers.", nets: [state.nets[jobs[job].net].name])
            }
            if tree.isEmpty, let door = first[start] { route.exits.append(door.exit) }
            route.exits.append(door.exit)
            route.elements.formUnion(path.elements)
            for node in path.nodes where isInTree.insert(node).inserted { tree.append(node) }
        }
        return route
    }

    private func isInside(_ window: Rect, _ node: Int) -> Bool {
        let at = graph.point(ofNode: node)
        return at.x >= window.x0 && at.x <= window.x1 && at.y >= window.y0 && at.y <= window.y1
    }

    private func box(_ pin: Pin) -> Rect {
        let points = pin.accesses.map { graph.point($0.layer, across: $0.across, at: $0.at) }
        return points.reduce(Rect(points[0].x, points[0].y, points[0].x, points[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
    }
}
