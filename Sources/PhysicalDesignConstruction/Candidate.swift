import PhysicalDesignModel

/// A constructed state that has not been checked.
public struct Candidate: Sendable {
    public var state: PhysicalState
    /// Values that a process source supplied for the caller.
    public var origins: [ValueOrigin]
    public var measurements: [Measurement]

    public init(state: PhysicalState, origins: [ValueOrigin] = [], measurements: [Measurement] = []) {
        self.state = state
        self.origins = origins
        self.measurements = measurements
    }
}
