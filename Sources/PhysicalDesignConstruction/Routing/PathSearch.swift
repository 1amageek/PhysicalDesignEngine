import PhysicalDesignModel

/// Finds the cheapest path through a track graph from a set of nodes to one of several targets.
struct PathSearch {
    /// What a via and a conflict cost, in database units of wire.
    struct Prices {
        var via: Int64
        var conflict: Int64
        /// The price of a jog relative to its length.
        var jog: Int64
        /// How many times the prices of conflicts are halved for a net that must take a shorter way.
        var relief = 0
        /// Elements that the net should not use, and their price.
        var guarded: Set<Int> = []
        var guardPrice: Int64 = 0
        /// What a wire on the highest layer costs beyond its length, relative to it.
        var topFactor: Int64 = 0
    }

    private let graph: TrackGraph
    /// For each layer, the distance between the ends of a wire that has the least area.
    private let leastRuns: [Int64]
    private struct Place {
        var cost: Int64 = 0
        /// The search that reached the node, and the search that can end there.
        var stamp: Int32 = 0
        var target: Int32 = 0
        /// How the node was reached: 0 from a start, 1 and 2 along the track upward and downward, 3 from the layer below, 4 from
        /// above, 5 and 6 from the track before and after.
        var arrival: UInt8 = 0
    }

    private var places: [Place]
    private var stamp: Int32 = 0
    private var heap = MinimumHeap()

    init(graph: TrackGraph, vias: [ViaDefinition], rules: ProcessRules) {
        self.graph = graph
        leastRuns = graph.layers.enumerated().map { index, layer in
            // The metal of the vias counts, so a stack can need no wire at all.
            let pad = max(index < vias.count ? vias[index].lower.rect.area : 0, index > 0 ? vias[index - 1].upper.rect.area : 0)
            return max(0, ((rules.layers[layer.process].minimumArea ?? 0) - pad + layer.width - 1) / layer.width)
        }
        places = Array(repeating: Place(), count: graph.nodeCount)
    }

    /// A path from its start to its target.
    struct Path {
        var nodes: [Int]
        /// The elements between the nodes, as `TrackOccupancy` numbers them.
        var elements: [Int]
    }

