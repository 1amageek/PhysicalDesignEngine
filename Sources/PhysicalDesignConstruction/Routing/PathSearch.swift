import PhysicalDesignModel

/// Finds the cheapest path through a track graph from a set of nodes to one of several targets.
struct PathSearch {
    /// What a via and a conflict cost, in database units of wire.
    struct Prices {
        var via: Int64
        var conflict: Int64
        /// The price of a jog relative to its length.
        var jog: Int64
        /// How often every price other than length is halved for a net that must take a shorter way.
        var relief = 0
        /// How often the price of a conflict is doubled.
        var emphasis = 0
        /// Elements that the net should not use, and their price.
        var guarded: Set<Int> = []
        var guardPrice: Int64 = 0
        /// What a wire on the highest layer costs beyond its length, relative to it.
        var topFactor: Int64 = 0

        /// A relief after which only length counts.
        static let onlyLength = Int64.bitWidth - 1

        func relieved(_ price: Int64) -> Int64 { price >> relief }
        /// The price of present and earlier conflicts.
        func conflict(_ price: Int64) -> Int64 { (price >> relief) << emphasis }
    }

    /// What a wire without a shield costs beyond its length when the rule of its net has one, relative to the length.
    private static let bareFactor: Int64 = 3

    /// The numbers of one layer. Its lists lie in `tracks` and `positions` of the search, so a step copies no reference.
    private struct Layer {
        let isHorizontal: Bool
        let width: Int
        let trackCount: Int
        let firstNode: Int
        let firstVia: Int
        let firstTrack: Int
        let firstPosition: Int
        let leastRun: Int64
    }

    /// A coordinate along the tracks of a layer with what crosses it.
    private struct Position {
        let at: Int64
        /// The tracks of the layers above and below, or -1.
        let above: Int32
        let below: Int32
    }

    /// A track with its position on the tracks of the layers above and below.
    private struct Track {
        let at: Int64
        let above: Int32
        let below: Int32
    }

    private let graph: TrackGraph
    private let layers: [Layer]
    private let tracks: [Track]
    private let positions: [Position]
    private let nodeCount: Int
    private let firstJog: Int
    private struct Place {
        var cost: Int64 = 0
        /// The search that reached the node.
        var stamp: Int32 = 0
        /// How the node was reached: 0 from a start, 1 and 2 along the track upward and downward, 3 from the layer below, 4 from
        /// above, 5 and 6 from the track before and after.
        var arrival: UInt8 = 0
        /// Whether the node waits in the queue.
        var isOpen = false
    }

    private var places: [Place]
    private var stamp: Int32 = 0
    private var queue = MinimumHeap()

    init(graph: TrackGraph, vias: [ViaDefinition], rules: ProcessRules) {
        self.graph = graph
        nodeCount = graph.nodeCount
        firstJog = graph.firstJog
        var layers: [Layer] = [], tracks: [Track] = [], positions: [Position] = []
        for (index, layer) in graph.layers.enumerated() {
            // The metal of the vias counts, so a stack can need no wire at all.
            let pad = max(index < vias.count ? vias[index].lower.rect.area : 0, index > 0 ? vias[index - 1].upper.rect.area : 0)
            let leastRun = max(0, ((rules.layers[layer.process].minimumArea ?? 0) - pad + layer.width - 1) / layer.width)
            layers.append(Layer(isHorizontal: layer.isHorizontal, width: layer.positions.count, trackCount: layer.tracks.count, firstNode: layer.firstNode,
                                firstVia: layer.firstVia, firstTrack: tracks.count, firstPosition: positions.count, leastRun: leastRun))
            // A track is a position of the neighboring layers.
            let above = index + 1 < graph.layers.count ? graph.layers[index + 1].positionOfBelow : [], below = index > 0 ? graph.layers[index - 1].positionOfAbove : []
            for (track, at) in layer.tracks.enumerated() { tracks.append(Track(at: at, above: above.isEmpty ? -1 : above[track], below: below.isEmpty ? -1 : below[track])) }
            for (place, at) in layer.positions.enumerated() { positions.append(Position(at: at, above: layer.trackAbove[place], below: layer.trackBelow[place])) }
        }
        (self.layers, self.tracks, self.positions) = (layers, tracks, positions)
        places = Array(repeating: Place(), count: graph.nodeCount)
    }

