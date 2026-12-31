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
        prices = .init(via: RoutingTrace.value("V", 16) * pitch / 4, conflict: RoutingTrace.value("C", 16) * pitch / 4, jog: RoutingTrace.value("J", 2))
        unit = pitch
        margin = 20 * pitch
        maximumDetour = parameters.maximumDetour
        tiles = try TileUse(state: state, graph: graph, parameters: parameters, rules: rules, budget: budget)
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

    func run() throws {
        for job in jobs.indices { try reroute(job) }
        var changed = Array(jobs.indices)
        while !changed.isEmpty {
            let open = changed.filter(isOpen)
            changed = try raiseGuards(try negotiate(open, changed: Set(changed)).sorted())
            RoutingTrace.write("GUARDS \(changed.count)")
            for job in changed { try reroute(job) }
        }
    }

    /// Routes nets in conflict again until none is left.
    ///
    /// - Returns: `changed` with every net that was routed again.
    private func negotiate(_ first: [Int], changed: Set<Int>) throws -> Set<Int> {
        var changed = changed
        var open = Array(Set(first)).sorted(), best = open.count, idle = 0, round = 0
        while !open.isEmpty {
            round += 1
            RoutingTrace.write("round \(round) conflicts \(open.count) work \(budget.usedWork) length \(jobs.reduce(0) { $0 + $1.metal.wires.reduce(0) { $0 + $1.rect.longSide } } / 1000)")
            if open.count < best { (best, idle) = (open.count, 0) } else { idle += 1 }
            guard idle < RoutingTrace.value("I", 40) else {
                for job in open.prefix(Int(RoutingTrace.value("P", 60))) {
                    let owner = jobs[job]
                    for pin in owner.pins.indices {
                        RoutingTrace.write("PIN \(state.nets[owner.net].name) \(state.nets[owner.net].terminals[pin])")
                        for (index, access) in owner.pins[pin].accesses.enumerated() {
                            let at = graph.point(access.layer, across: access.across, at: access.at)
                            let used = owner.route.exits.contains { $0.access.terminal == pin && $0.access.across == access.across && $0.access.at == access.at && $0.access.layer == access.layer }
                            RoutingTrace.write("  ACCESS \(access.layer) \(at.x) \(at.y) nodes \(access.leaves) history \(owner.pins[pin].history[index]) \(used ? "USED" : "")")
                        }
                    }
                    for element in owner.route.elements.sorted() where RoutingTrace.value("E", 0) > 0 {
                        RoutingTrace.write("  ELEMENT \(state.nets[owner.net].name) \(graph.element(element)) owner \(occupancy.owners[element]) count \(occupancy.counts[element]) history \(history[element])")
                    }
                    RoutingTrace.write("  PRICES \(prices)")
                    remove(job)
                    for pin in jobs[job].pins where RoutingTrace.value("E", 0) > 0 {
                        for (node, door) in doors(pin, net: Int32(jobs[job].net), prices).sorted(by: { $0.key < $1.key }) {
                            let place = graph.element(node)
                            func about(_ element: Int) -> String { "\(occupancy.owners[element])/\(occupancy.counts[element])/\(history[element])" }
                            RoutingTrace.write("  DOOR \(state.nets[jobs[job].net].name) at \(door.exit.access.at) track \(door.exit.access.across) choice \(door.exit.choice) \(place) cost \(door.cost) edges \(about(node - 1)) \(about(node)) jogs \(about(graph.firstJog + node)) \(about(graph.firstJog + node - graph.layers[0].positions.count))")
                        }
                    }
                    for (layer, shape) in jobs[job].metal.shapes { occupancy.add(shape, on: layer, by: 1); jobs[job].numbers.append((layer, store.insert(shape, on: layer))) }
                    for conflict in conflicts(of: job).prefix(3) {
                        RoutingTrace.write("OPEN \(state.nets[jobs[job].net].name) \(rules.layers[conflict.layer].name) \(conflict.region) other \(conflict.net.map { state.nets[jobs[$0].net].name } ?? "fixed/self") faults \(jobs[job].metal.faults.count)")
                    }
                }
                throw failure(open)
            }
            prices.conflict = min(prices.conflict * RoutingTrace.value("G", 110) / 100, RoutingTrace.value("M", 256) * unit / 4)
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
    private func isOpen(_ job: Int) -> Bool { jobs[job].length > jobs[job].longest || !conflicts(of: job).isEmpty }

    /// Lets a net that is too long pass others at a lower price, which these then leave.
    private func shorten(_ job: Int) throws {
        guard jobs[job].relief < 40 else {
            throw Refusal(.infeasible, code: "detour", subject: state.nets[jobs[job].net].name,
                          "The net exceeds the spanning tree of its pins by more than \(maximumDetour) also on the shortest way past the fixed metal.")
        }
        jobs[job].relief += 1
    }

    private func failure(_ open: [Int]) -> Refusal {
        let names = open.prefix(8).map { state.nets[jobs[$0].net].name }.sorted().joined(separator: ", ")
        return Refusal(.infeasible, code: "unresolved_conflicts", subject: "routing",
                       "\(open.count) nets still conflict after no round improved the result: \(names).")
    }

    func results() -> [(net: Int, metal: NetMetal)] { jobs.map { ($0.net, $0.metal) } }

    private func remove(_ job: Int) {
        for (index, entry) in jobs[job].numbers.enumerated() {
            occupancy.add(jobs[job].metal.shapes[index].shape, on: entry.layer, by: -1)
            store.remove(entry.number, from: entry.layer)
        }
        if !jobs[job].numbers.isEmpty { for wire in jobs[job].metal.wires { tiles.add(wire, rules: rules, by: -1) } }
        jobs[job].numbers = []
    }

    private func reroute(_ job: Int) throws {
        remove(job)
        let net = Int32(jobs[job].net)
        jobs[job].route = try route(job, net)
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
        let order = jobs[job].order, margin = margin << Int64(min(6, jobs[job].tries / Int(RoutingTrace.value("T", 2))))
        var route = NetRoute(), tree: [Int] = [], isInTree: Set<Int> = []
        var prices = prices
        // It also accepts a longer way for each conflict that it avoids. Prices keep their proportions among each other.
        prices.relief = jobs[job].relief - min(Int(RoutingTrace.value("U", 6)), jobs[job].tries / Int(RoutingTrace.value("T", 2)))
        prices.guarded = jobs[job].guarded
        prices.guardPrice = 4096 * unit
        prices.topFactor = jobs[job].avoidsTop ? 8 : 0
        let first = doors(jobs[job].pins[order[0].pin], net: net, prices)
        for (pin, near) in order.dropFirst() {
            let targets = doors(jobs[job].pins[pin], net: net, prices)
            var window = box(jobs[job].pins[pin]).union(box(jobs[job].pins[near])).expanded(x: margin, y: margin)
            var path: PathSearch.Path?
            while path == nil {
                let starts = tree.isEmpty ? first.map { ($0.key, $0.value.cost) }.sorted { $0 < $1 } : tree.filter { isInside(window, $0) }.map { ($0, 0) }
                path = try search.path(net: net, from: starts.map { (node: $0.0, cost: $0.1) }, to: targets.mapValues(\.cost), window: window,
                                       prices: prices, startsInTree: !tree.isEmpty, occupancy: occupancy, history: history, tiles: tiles, budget: budget)
                if window.contains(state.die) { break }
                window = window.expanded(x: 4 * margin + window.width, y: 4 * margin + window.height)
            }
            if path == nil {
                for number in [near, pin] {
                    let place = jobs[job].pins[number]
                    RoutingTrace.write("PIN \(state.nets[jobs[job].net].terminals[number]) center \(place.center) accesses \(place.accesses.count)")
                    for (node, door) in doors(place, net: net, prices).sorted(by: { $0.key < $1.key }) {
                        let element = graph.element(node)
                        func about(_ element: Int) -> String { "\(occupancy.owners[element])/\(occupancy.counts[element])/\(history[element])" }
                        RoutingTrace.write("  DOOR \(door.exit.access.layer) \(door.exit.access.across) \(door.exit.access.at) leave \(door.exit.leave) \(element) edges \(about(node - 1)) \(about(node))")
                    }
                }
            }
            guard let path, let start = path.nodes.first, let end = path.nodes.last, let door = targets[end] else {
                throw Refusal(.infeasible, code: "unreachable_pin", subject: state.nets[jobs[job].net].name,
                              "Fixed metal separates pin \(state.nets[jobs[job].net].terminals[pin]) from the rest of the net on the selected layers.")
            }
            if tree.isEmpty, let door = first[start] { route.exits.append(door.exit) }
            route.exits.append(door.exit)
            route.elements.formUnion(path.elements)
            for node in path.nodes where isInTree.insert(node).inserted { tree.append(node) }
        }
        return route
    }

    private func isInside(_ window: Rect, _ node: Int) -> Bool {
        let index = graph.layer(ofNode: node), layer = graph.layers[index], offset = node - layer.firstNode
        let at = graph.point(index, track: offset / layer.positions.count, at: layer.positions[offset % layer.positions.count])
        return at.x >= window.x0 && at.x <= window.x1 && at.y >= window.y0 && at.y <= window.y1
    }

    private func box(_ pin: Pin) -> Rect {
        let points = pin.accesses.map { graph.point($0.layer, across: $0.across, at: $0.at) }
        return points.reduce(Rect(points[0].x, points[0].y, points[0].x, points[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
    }
}
