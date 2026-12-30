/// The routing capacity of each tile and the demand that a placement puts on it.
///
/// Every net connects its pins with a spanning tree of least length. Each connection is spread over
/// its two paths with one bend. The layers of one direction share a tile's demand in proportion to
/// their capacity.
public struct CongestionMap: Sendable {
    public let tiles: TileGrid
    public let layers: [String]
    private let isHorizontal: [Bool]
    /// The track length that signal nets can use, by layer and tile.
    private let capacities: [[Double]]
    /// The capacity of all layers of one direction.
    private let horizontalCapacity: [Double]
    private let verticalCapacity: [Double]
    /// Wire length by tile, in quarters of a database unit.
    private var horizontal: [Int64]
    private var vertical: [Int64]

    public init(_ state: PhysicalState, capacity: RoutingCapacity, rules: ProcessRules, budget: ExecutionBudget) throws {
        tiles = TileGrid(area: state.die, side: capacity.tile)
        layers = capacity.layers.map(\.layer)
        horizontal = [Int64](repeating: 0, count: tiles.count)
        vertical = horizontal
        var directions: [Bool] = [], capacities: [[Double]] = []
        for entry in capacity.layers {
            guard let layer = rules.layer(entry.layer), let direction = layer.direction else {
                throw Refusal.input("unknown_layer", field: "parameters.congestion.layers", "\(entry.layer) is no routing layer with a direction.",
                                    correction: "Name routing layers of the technology source.")
            }
            let isHorizontal = direction == .horizontal
            directions.append(isHorizontal)
            let free = try Self.freeTrackLength(state, layer: layer, isHorizontal: isHorizontal, tiles: tiles, rules: rules, budget: budget)
            capacities.append(free.map { Double($0) * Double(entry.capacityPPM) / 1e6 })
        }
        isHorizontal = directions
        self.capacities = capacities
        let count = tiles.count
        func sum(_ horizontal: Bool) -> [Double] {
            var total = [Double](repeating: 0, count: count)
            for (index, values) in capacities.enumerated() where directions[index] == horizontal {
                for tile in total.indices { total[tile] += values[tile] }
            }
            return total
        }
        horizontalCapacity = sum(true)
        verticalCapacity = sum(false)
    }

