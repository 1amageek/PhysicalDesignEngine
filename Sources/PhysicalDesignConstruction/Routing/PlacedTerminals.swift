import PhysicalDesignModel

/// The metal of the terminals of a state.
struct PlacedTerminals {
    private let ports: [String: PhysicalState.Port]
    private let instances: [String: PhysicalState.Instance]
    private let rules: ProcessRules

    init(_ instances: [PhysicalState.Instance], ports: [PhysicalState.Port] = [], rules: ProcessRules) {
        self.ports = Dictionary(uniqueKeysWithValues: ports.map { ($0.name, $0) })
        self.instances = Dictionary(uniqueKeysWithValues: instances.map { ($0.name, $0) })
        self.rules = rules
    }

    /// Returns the shapes of a terminal, or an empty array when it has no place.
    func shapes(of terminal: Terminal) -> [LayerRect] {
        switch terminal {
        case .port(let name): return ports[name]?.shapes ?? []
        case .pin(let instance, let name):
            guard let instance = instances[instance], let pose = instance.pose, let (master, pin) = pin(name, of: instance) else { return [] }
            return pin.shapes.map { LayerRect($0.layer, master.place($0.rect, at: pose)) }
        }
    }

    /// Returns the master and the pin of a terminal of a cell.
    func masterPin(of terminal: Terminal) -> (master: ProcessRules.Master, pin: ProcessRules.Master.Pin)? {
        guard case .pin(let instance, let name) = terminal, let instance = instances[instance] else { return nil }
        return pin(name, of: instance)
    }

    private func pin(_ name: String, of instance: PhysicalState.Instance) -> (master: ProcessRules.Master, pin: ProcessRules.Master.Pin)? {
        guard let master = rules.masters[instance.master], let pin = master.pins.first(where: { $0.name == name }) else { return nil }
        return (master, pin)
    }
}
