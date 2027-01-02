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
    /// The marks for the wires of each nondefault rule.
    var ruledOccupancies: [TrackOccupancy]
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
        /// The largest length of the net.
        let longest: Int64
        /// How often the price of a conflict is doubled for this net alone.
        let emphasis: Int
        let guarded: Set<Int>
        let avoidsTop: Bool
        let rule: NetRule?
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

    /// How often every price other than length is halved in one search after another until a net is short enough.
    ///
    /// The last search counts only length, so a net that is still too long has no shorter route in its order of pins.
    private static let reliefs = [0, 2, 4, 6, 8, 10, 12, 14, 16, PathSearch.Prices.onlyLength]

    /// Returns the cheapest route of a net without metal that is not too long, or else the shortest one, and its metal.
    ///
    /// - Throws: `Unreachable`, or the end of the budget.
    func connect(_ request: Request, in workspace: inout Workspace, meter: inout ExecutionBudget.Meter) throws -> (route: NetRoute, metal: NetMetal) {
        var found = (route: NetRoute(), metal: NetMetal())
        for relief in Self.reliefs {
            found.route = try route(request, relief: relief, in: &workspace, meter: &meter)
            found.metal = metal(of: found.route, net: request.net, request.rule)
            try meter.spend(found.metal.shapes.count + found.metal.surroundings.count + 1)
            if found.metal.length <= request.longest { break }
        }
        return found
    }

    /// Adds a shape to all marks, or removes it.
    mutating func mark(_ shape: MetalStore.Shape, on layer: Int, by change: Int) {
        occupancy.add(shape, on: layer, by: change)
        for index in ruledOccupancies.indices { ruledOccupancies[index].add(shape, on: layer, by: change) }
    }

    /// Adds metal that no net can move to the store and to all marks.
    mutating func fix(_ shape: MetalStore.Shape, on layer: Int) -> Int32 {
        markFixed(shape, on: layer)
        return store.insert(shape, on: layer)
    }

    mutating func markFixed(_ shape: MetalStore.Shape, on layer: Int) {
        occupancy.fix(shape, on: layer)
        for index in ruledOccupancies.indices { ruledOccupancies[index].fix(shape, on: layer) }
    }

    func metal(of route: NetRoute, net: Int32, _ rule: NetRule?) -> NetMetal {
        builder.metal(of: route, net: net, rule, store: store) { layer, rect in
            edges(on: layer, under: rect).reduce(0) { sum, edge in
                sum + (occupancy.counts[edge] > 0 ? prices.conflict : 0) + Int64(history[edge])
            }
        }
    }

    private func route(_ request: Request, relief: Int, in workspace: inout Workspace, meter: inout ExecutionBudget.Meter) throws -> NetRoute {
        let net = request.net, urgency = request.urgency, margin = margin << Int64(urgency)
        var route = NetRoute(), tree: [Int] = [], isInTree: Set<Int> = []
        var prices = prices
        // It also accepts a longer way for each conflict that it avoids, unless its length is limited.
        prices.relief = relief
        prices.emphasis = relief > 0 ? 0 : request.emphasis
        prices.guarded = request.guarded
        prices.guardPrice = 4096 * unit
        prices.topFactor = request.avoidsTop ? 8 : 0
        let first = doors(request.pins[request.order[0].pin], net: net, prices)
        for join in request.order.dropFirst() {
            let targets = doors(request.pins[join.pin], net: net, prices)
            var window = box(request.pins[join.pin]).union(box(request.pins[join.near])).expanded(x: margin, y: margin)
            // No way within the limit leaves this area.
            if relief == PathSearch.Prices.onlyLength { window = window.expanded(x: request.longest, y: request.longest) }
            var path: PathSearch.Path?, isBounded = relief == 0
            while path == nil {
                let starts = tree.isEmpty ? first.map { ($0.key, $0.value.cost) }.sorted { $0 < $1 } : tree.filter { isInside(window, $0) }.map { ($0, 0) }
                // A search over the whole window of a long connection would visit its area instead of its length.
                let corridor = !isBounded ? nil : try workspace.corridors.corridor(
                    from: starts.map { graph.point(ofNode: $0.0) }, to: targets.keys.map { graph.point(ofNode: $0) }, window: window,
                    reach: 1 << urgency - 1, tiles: tiles, viaPrice: prices.via, meter: &meter)
                path = try workspace.search.path(
                    net: net, from: starts.map { (node: $0.0, cost: $0.1) }, to: targets.mapValues(\.cost), window: corridor == nil ? window : die, corridor: corridor,
                    prices: prices, startsInTree: !tree.isEmpty, occupancy: occupancy,
                    ruled: request.rule.map { (ruledOccupancies[$0.number], $0) }, history: history, tiles: tiles, meter: &meter)
                if path == nil, corridor != nil {
                    isBounded = false
                    continue
                }
                if window.contains(die) { break }
                window = window.expanded(x: 4 * margin + window.width, y: 4 * margin + window.height)
            }
            guard let path, let start = path.nodes.first, let end = path.nodes.last, let door = targets[end] else { throw Unreachable(pin: join.pin) }
            if tree.isEmpty, let door = first[start] { route.exits.append(door.exit) }
            route.exits.append(door.exit)
            route.elements.formUnion(path.elements)
            for node in path.nodes where isInTree.insert(node).inserted { tree.append(node) }
        }
        return route
    }

    /// Returns the shortest path past the fixed metal alone.
    func shortestPath(net: Int32, from starts: [(node: Int, cost: Int64)], to targets: [Int: Int64], in workspace: inout Workspace,
                      meter: inout ExecutionBudget.Meter) throws -> PathSearch.Path? {
        var prices = prices
        prices.relief = PathSearch.Prices.onlyLength
        return try workspace.search.path(net: net, from: starts, to: targets, window: die, corridor: nil, prices: prices, startsInTree: true,
                                         occupancy: occupancy, history: history, tiles: tiles, meter: &meter)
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
