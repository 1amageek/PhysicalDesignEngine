import PhysicalDesignModel

/// Routes nets one after another and routes those that conflict again until none does.
///
/// A net can cross the metal of another one at a price. The price rises from round to round and with
/// every earlier conflict at the same place, so a net that has another way takes it.
final class RoutingNegotiation {
    private struct Pin {
        var accesses: [PinAccess]
        /// How often each access took part in a conflict with each of its via masters.
        var history: [[Int64]]
        /// How often each way from an access to a node did.
        var leaveHistory: [[Int64]]
        var center: Point
        /// The area that the metal of any access can touch.
        var reach: Rect
    }

    private struct Job {
        /// The index of the net in the state.
        let net: Int
        var pins: [Pin]
        /// The pins in the order in which they join, each with an earlier pin nearby.
        var order: [(pin: Int, near: Int)]
        let extent: Int64
        var route = NetRoute()
        var metal = NetMetal()
        var numbers: [(layer: Int, number: Int32)] = []
    }

    private let state: PhysicalState
    private let rules: ProcessRules
    private let budget: ExecutionBudget
    private let graph: TrackGraph
    private let vias: [ViaDefinition]
    private let builder: NetBuilder
    private var search: PathSearch
    private var store: MetalStore
    private var occupancy: TrackOccupancy
    /// What earlier conflicts add to the price of each element.
    private var history: [Int32]
    private var jobs: [Job] = []
    private var prices: PathSearch.Prices
    private let margin: Int64
    private let unit: Int64