    /// Returns the length of the tracks in each tile that supply metal, macros and blockages leave free.
    private static func freeTrackLength(_ state: PhysicalState, layer: ProcessRules.Layer, isHorizontal: Bool, tiles: TileGrid,
                                        rules: ProcessRules, budget: ExecutionBudget) throws -> [Int64] {
        var obstacles = state.supplyNets.flatMap { $0.shapes.filter { $0.layer == layer.name }.map(\.rect) }
        obstacles += state.blockages.filter { $0.layer == layer.name }.map(\.rect)
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master], master.kind == .block else { continue }
            let shapes = master.obstructions.map(\.shape) + master.pins.flatMap(\.shapes)
            for shape in shapes where shape.layer == layer.name {
                obstacles.append(pose.orientation.apply(shape.rect, width: master.width, height: master.height).offset(by: pose.at))
            }
        }
        var free = [Int64](repeating: 0, count: tiles.count)
        let along = isHorizontal ? tiles.columns : tiles.lines
        for tracks in state.tracks where tracks.layer == layer.name && (tracks.axis == .y) == isHorizontal && tracks.count > 0 {
            let count = Int(tracks.count)
            try budget.spend(count * along + obstacles.count)
            var blocked = [Int64](repeating: 0, count: count * along)
            for rect in obstacles {
                let margin = layer.width / 2 + layer.spacing(width: rect.shortSide, parallelRunLength: rect.longSide)
                let grown = rect.expanded(x: margin, y: margin)
                let (low, high) = isHorizontal ? (grown.y0, grown.y1) : (grown.x0, grown.x1)
                // A track on the edge of the grown shape keeps the spacing.
                let first = max(0, (low - tracks.start) / tracks.step + (low >= tracks.start ? 1 : 0))
                let last = min(tracks.count - 1, high > tracks.start ? (high - tracks.start - 1) / tracks.step : -1)
                guard first <= last else { continue }
                let from = isHorizontal ? grown.x0 : grown.y0, to = isHorizontal ? grown.x1 : grown.y1
                for cell in (isHorizontal ? tiles.column(at: from) : tiles.line(at: from))...(isHorizontal ? tiles.column(at: to) : tiles.line(at: to)) {
                    let rect = isHorizontal ? tiles.rect(column: cell, line: 0) : tiles.rect(column: 0, line: cell)
                    let length = min(to, isHorizontal ? rect.x1 : rect.y1) - max(from, isHorizontal ? rect.x0 : rect.y0)
                    guard length > 0 else { continue }
                    try budget.spend(Int(last - first) + 1)
                    for track in Int(first)...Int(last) { blocked[track * along + cell] += length }
                }
            }
            for track in 0..<count {
                let position = tracks.start + Int64(track) * tracks.step
                let across = isHorizontal ? tiles.line(at: position) : tiles.column(at: position)
                for cell in 0..<along {
                    let rect = isHorizontal ? tiles.rect(column: cell, line: across) : tiles.rect(column: across, line: cell)
                    let length = isHorizontal ? rect.width : rect.height
                    free[isHorizontal ? across * tiles.columns + cell : cell * tiles.columns + across] += max(0, length - blocked[track * along + cell])
                }
            }
        }
        return free
    }

    /// Replaces the demand by the one of the given pins, which are at twice their database units.
    ///
    /// - Complexity: O(*n* log *n*) in the number of pins.
    public mutating func setDemand(starts: [Int], x: [Int64], y: [Int64], budget: ExecutionBudget) throws {
        for tile in 0..<tiles.count { (horizontal[tile], vertical[tile]) = (0, 0) }
        var tree = SpanningTree(), connections: [(Int, Int)] = []
        for net in 0..<(starts.count - 1) {
            let range = starts[net]..<starts[net + 1]
            guard range.count > 1 else { continue }
            try budget.spend(range.count)
            connections.removeAll(keepingCapacity: true)
            tree.connect(x[range], y[range]) { connections.append(($0, $1)) }
            for (a, b) in connections {
                addConnection(Point(x[range.lowerBound + a], y[range.lowerBound + a]), Point(x[range.lowerBound + b], y[range.lowerBound + b]))
            }
        }
    }

    private mutating func addConnection(_ a: Point, _ b: Point) {
        for y in [a.y, b.y] where a.x != b.x {
            let line = tiles.line(at: y / 2) * tiles.columns, low = min(a.x, b.x), high = max(a.x, b.x)
            for column in tiles.column(at: low / 2)...tiles.column(at: high / 2) {
                let start = column == 0 ? low : 2 * (tiles.area.x0 + Int64(column) * tiles.side)
                let end = column == tiles.columns - 1 ? high : 2 * (tiles.area.x0 + Int64(column + 1) * tiles.side)
                horizontal[line + column] += max(0, min(high, end) - max(low, start))
            }
        }
        for x in [a.x, b.x] where a.y != b.y {
            let column = tiles.column(at: x / 2), low = min(a.y, b.y), high = max(a.y, b.y)
            for line in tiles.line(at: low / 2)...tiles.line(at: high / 2) {
                let start = line == 0 ? low : 2 * (tiles.area.y0 + Int64(line) * tiles.side)
                let end = line == tiles.lines - 1 ? high : 2 * (tiles.area.y0 + Int64(line + 1) * tiles.side)
                vertical[line * tiles.columns + column] += max(0, min(high, end) - max(low, start))
            }
        }
    }

    /// The demand of a tile divided by its capacity, for the direction with less room.
    public func use(of tile: Int) -> Double {
        func ratio(_ demand: Int64, _ capacity: Double) -> Double { demand == 0 ? 0 : Double(demand) / 4 / max(capacity, 1) }
        return max(ratio(horizontal[tile], horizontalCapacity[tile]), ratio(vertical[tile], verticalCapacity[tile]))
    }

    /// The demand beyond the capacity of one layer.
    public struct Overflow: Sendable, Hashable {
        public var layer: String
        /// Track length in database units.
        public var length: Int64
        public var tiles: Int64
        /// The largest use of a tile in parts per million of its capacity.
        public var maximumUsePPM: Int64
    }

    public var overflow: [Overflow] {
        layers.indices.map { index in
            var length = 0.0, count: Int64 = 0, largest = 0.0
            for tile in 0..<tiles.count {
                let demand = Double(isHorizontal[index] ? horizontal[tile] : vertical[tile]) / 4
                let total = isHorizontal[index] ? horizontalCapacity[tile] : verticalCapacity[tile]
                guard demand > 0 else { continue }
                // Multiplying first keeps integer results exact.
                largest = max(largest, demand * 1e6 / max(total, 1))
                guard demand > total else { continue }
                length += total > 0 ? demand * capacities[index][tile] / total - capacities[index][tile] : demand
                count += 1
            }
            return Overflow(layer: layers[index], length: Int64(length.rounded(.up)), tiles: count, maximumUsePPM: Int64(min(largest, 1e18).rounded(.up)))
        }
    }
}
