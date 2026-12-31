extension ProcessRules {
    /// Whether a placement can move the instance.
    ///
    /// Rows, taps and supply depend on macros, and physical-only cells belong to the operation that inserted them.
    public func canMove(_ instance: PhysicalState.Instance) -> Bool {
        guard !instance.isFixed, instance.origin == .mapped || instance.origin == .buffer else { return false }
        return masters[instance.master].map { $0.kind != .block && $0.kind != .pad } ?? false
    }
}