    init(state: PhysicalState, nets: [Int], parameters: RoutingParameters, rules: ProcessRules, budget: ExecutionBudget) throws {
        self.state = state
        self.rules = rules
        self.budget = budget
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
        search = PathSearch(graph: graph, vias: assumed.map { vias[$0] }, rules: rules)
        occupancy = TrackOccupancy(graph: graph, vias: assumed.map { vias[$0] }, rules: rules)
        history = Array(repeating: 0, count: graph.elementCount)
        let first = graph.layers[0].process, last = graph.layers[graph.layers.count - 1].process
        store = MetalStore(area: state.die, rules: rules, layers: Set(max(0, first - 2)...min(rules.layers.count - 1, last + 2)))
        let pitch = graph.layers.map { $0.tracks.count > 1 ? $0.tracks[1] - $0.tracks[0] : $0.width }.min() ?? 1
        prices = .init(via: RoutingTrace.value("V", 16) * pitch / 4, conflict: RoutingTrace.value("C", 16) * pitch / 4, jog: RoutingTrace.value("J", 2))
        unit = pitch
        margin = 20 * pitch
        try addFixedMetal(routed: Set(nets))
        try addJobs(nets)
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

    // MARK: Fixed metal and pins

    private func fix(_ layer: Int?, _ rect: Rect, net: Int32, instance: Int = -1, condition: ProcessRules.Master.SpacingCondition? = nil) {
        guard let layer, store.holds(layer) else { return }
        var shape = MetalStore.Shape(rect: rect, net: net, width: rect.shortSide, statedSpacing: nil, instance: Int32(instance), isFixed: true)
        switch condition {
        case .minimumSpacing(let value): shape.statedSpacing = value
        case .effectiveWidth(let value): shape.width = value
        case nil: break
        }
        store.insert(shape, on: layer)
        occupancy.fix(shape, on: layer)
    }

    private func addFixedMetal(routed: Set<Int>) throws {
        var owner: [Terminal: Int32] = [:]
        for (index, net) in state.nets.enumerated() {
            try budget.spend(net.terminals.count + 1)
            for terminal in net.terminals { owner[terminal] = Int32(index) }
        }
        let none = MetalStore.noNet
        for port in state.ports {
            for shape in port.shapes { fix(rules.layerIndex(shape.layer), shape.rect, net: owner[.port(port.name)] ?? none, instance: state.instances.count) }
        }
        for (index, instance) in state.instances.enumerated() {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try budget.spend(master.obstructions.count + master.pins.reduce(1) { $0 + $1.shapes.count })
            for pin in master.pins {
                let net = owner[.pin(instance: instance.name, pin: pin.name)] ?? none
                for shape in pin.shapes { fix(rules.layerIndex(shape.layer), master.place(shape.rect, at: pose), net: net, instance: index) }
            }
            for obstruction in master.obstructions {
                fix(rules.layerIndex(obstruction.shape.layer), master.place(obstruction.shape.rect, at: pose), net: none, instance: index,
                    condition: obstruction.condition)
            }
        }
        for blockage in state.blockages { if let layer = blockage.layer { fix(rules.layerIndex(layer), blockage.rect, net: none) } }
        let definitions = rules.vias.merging(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func fixVias(_ placed: [PhysicalState.Via], net: Int32) {
            for via in placed {
                guard let definition = definitions[via.definition] else { continue }
                fix(rules.layerIndex(definition.lower.layer), definition.lower.rect.offset(by: via.at), net: net)
                fix(rules.layerIndex(definition.upper.layer), definition.upper.rect.offset(by: via.at), net: net)
                for cut in definition.cuts { fix(rules.layerIndex(definition.cutLayer), cut.offset(by: via.at), net: net) }
            }
        }
        for net in state.supplyNets {
            try budget.spend(net.shapes.count + net.vias.count)
            for shape in net.shapes { fix(rules.layerIndex(shape.layer), shape.rect, net: none) }
            fixVias(net.vias, net: none)
        }
        for (index, net) in state.nets.enumerated() where !routed.contains(index) {
            for wire in net.wires { fix(rules.layerIndex(wire.layer), wire.rect, net: Int32(index)) }
            for patch in net.patches { fix(rules.layerIndex(patch.layer), patch.rect, net: Int32(index)) }
            fixVias(net.vias, net: Int32(index))
        }
    }

    private func addJobs(_ nets: [Int]) throws {
        let ports = Dictionary(uniqueKeysWithValues: state.ports.map { ($0.name, $0) })
        let instances = Dictionary(uniqueKeysWithValues: state.instances.map { ($0.name, $0) })
        let largestVia = vias.flatMap { [$0.lower.rect, $0.upper.rect] }.flatMap { [-$0.x0, -$0.y0, $0.x1, $0.y1] }.max() ?? 0
        let finder = PinAccessFinder(graph: graph, rules: rules, vias: vias, store: store)
        for net in nets {
            var pins: [Pin] = []
            for (index, terminal) in state.nets[net].terminals.enumerated() {
                var shapes: [LayerRect] = [], name = ""
                switch terminal {
                case .port(let port):
                    shapes = ports[port]?.shapes ?? []
                    name = "port \(port)"
                case .pin(let instance, let pin):
                    name = "\(instance)/\(pin)"
                    if let instance = instances[instance], let pose = instance.pose, let master = rules.masters[instance.master],
                       let pin = master.pins.first(where: { $0.name == pin }) {
                        shapes = pin.shapes.map { LayerRect($0.layer, master.place($0.rect, at: pose)) }
                    }
                }
                guard let center = NetPins.center(of: shapes) else {
                    throw Refusal(.infeasible, code: "unplaced_pin", subject: state.nets[net].name, "The pin \(name) has no position.")
                }
                let found = finder.accesses(terminal: index, net: Int32(net), shapes: shapes.compactMap { shape in
                    rules.layerIndex(shape.layer).map { ($0, shape.rect) }
                })
                try budget.spend(found.count + 1)
                guard !found.isEmpty else {
                    throw Refusal(.infeasible, code: "pin_access", subject: state.nets[net].name,
                                  "No track of the selected layers reaches the pin \(name) with a listed via.")
                }
                let places = found.map { graph.point($0.layer, track: $0.track, at: $0.at) }
                let reach = places.dropFirst().reduce(Rect(places[0].x, places[0].y, places[0].x, places[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
                    .expanded(x: largestVia + 2 * unit, y: largestVia + 2 * unit)
                pins.append(Pin(accesses: found, history: found.map { Array(repeating: 0, count: max(1, $0.vias.count)) }, leaveHistory: found.map { Array(repeating: 0, count: $0.leaves.count) }, center: Point(center.x / 2, center.y / 2), reach: reach))
            }
            let xs = pins.map(\.center.x), ys = pins.map(\.center.y)
            let extent = (xs.max() ?? 0) - (xs.min() ?? 0) + (ys.max() ?? 0) - (ys.min() ?? 0)
            jobs.append(Job(net: net, pins: pins, order: Self.order(pins.map(\.center)), extent: extent))
        }
        // Short nets have the fewest ways, so they choose first.
        jobs.sort { ($0.extent, $0.pins.count, $0.pins[0].center, $0.net) < ($1.extent, $1.pins.count, $1.pins[0].center, $1.net) }
    }

    /// Orders pins from the one nearest to the middle outward along a spanning tree.
    private static func order(_ centers: [Point]) -> [(pin: Int, near: Int)] {
        let box = centers.reduce(Rect(centers[0].x, centers[0].y, centers[0].x, centers[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
        func distance(_ a: Point, _ b: Point) -> Int64 { abs(a.x - b.x) + abs(a.y - b.y) }
        let first = centers.indices.min { (distance(centers[$0], box.center), centers[$0], $0) < (distance(centers[$1], box.center), centers[$1], $1) } ?? 0
        var neighbors = Array(repeating: [Int](), count: centers.count)
        for (a, b) in NetTrees.connections(of: centers) {
            neighbors[a].append(b)
            neighbors[b].append(a)
        }
        // The nearest pin that borders the tree joins next.
        var order = [(pin: first, near: first)], seen = Set([first]), heap = MinimumHeap()
        var near = Array(repeating: first, count: centers.count)
        func open(_ pin: Int) {
            for other in neighbors[pin] where !seen.contains(other) {
                near[other] = pin
                heap.push(.init(total: distance(centers[pin], centers[other]), cost: 0, node: Int32(other)))
            }
        }
        open(first)
        while let next = heap.pop() {
            guard seen.insert(Int(next.node)).inserted else { continue }
            order.append((Int(next.node), near[Int(next.node)]))
            open(Int(next.node))
        }
        return order
    }

    // MARK: Rounds

    func run() throws {
        for job in jobs.indices { try reroute(job) }
        var open = jobs.indices.filter { !conflicts(of: $0).isEmpty }, best = open.count, idle = 0, round = 0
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
                            let at = graph.point(access.layer, track: access.track, at: access.at)
                            let used = owner.route.exits.contains { $0.access.terminal == pin && $0.access.track == access.track && $0.access.at == access.at && $0.access.layer == access.layer }
                            RoutingTrace.write("  ACCESS \(access.layer) \(at.x) \(at.y) nodes \(access.leaves) history \(owner.pins[pin].history[index]) \(used ? "USED" : "")")
                        }
                    }
                    for element in owner.route.elements.sorted() where RoutingTrace.value("E", 0) > 0 {
                        RoutingTrace.write("  ELEMENT \(state.nets[owner.net].name) \(graph.element(element)) owner \(occupancy.owners[element]) count \(occupancy.counts[element]) history \(history[element])")
                    }
                    RoutingTrace.write("  PRICES \(prices)")
                    remove(job)
                    for pin in jobs[job].pins where RoutingTrace.value("E", 0) > 0 {
                        for (node, door) in doors(pin, net: Int32(jobs[job].net)).sorted(by: { $0.key < $1.key }) {
                            let place = graph.element(node)
                            func about(_ element: Int) -> String { "\(occupancy.owners[element])/\(occupancy.counts[element])/\(history[element])" }
                            RoutingTrace.write("  DOOR \(state.nets[jobs[job].net].name) at \(door.exit.access.at) track \(door.exit.access.track) choice \(door.exit.choice) \(place) cost \(door.cost) edges \(about(node - 1)) \(about(node)) jogs \(about(graph.firstJog + node)) \(about(graph.firstJog + node - graph.layers[0].positions.count))")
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
                let found = conflicts(of: job)
                guard !found.isEmpty else { continue }
                raiseHistory(of: job, found)
                try reroute(job)
                for conflict in conflicts(of: job) {
                    guard let other = conflict.net else { continue }
                    touched.insert(other)
                    if queued.insert(other).inserted { queue.append(other) }
                }
            }
            open = touched.sorted().filter { !conflicts(of: $0).isEmpty }
        }
    }

    private func failure(_ open: [Int]) -> Refusal {
        let names = open.prefix(8).map { state.nets[jobs[$0].net].name }.sorted().joined(separator: ", ")
        return Refusal(.infeasible, code: "unresolved_conflicts", subject: "routing",
                       "\(open.count) nets still conflict after no round improved the result: \(names).")
    }

    func results() -> [(net: Int, metal: NetMetal)] { jobs.map { ($0.net, $0.metal) } }

    private struct Conflict {
        let layer: Int
        let region: Rect
        /// The metal of this net that is too close.
        let metal: Rect
        /// The metal of the other net, and the distance that it needs.
        let other: Rect
        let reach: Int64
        /// The job of the other net, when it can move.
        let net: Int?
    }

    private var jobOfNet: [Int32: Int] = [:]

    private func conflicts(of job: Int) -> [Conflict] {
        if jobOfNet.isEmpty { for (index, job) in jobs.enumerated() { jobOfNet[Int32(job.net)] = index } }
        var found = jobs[job].metal.faults.map { Conflict(layer: $0.layer, region: $0.region, metal: $0.region, other: $0.region, reach: 0, net: nil) }
        for (layer, shape) in jobs[job].metal.shapes {
            store.forEachConflict(of: shape, on: layer) { other in
                let reach = MetalStore.spacing(shape, other, on: rules.layers[layer])
                if let region = other.rect.expanded(x: reach, y: reach).intersection(shape.rect) {
                    found.append(Conflict(layer: layer, region: region, metal: shape.rect, other: other.rect, reach: reach, net: other.isFixed ? nil : jobOfNet[other.net]))
                }
                return true
            }
        }
        return found
    }

    /// Returns the price of a place after one more conflict. It grows faster where conflicts repeat.
    private func raised(_ price: Int64) -> Int64 { min(price * RoutingTrace.value("K", 110) / 100 + RoutingTrace.value("H", 2) * unit / 4, 1_000_000 * unit) }

    /// Raises the prices on both sides of each conflict.
    private func raiseHistory(of job: Int, _ conflicts: [Conflict]) {
        func raise(_ job: Int, _ layer: Int, _ own: Rect, _ region: Rect) {
            // Metal that closes a gap follows from what lies around it.
            if !raiseHistory(of: job, on: layer, near: region, metal: own) { _ = raiseHistory(of: job, on: layer, near: own.expanded(x: 1, y: 1), metal: own) }
        }
        for conflict in conflicts {
            raise(job, conflict.layer, conflict.metal, conflict.other.expanded(x: conflict.reach, y: conflict.reach))
            if let other = conflict.net { raise(other, conflict.layer, conflict.other, conflict.metal.expanded(x: conflict.reach, y: conflict.reach)) }
        }
    }

    /// Raises the price of what a net uses inside `region`, and of every access of its pins that would meet it there.
    private func raiseHistory(of job: Int, on layer: Int, near region: Rect, metal own: Rect) -> Bool {
        var isRaised = false
        func raise(_ element: Int) { isRaised = true; history[element] = Int32(raised(Int64(history[element]))) }
        for element in jobs[job].route.elements where metal(of: element, on: layer).contains(where: { $0.overlaps(region) }) { raise(element) }
        // Metal that only brings a wire to its least area lies beyond the elements of the route.
        for element in edges(on: layer, under: own) where !jobs[job].route.elements.contains(element) {
            if metal(of: element, on: layer).contains(where: { $0.overlaps(region) }) { raise(element) }
        }
        for (number, pin) in jobs[job].pins.enumerated() where pin.reach.overlaps(region) {
            for (index, access) in pin.accesses.enumerated() {
                if graph.layers[access.layer].process == layer {
                    for (choice, leave) in access.leaves.enumerated() where leave.length > 0 {
                        let isNear = graph.metal(access.layer, track: access.track, at: access.at, leave: leave).contains { $0.overlaps(region) }
                        guard isNear else { continue }
                        isRaised = isRaised || jobs[job].route.exits.contains { $0.access.terminal == number && ($0.access.track, $0.access.at) == (access.track, access.at) && ($0.leave.track, $0.leave.position) == (leave.track, leave.position) }
                        jobs[job].pins[number].leaveHistory[index][choice] = raised(pin.leaveHistory[index][choice])
                    }
                }
                let at = graph.point(access.layer, track: access.track, at: access.at)
                for choice in pin.history[index].indices {
                    let isNear: Bool
                    if access.vias.isEmpty {
                        isNear = graph.layers[access.layer].process == layer && graph.metal(access.layer, track: access.track, from: access.at, to: access.at).overlaps(region)
                    } else {
                        let via = vias[access.vias[choice]]
                        isNear = rules.layerIndex(via.lower.layer) == layer && via.lower.rect.offset(by: at).overlaps(region)
                            || rules.layerIndex(via.upper.layer) == layer && via.upper.rect.offset(by: at).overlaps(region)
                            || rules.layerIndex(via.cutLayer) == layer && via.cuts.contains { $0.offset(by: at).overlaps(region) }
                    }
                    guard isNear else { continue }
                    isRaised = isRaised || jobs[job].route.exits.contains { $0.access.terminal == number && ($0.access.track, $0.access.at, $0.choice) == (access.track, access.at, choice) }
                    jobs[job].pins[number].history[index][choice] = raised(pin.history[index][choice])
                }
            }
        }
        return isRaised
    }

    /// Returns the edges of a process layer whose center lines lie inside a rectangle.
    private func edges(on process: Int, under rect: Rect) -> [Int] {
        guard let index = graph.layers.firstIndex(where: { $0.process == process }) else { return [] }
        let layer = graph.layers[index]
        let across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1), along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
        let first = max(0, layer.positions.firstIndex(atLeast: along.0) - 1), end = min(layer.positions.count - 1, layer.positions.firstIndex(atLeast: along.1))
        let tracks = layer.tracks.firstIndex(atLeast: across.0)..<layer.tracks.firstIndex(atLeast: across.1 + 1)
        return tracks.flatMap { track in (first..<max(first, end)).map { graph.node(index, track: track, position: $0) } }
    }

    /// Returns the metal of an element on a process layer.
    private func metal(of element: Int, on layer: Int) -> [Rect] {
        switch graph.element(element) {
        case .edge(let index, let track, let position):
            let place = graph.layers[index]
            return place.process == layer ? [graph.metal(index, track: track, from: place.positions[position], to: place.positions[position + 1])] : []
        case .jog(let index, let track, let position):
            let place = graph.layers[index]
            return place.process == layer ? [graph.crossMetal(index, at: place.positions[position], from: place.tracks[track], to: place.tracks[track + 1])] : []
        case .via(let index, _, _):
            let at = graph.point(ofVia: element - graph.nodeCount), via = vias[builder.assumed[index]]
            if graph.layers[index].process == layer { return [via.lower.rect.offset(by: at)] }
            if graph.layers[index + 1].process == layer { return [via.upper.rect.offset(by: at)] }
            return rules.layerIndex(via.cutLayer) == layer ? via.cuts.map { $0.offset(by: at) } : []
        }
    }

    private func remove(_ job: Int) {
        for (index, entry) in jobs[job].numbers.enumerated() {
            occupancy.add(jobs[job].metal.shapes[index].shape, on: entry.layer, by: -1)
            store.remove(entry.number, from: entry.layer)
        }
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
        try budget.spend(jobs[job].metal.shapes.count + 1)
    }

    /// An access as a start or end of a path.
    private struct Door {
        let exit: NetRoute.Exit
        let cost: Int64
    }

    /// Returns the nodes through which a pin can be left, with the cheapest access for each.
    private func doors(_ pin: Pin, net: Int32) -> [Int: Door] {
        var doors: [Int: Door] = [:]
        for (index, access) in pin.accesses.enumerated() {
            let point = graph.point(access.layer, track: access.track, at: access.at)
            // The master in a conflict is priced like a track, so a neighbor in the way of the others moves in turn.
            var choice = 0, least = Int64.max
            for number in pin.history[index].indices where least > 0 {
                let isFree = access.vias.isEmpty || isViaFree(vias[access.vias[number]], at: point, net: net)
                let price = pin.history[index][number] + (isFree ? 0 : prices.conflict)
                if price < least { (choice, least) = (number, price) }
            }
            let base = least + (access.isInside ? 0 : prices.via / 4)
                + (access.vias.isEmpty ? 0 : prices.via)
            for (number, leave) in access.leaves.enumerated() {
                var cost = base + leave.length + pin.leaveHistory[index][number]
                if leave.length > 0 {
                    let process = graph.layers[access.layer].process
                    for metal in graph.metal(access.layer, track: access.track, at: access.at, leave: leave) {
                        let shape = MetalStore.Shape(rect: metal, net: net, width: metal.shortSide, statedSpacing: nil, instance: -1)
                        if !store.isFree(shape, on: process) { cost += prices.conflict }
                    }
                }
                let node = graph.node(access.layer, track: leave.track, position: leave.position)
                if let present = doors[node], present.cost <= cost { continue }
                doors[node] = Door(exit: .init(access: access, leave: leave, choice: choice), cost: cost)
            }
        }
        return doors
    }

    private func isViaFree(_ via: ViaDefinition, at point: Point, net: Int32) -> Bool {
        func isFree(_ rect: Rect, _ name: String) -> Bool {
            guard let layer = rules.layerIndex(name) else { return false }
            return store.isFree(.init(rect: rect.offset(by: point), net: net, width: rect.shortSide, statedSpacing: nil, instance: -1), on: layer)
        }
        return isFree(via.lower.rect, via.lower.layer) && isFree(via.upper.rect, via.upper.layer) && via.cuts.allSatisfy { isFree($0, via.cutLayer) }
    }

    private func route(_ job: Int, _ net: Int32) throws -> NetRoute {
        let order = jobs[job].order
        var route = NetRoute(), tree: [Int] = [], isInTree: Set<Int> = []
        let first = doors(jobs[job].pins[order[0].pin], net: net)
        for (pin, near) in order.dropFirst() {
            let targets = doors(jobs[job].pins[pin], net: net)
            var window = box(jobs[job].pins[pin]).union(box(jobs[job].pins[near])).expanded(x: margin, y: margin)
            var path: PathSearch.Path?
            while path == nil {
                let starts = tree.isEmpty ? first.map { ($0.key, $0.value.cost) }.sorted { $0 < $1 } : tree.filter { isInside(window, $0) }.map { ($0, 0) }
                path = try search.path(net: net, from: starts.map { (node: $0.0, cost: $0.1) }, to: targets.mapValues(\.cost), window: window,
                                       prices: prices, startsInTree: !tree.isEmpty, occupancy: occupancy, history: history, budget: budget)
                if window.contains(state.die) { break }
                window = window.expanded(x: 4 * margin + window.width, y: 4 * margin + window.height)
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
        let points = pin.accesses.map { graph.point($0.layer, track: $0.track, at: $0.at) }
        return points.reduce(Rect(points[0].x, points[0].y, points[0].x, points[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
    }
}
