extension PhysicalState {
    /// Returns the state without recorded fill.
    ///
    /// Fill closes the gaps that other objects leave, so it goes when one of them changes.
    ///
    /// - Complexity: O(n) in the number of instances and region members.
    public func withoutFill() -> PhysicalState {
        let cells = Set(instances.lazy.filter { $0.origin == .fill }.map(\.name))
        guard !cells.isEmpty || !fill.isEmpty else { return self }
        var state = self
        state.fill = []
        state.instances.removeAll { $0.origin == .fill }
        for index in state.regions.indices { state.regions[index].instances.removeAll { cells.contains($0) } }
        return state
    }
}