    /// - Parameters:
    ///   - starts: Nodes with the cost to reach them.
    ///   - targets: Nodes with the cost to end there.
    ///   - window: The area that the path cannot leave.
    ///   - startsInTree: Whether the starts already have metal with the least area.
    /// - Returns: The path, or `nil` when no path exists inside the window.
    mutating func path(net: Int32, from starts: [(node: Int, cost: Int64)], to targets: [Int: Int64], window: Rect, prices: Prices, startsInTree: Bool,
              occupancy: borrowing TrackOccupancy, history: [Int32], tiles: TileUse, budget: ExecutionBudget) throws -> Path? {
        stamp += 1
        heap.removeAll()
        guard var goal = targets.keys.first.map({ box(of: $0) }) else { return nil }
        var lowest = graph.layers.count, highest = 0
        for node in targets.keys {
            goal = goal.union(box(of: node))
            places[node].target = stamp
            let layer = graph.layer(ofNode: node)
            (lowest, highest) = (min(lowest, layer), max(highest, layer))
        }
        // The vias that every path from a layer to a target needs, and those that a path needs that also leaves the direction of the layer.
        let straight = graph.layers.indices.map { Int64(max(0, lowest - $0, $0 - highest)) * prices.via }
        let bent = graph.layers.indices.map { index in
            [index - 1, index + 1].filter { graph.layers.indices.contains($0) }.map { straight[$0] + prices.via }.min() ?? .max / 4
        }
        var best: (cost: Int64, node: Int) = (.max, -1), visited = 0

        func reach(_ node: Int, _ cost: Int64, _ arrival: UInt8, _ point: Point, _ layer: Int) {
            guard places[node].stamp != stamp || places[node].cost > cost else { return }
            places[node].stamp = stamp
            places[node].cost = cost
            places[node].arrival = arrival
            let x = max(0, goal.x0 - point.x, point.x - goal.x1), y = max(0, goal.y0 - point.y, point.y - goal.y1)
            let across = graph.layers[layer].isHorizontal ? y : x
            let least = across == 0 ? straight[layer] : min(bent[layer], straight[layer] + (prices.jog - 1) * across)
            heap.push(.init(total: cost + x + y + least, cost: cost, node: Int32(node)))
        }
        for start in starts { reach(start.node, start.cost, 0, box(of: start.node).center, graph.layer(ofNode: start.node)) }

        while let entry = heap.pop() {
            guard entry.total < best.cost else { break }
            let node = Int(entry.node)
            guard entry.cost == places[node].cost else { continue }
            visited += 1
            if visited & 1023 == 0 { try budget.spend(1024) }
            let index = graph.layer(ofNode: node), layer = graph.layers[index], width = layer.positions.count
            let track = (node - layer.firstNode) / width, position = (node - layer.firstNode) % width
            let along = layer.positions[position], across = layer.tracks[track]
            func price(_ element: Int) -> Int64? {
                let owner = occupancy.owners[element]
                guard owner == TrackOccupancy.free || owner == net else { return nil }
                let extra = !prices.guarded.isEmpty && prices.guarded.contains(element) ? prices.guardPrice : 0
                return ((occupancy.counts[element] > 0 ? prices.conflict : 0) + Int64(history[element])) >> prices.relief + extra
            }
            if places[node].target == stamp, let end = targets[node] {
                let total = entry.cost + end + extensionPrice(node, layer, index, startsInTree, prices.conflict, price)
                if (total, node) < best { best = (total, node) }
            }
            func tilePrice(_ position: Int) -> Int64 {
                let extra = index == graph.layers.count - 1 ? prices.topFactor * (layer.positions[position + 1] - layer.positions[position]) : 0
                return tiles.isFull(index, track: track, position: position) ? prices.conflict >> prices.relief + extra : extra
            }
            func point(_ along: Int64) -> Point { layer.isHorizontal ? Point(along, across) : Point(across, along) }
            func isInside(_ point: Point) -> Bool { point.x >= window.x0 && point.x <= window.x1 && point.y >= window.y0 && point.y <= window.y1 }
            if position + 1 < width {
                let next = layer.positions[position + 1], place = point(next)
                if isInside(place), let price = price(node) { reach(node + 1, entry.cost + next - along + price + tilePrice(position), 1, place, index) }
            }
            if position > 0 {
                let next = layer.positions[position - 1], place = point(next)
                if isInside(place), let price = price(node - 1) { reach(node - 1, entry.cost + along - next + price + tilePrice(position - 1), 2, place, index) }
            }
            if track + 1 < layer.tracks.count {
                let next = layer.tracks[track + 1], place = layer.isHorizontal ? Point(along, next) : Point(next, along)
                if isInside(place), let price = price(graph.firstJog + node) {
                    reach(node + width, entry.cost + (next - across) * prices.jog + price, 5, place, index)
                }
            }
            if track > 0 {
                let next = layer.tracks[track - 1], place = layer.isHorizontal ? Point(along, next) : Point(next, along)
                if isInside(place), let price = price(graph.firstJog + node - width) {
                    reach(node - width, entry.cost + (across - next) * prices.jog + price, 6, place, index)
                }
            }
            let place = point(along), extensionPrice = extensionPrice(node, layer, index, startsInTree, prices.conflict, price)
            if layer.trackAbove[position] >= 0 {
                let upper = Int(layer.trackAbove[position]), via = graph.nodeCount + graph.via(above: index, track: track, upperTrack: upper)
                if let price = price(via) {
                    reach(graph.node(index + 1, track: upper, position: Int(graph.layers[index + 1].positionOfBelow[track])),
                          entry.cost + prices.via + price + extensionPrice, 3, place, index + 1)
                }
            }
            if layer.trackBelow[position] >= 0 {
                let lower = Int(layer.trackBelow[position]), via = graph.nodeCount + graph.via(above: index - 1, track: lower, upperTrack: track)
                if let price = price(via) {
                    reach(graph.node(index - 1, track: lower, position: Int(graph.layers[index - 1].positionOfAbove[track])),
                          entry.cost + prices.via + price + extensionPrice, 4, place, index - 1)
                }
            }
        }
        try budget.spend(visited & 1023 + 1)
        guard best.node >= 0 else { return nil }
        return trace(best.node)
    }