    /// A path from its start to its target.
    struct Path {
        var nodes: [Int]
        /// The elements between the nodes, as `TrackOccupancy` numbers them.
        var elements: [Int]
        var cost: Int64
    }

    /// - Parameters:
    ///   - starts: Nodes with the cost to reach them.
    ///   - targets: Nodes with the cost to end there.
    ///   - window: The area that the path cannot leave.
    ///   - corridor: The tiles that the path cannot leave, or `nil` for the whole window.
    ///   - startsInTree: Whether the starts already have metal with the least area.
    ///   - occupancy: The marks for wires that follow the process.
    ///   - ruled: The marks for wires with the rule of the net and the net's rule, or `nil` without one.
    /// - Returns: The path, or `nil` when no path exists inside the window.
    mutating func path(net: Int32, from starts: [(node: Int, cost: Int64)], to targets: [Int: Int64], window: Rect, corridor: CorridorSearch.Corridor?, prices: Prices, startsInTree: Bool,
              occupancy: borrowing TrackOccupancy, ruled: (marks: TrackOccupancy, rule: NetRule)? = nil, history: [Int32], tiles: TileUse, meter: inout ExecutionBudget.Meter) throws -> Path? {
        stamp += 1
        queue.removeAll()
        guard var goal = targets.keys.first.map({ box(of: $0) }) else { return nil }
        var lowest = graph.layers.count, highest = 0
        for node in targets.keys {
            goal = goal.union(box(of: node))
            let layer = graph.layer(ofNode: node)
            (lowest, highest) = (min(lowest, layer), max(highest, layer))
        }
        // The vias that every path from a layer to a target needs, and those that a path needs that also leaves the direction of the layer.
        let via = prices.relieved(prices.via)
        let straight = graph.layers.indices.map { Int64(max(0, lowest - $0, $0 - highest)) * via }
        let bent = graph.layers.indices.map { index in
            [index - 1, index + 1].filter { graph.layers.indices.contains($0) }.map { straight[$0] + via }.min() ?? .max / 4
        }
        var best: (cost: Int64, node: Int) = (.max, -1), visited = 0

        let conflict = prices.conflict(prices.conflict)
        func isInGoal(_ along: Int64, _ across: Int64, _ isHorizontal: Bool) -> Bool {
            let (x, y) = isHorizontal ? (along, across) : (across, along)
            return x >= goal.x0 && x <= goal.x1 && y >= goal.y0 && y <= goal.y1
        }
        func reach(_ node: Int, _ cost: Int64, _ arrival: UInt8, _ point: Point, _ layer: Int) {
            guard places[node].stamp != stamp || places[node].cost > cost && places[node].isOpen else { return }
            places[node].stamp = stamp
            places[node].cost = cost
            places[node].arrival = arrival
            let x = max(0, goal.x0 - point.x, point.x - goal.x1), y = max(0, goal.y0 - point.y, point.y - goal.y1)
            let across = layers[layer].isHorizontal ? y : x
            let least = across == 0 ? straight[layer] : min(bent[layer], straight[layer] + prices.relieved((prices.jog - 1) * across))
            // A slightly larger estimate visits far fewer nodes. The path costs at most 5% more than the cheapest one.
            // A net with a limited length needs the cheapest one.
            let rest = prices.relief > 0 ? x + y + least : (x + y + least) * 105 / 100
            queue.push(.init(total: cost + rest, rest: rest, node: Int32(node)))
            places[node].isOpen = true
        }
        for start in starts { reach(start.node, start.cost, 0, box(of: start.node).center, graph.layer(ofNode: start.node)) }

        while let entry = queue.pop() {
            guard entry.total < best.cost else { break }
            let node = Int(entry.node)
            // An entry stays in the queue when a cheaper way to its node appears. That way came out first.
            guard places[node].isOpen else { continue }
            places[node].isOpen = false
            let reached = places[node].cost
            visited += 1
            if visited & 1023 == 0 { try meter.spend(1024) }
            let index = self.layer(of: node), layer = layers[index], width = layer.width
            let (track, position) = (node - layer.firstNode).quotientAndRemainder(dividingBy: width)
            let here = positions[layer.firstPosition + position], line = tracks[layer.firstTrack + track], along = here.at, across = line.at
            func price(_ element: Int) -> Int64? {
                if let ruled, let ends = graph.ends(of: element), !ruled.rule.isTapered(ends.first, ends.second) {
                    let values = ruled.rule.profile.layers[ends.layer]
                    // A wire without a shield costs more, so the net prefers the layers that have one.
                    let isBare = ruled.rule.supply >= 0 && (values?.shield == nil || graph.isJog(element))
                    let bare = isBare ? prices.relieved(Self.bareFactor * (abs(ends.first.x - ends.second.x) + abs(ends.first.y - ends.second.y))) : 0
                    if values != nil {
                        let owner = ruled.marks.owners[element]
                        guard owner == TrackOccupancy.free || owner == net else { return nil }
                        return price(element, ruled.marks.counts[element]) + bare
                    }
                    let owner = occupancy.owners[element]
                    guard owner == TrackOccupancy.free || owner == net else { return nil }
                    return price(element, occupancy.counts[element]) + bare
                }
                let owner = occupancy.owners[element]
                guard owner == TrackOccupancy.free || owner == net else { return nil }
                return price(element, occupancy.counts[element])
            }
            func price(_ element: Int, _ count: UInt16) -> Int64 {
                let extra = !prices.guarded.isEmpty && prices.guarded.contains(element) ? prices.relieved(prices.guardPrice) : 0
                return prices.conflict((count > 0 ? prices.conflict : 0) + Int64(history[element])) + extra
            }
            if index >= lowest, index <= highest, isInGoal(along, across, layer.isHorizontal), let end = targets[node] {
                let total = reached + end + extensionPrice(node, layer, index, startsInTree, prices.relieved(prices.conflict), price)
                if (total, node) < best { best = (total, node) }
            }
            func tilePrice(_ position: Int) -> Int64 {
                let length = positions[layer.firstPosition + position + 1].at - positions[layer.firstPosition + position].at
                let extra = (prices.topFactor > 0 && index == layers.count - 1 ? prices.topFactor * length : 0) + tiles.crowding(index, track: track, position: position, length: length)
                return prices.relieved(extra) + (tiles.isFull(index, track: track, position: position) ? conflict : 0)
            }
            func point(_ along: Int64) -> Point { layer.isHorizontal ? Point(along, across) : Point(across, along) }
            func isInside(_ point: Point) -> Bool { point.x >= window.x0 && point.x <= window.x1 && point.y >= window.y0 && point.y <= window.y1 && corridor?.contains(point) ?? true }
            if position + 1 < width {
                let next = positions[layer.firstPosition + position + 1].at, place = point(next)
                if isInside(place), let price = price(node) { reach(node + 1, reached + next - along + price + tilePrice(position), 1, place, index) }
            }
            if position > 0 {
                let next = positions[layer.firstPosition + position - 1].at, place = point(next)
                if isInside(place), let price = price(node - 1) { reach(node - 1, reached + along - next + price + tilePrice(position - 1), 2, place, index) }
            }
            if track + 1 < layer.trackCount {
                let next = tracks[layer.firstTrack + track + 1].at, place = layer.isHorizontal ? Point(along, next) : Point(next, along)
                if isInside(place), let price = price(firstJog + node) {
                    reach(node + width, reached + next - across + prices.relieved((next - across) * (prices.jog - 1)) + price, 5, place, index)
                }
            }
            if track > 0 {
                let next = tracks[layer.firstTrack + track - 1].at, place = layer.isHorizontal ? Point(along, next) : Point(next, along)
                if isInside(place), let price = price(firstJog + node - width) {
                    reach(node - width, reached + across - next + prices.relieved((across - next) * (prices.jog - 1)) + price, 6, place, index)
                }
            }
            let place = point(along), extensionPrice = extensionPrice(node, layer, index, startsInTree, prices.relieved(prices.conflict), price)
            if here.above >= 0 {
                let upper = Int(here.above), next = layers[index + 1]
                if let price = price(nodeCount + layer.firstVia + track * next.trackCount + upper) {
                    reach(next.firstNode + upper * next.width + Int(line.above), reached + via + price + extensionPrice, 3, place, index + 1)
                }
            }
            if here.below >= 0 {
                let lower = Int(here.below), next = layers[index - 1]
                if let price = price(nodeCount + next.firstVia + lower * layer.trackCount + track) {
                    reach(next.firstNode + lower * next.width + Int(line.below), reached + via + price + extensionPrice, 4, place, index - 1)
                }
            }
        }
        try meter.spend(visited & 1023 + 1)
        guard best.node >= 0 else { return nil }
        return trace(best.node, cost: best.cost)
    }

