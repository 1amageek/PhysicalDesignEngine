/// A spanning tree of least rectilinear length over the pins of each net.
public struct NetTrees: Sendable {
    /// A connection of two pins, numbered within their net.
    public struct Connection: Sendable, Hashable {
        public let from: Int
        public let to: Int
        /// The length at twice the database units.
        public let length: Int64
    }

    /// The connections of net `n` are `starts[n]..<starts[n + 1]`.
    public private(set) var starts: [Int] = [0]
    public private(set) var connections: [Connection] = []

    /// - Complexity: O(*n* log *n*) in the number of pins.
    public init(_ pins: NetPins, budget: ExecutionBudget) throws {
        var tree = SpanningTree()
        starts.reserveCapacity(pins.starts.count)
        connections.reserveCapacity(pins.x.count)
        for net in 0..<(pins.starts.count - 1) {
            let range = pins.starts[net]..<pins.starts[net + 1]
            try budget.spend(range.count + 1)
            tree.connect(pins.x[range], pins.y[range]) { from, to in
                let a = range.lowerBound + from, b = range.lowerBound + to
                connections.append(.init(from: from, to: to, length: abs(pins.x[a] - pins.x[b]) + abs(pins.y[a] - pins.y[b])))
            }
            starts.append(connections.count)
        }
    }
}

extension NetTrees {
    /// Returns the pairs that a spanning tree of least rectilinear length joins.
    ///
    /// - Complexity: O(*n* log *n*).
    public static func connections(of points: [Point]) -> [(Int, Int)] {
        var tree = SpanningTree(), found: [(Int, Int)] = []
        tree.connect(points.map(\.x)[...], points.map(\.y)[...]) { found.append(($0, $1)) }
        return found
    }
}
