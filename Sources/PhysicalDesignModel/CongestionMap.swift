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
            let free = try FreeTracks(state, layer: layer, isHorizontal: isHorizontal, rules: rules, budget: budget).lengths(in: tiles)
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
