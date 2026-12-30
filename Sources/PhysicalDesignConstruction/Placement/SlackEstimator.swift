import PhysicalDesignModel

/// Computes the setup slack of a design for estimated wires.
///
/// The nets and the pins in each net have the order of the state for which the estimator was made.
public protocol SlackEstimator: Sendable {
    /// Returns the slacks of each corner in the order of the corners.
    func slacks(for trees: NetTrees) throws -> [CornerSlack]
}

/// The setup slack of a design at one corner. Times are femtoseconds.
public struct CornerSlack: Sendable, Hashable {
    public var corner: String
    /// The least slack of all endpoints, or `nil` when no constraint reaches one.
    public var worst: Int64?
    /// The sum of the negative slacks of all endpoints.
    public var totalNegative: Int64
    public var unconstrainedEndpoints: Int64
    /// The least slack of the paths through each net.
    public var nets: [Int64?]

    public init(corner: String, worst: Int64?, totalNegative: Int64, unconstrainedEndpoints: Int64, nets: [Int64?]) {
        self.corner = corner
        self.worst = worst
        self.totalNegative = totalNegative
        self.unconstrainedEndpoints = unconstrainedEndpoints
        self.nets = nets
    }
}