    /// Returns the price of the metal that a short wire needs beyond its ends for the least area.
    private func extensionPrice(_ node: Int, _ layer: TrackGraph.Layer, _ index: Int, _ startsInTree: Bool, _ conflict: Int64,
                                _ price: (Int) -> Int64?) -> Int64 {
        let width = layer.positions.count, first = node - (node - layer.firstNode) % width
        var start = node
        let arrival = places[node].arrival
        func run() -> Int64 { abs(layer.positions[node - first] - layer.positions[start - first]) }
        while run() < leastRuns[index], places[start].arrival == 1 || places[start].arrival == 2 { start += places[start].arrival == 1 ? -1 : 1 }
        var missing = leastRuns[index] - run()
        if places[start].arrival >= 5 {
            // The metal of a jog counts too.
            let track = (first - layer.firstNode) / width, other = places[start].arrival == 5 ? track - 1 : track + 1
            missing -= abs(layer.tracks[track] - layer.tracks[other])
        }
        guard missing > 0, !(places[start].arrival == 0 && startsInTree) else { return 0 }
        func beyond(_ end: Int, isUpward: Bool) -> Int64 {
            var place = end - first, sum: Int64 = 0
            let limit = layer.positions[place] + (isUpward ? missing : -missing)
            while isUpward ? layer.positions[place] < limit : layer.positions[place] > limit {
                let edge = isUpward ? place : place - 1
                guard edge >= 0, edge + 1 < width, let price = price(first + edge) else { return 4 * conflict }
                sum += price
                place += isUpward ? 1 : -1
            }
            return sum
        }
        return min(beyond(arrival == 2 ? start : node, isUpward: true), beyond(arrival == 2 ? node : start, isUpward: false))
    }

    private func trace(_ end: Int) -> Path {
        var path = Path(nodes: [end], elements: []), node = end
        while places[node].arrival != 0 {
            let index = graph.layer(ofNode: node), layer = graph.layers[index], width = layer.positions.count
            let track = (node - layer.firstNode) / width, position = (node - layer.firstNode) % width
            switch places[node].arrival {
            case 1:
                node -= 1
                path.elements.append(node)
            case 2:
                path.elements.append(node)
                node += 1
            case 5:
                node -= width
                path.elements.append(graph.firstJog + node)
            case 6:
                path.elements.append(graph.firstJog + node)
                node += width
            case 3:
                let lower = Int(layer.trackBelow[position])
                path.elements.append(graph.nodeCount + graph.via(above: index - 1, track: lower, upperTrack: track))
                node = graph.node(index - 1, track: lower, position: Int(graph.layers[index - 1].positionOfAbove[track]))
            default:
                let upper = Int(layer.trackAbove[position])
                path.elements.append(graph.nodeCount + graph.via(above: index, track: track, upperTrack: upper))
                node = graph.node(index + 1, track: upper, position: Int(graph.layers[index + 1].positionOfBelow[track]))
            }
            path.nodes.append(node)
        }
        path.nodes.reverse()
        path.elements.reverse()
        return path
    }

    private func box(of node: Int) -> Rect {
        let index = graph.layer(ofNode: node), layer = graph.layers[index], width = layer.positions.count
        let at = graph.point(index, track: (node - layer.firstNode) / width, at: layer.positions[(node - layer.firstNode) % width])
        return Rect(at.x, at.y, at.x, at.y)
    }
}
