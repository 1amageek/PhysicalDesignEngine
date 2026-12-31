import PhysicalDesignModel

/// The metal of the design and the prices that the search for one net reads.
///
/// Only the negotiation changes a field. Searches for several nets read copies of the same state, so they can run
/// at the same time and their results do not depend on their order.
struct RoutingField: Sendable {
    let die: Rect
    let rules: ProcessRules
    let graph: TrackGraph
    let vias: [ViaDefinition]
    let builder: NetBuilder
    let leaveMetal: LeaveMetal
    let unit: Int64
    let margin: Int64
    var store: MetalStore
    var occupancy: TrackOccupancy
    var tiles: TileUse
    /// What earlier conflicts add to the price of each element.
    var history: [Int32]
    var prices: PathSearch.Prices

    /// What a search needs to know about its net.
    struct Request: Sendable {
        let net: Int32
        let pins: [RoutingNegotiation.Pin]
        let order: [RoutingNegotiation.Join]
        /// How far a net that keeps its conflicts looks for ways around them.
        let urgency: Int
        let relief: Int
        /// How often the price of a conflict is doubled for this net alone.
        let emphasis: Int
        let guarded: Set<Int>
        let avoidsTop: Bool
        /// The connections that keep their place.
        let kept: NetRoute
    }

    /// The memory that one search uses at a time.
    struct Workspace: Sendable {
        fileprivate var search: PathSearch
        fileprivate var corridors: CorridorSearch
    }

    func workspace() -> Workspace {
        Workspace(search: PathSearch(graph: graph, vias: leaveMetal.vias, rules: rules), corridors: CorridorSearch(tiles: tiles))
    }

    /// The pin that no way inside the die reaches.
    struct Unreachable: Error {
        let pin: Int
    }

    /// Returns the cheapest route of a net without metal, and its metal.
    ///
    /// - Throws: `Unreachable`, or the end of the budget.
    func connect(_ request: Request, in workspace: inout Workspace, meter: inout ExecutionBudget.Meter) throws -> (route: NetRoute, metal: NetMetal) {
        let route = try route(request, in: &workspace, meter: &meter)
        let metal = metal(of: route, net: request.net)
        try meter.spend(metal.shapes.count + 1)
        return (route, metal)
    }

    func metal(of route: NetRoute, net: Int32) -> NetMetal {
        builder.metal(of: route, net: net, store: store) { layer, rect in
            edges(on: layer, under: rect).reduce(0) { sum, edge in
                sum + (occupancy.counts[edge] > 0 ? prices.conflict : 0) + Int64(history[edge])
            }
        }
    }

    private func route(_ request: Request, in workspace: inout Workspace, meter: inout ExecutionBudget.Meter) throws -> NetRoute {
        let net = request.net, urgency = request.urgency, margin = margin << Int64(urgency)
        let parts = request.kept.parts(in: graph)
        var route = request.kept, tree: [Int] = [], isInTree: Set<Int> = [], isJoined = parts.nodes.map { _ in false }, partOfNode: [Int: Int] = [:]
        for (part, nodes) in parts.nodes.enumerated() { for node in nodes { partOfNode[node] = part } }
        func join(_ part: Int) {
            isJoined[part] = true
            for node in parts.nodes[part] where isInTree.insert(node).inserted { tree.append(node) }
        }
        var prices = prices
        // It also accepts a longer way for each conflict that it avoids. Prices keep their proportions among each other.
        prices.relief = request.relief - request.emphasis
        prices.guarded = request.guarded
        prices.guardPrice = 4096 * unit
        prices.topFactor = request.avoidsTop ? 8 : 0
        var first: [Int: Door] = [:]
        if let part = parts.partOfPin[request.order[0].pin] { join(part) } else { first = doors(request.pins[request.order[0].pin], net: net, prices) }
        var next = 1
        while next < request.order.count {
            let pin = request.order[next]
            if let part = parts.partOfPin[pin.pin], isJoined[part] {
                next += 1
                continue
            }
            let targets = parts.partOfPin[pin.pin] == nil ? doors(request.pins[pin.pin], net: net, prices) : [:]
            var window = box(request.pins[pin.pin]).union(box(request.pins[pin.near])).expanded(x: margin, y: margin)
            var path: PathSearch.Path?, isBounded = RoutingTrace.reach >= 0
            while path == nil {
                let starts = tree.isEmpty ? first.map { ($0.key, $0.value.cost) }.sorted { $0 < $1 } : tree.filter { isInside(window, $0) }.map { ($0, 0) }
                // A path ends at the first part that it meets.
                var ends = targets.mapValues(\.cost)
                for (part, nodes) in parts.nodes.enumerated() where !isJoined[part] { for node in nodes where isInside(window, node) { ends[node] = 0 } }
                // A search over the whole window of a long connection would visit its area instead of its length.
                let corridor = !isBounded ? nil : try workspace.corridors.corridor(
                    from: starts.map { graph.point(ofNode: $0.0) }, to: ends.keys.map { graph.point(ofNode: $0) }, window: window,
                    reach: Int(RoutingTrace.reach + 1) << urgency - 1, tiles: tiles, viaPrice: prices.via, meter: &meter)
                path = try workspace.search.path(
                    net: net, from: starts.map { (node: $0.0, cost: $0.1) }, to: ends, window: corridor == nil ? window : die, corridor: corridor,
                    prices: prices, startsInTree: !tree.isEmpty, occupancy: occupancy, history: history, tiles: tiles, meter: &meter)
                if path == nil, corridor != nil {
                    isBounded = false
                    continue
                }
                if window.contains(die) { break }
                window = window.expanded(x: 4 * margin + window.width, y: 4 * margin + window.height)
            }
            guard let path, let start = path.nodes.first, let end = path.nodes.last else { throw Unreachable(pin: pin.pin) }
            if tree.isEmpty, let door = first[start] { route.exits.append(door.exit) }
            route.elements.formUnion(path.elements)
            for node in path.nodes where isInTree.insert(node).inserted { tree.append(node) }
            if let part = partOfNode[end], !isJoined[part] {
                join(part)
            } else if let door = targets[end] {
                route.exits.append(door.exit)
                next += 1
            }
        }
        return route
    }

    private func isInside(_ window: Rect, _ node: Int) -> Bool {
        let at = graph.point(ofNode: node)
        return at.x >= window.x0 && at.x <= window.x1 && at.y >= window.y0 && at.y <= window.y1
    }

    func box(_ pin: RoutingNegotiation.Pin) -> Rect {
        let points = pin.accesses.map { graph.point($0.layer, across: $0.across, at: $0.at) }
        return points.reduce(Rect(points[0].x, points[0].y, points[0].x, points[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
    }
}
