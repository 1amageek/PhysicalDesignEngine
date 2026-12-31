extension PhysicalState {
    /// Returns the state without the metal of nets and without the protection cells on them.
    ///
    /// A protection cell belongs to the wires that it protects a gate from, so it goes with them.
    ///
    /// - Parameter names: The names of the nets, or `nil` for every net.
    /// - Complexity: O(*n*) in the number of instances, terminals and region members.
    public func unrouting(_ names: Set<String>?) -> PhysicalState {
        let inserted = Set(instances.lazy.filter { $0.origin == .physicalOnly }.map(\.name))
        var state = self, removed: Set<String> = []
        for index in nets.indices where names?.contains(nets[index].name) ?? true {
            state.nets[index].terminals.removeAll { terminal in
                guard case .pin(let instance, _) = terminal, inserted.contains(instance) else { return false }
                removed.insert(instance)
                return true
            }
            state.nets[index] = state.nets[index].unrouted()
        }
        guard !removed.isEmpty else { return state }
        state.instances.removeAll { removed.contains($0.name) }
        for index in state.regions.indices { state.regions[index].instances.removeAll { removed.contains($0) } }
        return state
    }

    /// Returns the names of the nets that join a pin of one of the instances.
    ///
    /// - Complexity: O(*n*) in the number of terminals.
    public func netNames(touching instances: Set<String>) -> Set<String> {
        Set(nets.lazy.filter { net in
            net.terminals.contains { terminal in
                if case .pin(let instance, _) = terminal { instances.contains(instance) } else { false }
            }
        }.map(\.name))
    }
}