    /// Returns the price of the metal that a short wire needs beyond its ends for the least area.
    private func extensionPrice(_ node: Int, _ layer: Layer, _ index: Int, _ startsInTree: Bool, _ conflict: Int64,
                                _ price: (Int) -> Int64?) -> Int64 {
        let width = layer.width, first = node - (node - layer.firstNode) % width
        var start = node
        let arrival = places[node].arrival
        func run() -> Int64 { abs(positions[layer.firstPosition + node - first].at - positions[layer.firstPosition + start - first].at) }
        while run() < layer.leastRun, places[start].arrival == 1 || places[start].arrival == 2 { start += places[start].arrival == 1 ? -1 : 1 }
        var missing = layer.leastRun - run()
        if places[start].arrival >= 5 {
            // The metal of a jog counts too.
            let track = (first - layer.firstNode) / width, other = places[start].arrival == 5 ? track - 1 : track + 1
            missing -= abs(tracks[layer.firstTrack + track].at - tracks[layer.firstTrack + other].at)
        }
        guard missing > 0, !(places[start].arrival == 0 && startsInTree) else { return 0 }
        func beyond(_ end: Int, isUpward: Bool) -> Int64 {
            var place = end - first, sum: Int64 = 0
            let limit = positions[layer.firstPosition + place].at + (isUpward ? missing : -missing)
            while isUpward ? positions[layer.firstPosition + place].at < limit : positions[layer.firstPosition + place].at > limit {
                let edge = isUpward ? place : place - 1
                guard edge >= 0, edge + 1 < width, let price = price(first + edge) else { return 4 * conflict }
                sum += price
                place += isUpward ? 1 : -1
            }
            return sum
        }
        return min(beyond(arrival == 2 ? start : node, isUpward: true), beyond(arrival == 2 ? node : start, isUpward: false))
    }

    private func trace(_ end: Int, cost: Int64) -> Path {
        var path = Path(nodes: [end], elements: [], cost: cost), node = end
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

    private func layer(of node: Int) -> Int {
        var index = layers.count - 1
        while layers[index].firstNode > node { index -= 1 }
        return index
    }

    private func box(of node: Int) -> Rect {
        let index = graph.layer(ofNode: node), layer = graph.layers[index], width = layer.positions.count
        let at = graph.point(index, track: (node - layer.firstNode) / width, at: layer.positions[(node - layer.firstNode) % width])
        return Rect(at.x, at.y, at.x, at.y)
    }
}
