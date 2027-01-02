import PhysicalDesignModel

/// All conducting shapes of a state, with the net that each one belongs to.
struct ConductorSet {
    enum Source { case constructed, pin, obstruction }

    struct Shape {
        let rect: Rect
        /// An index into `netNames`; every unconnected pin has its own net and an obstruction has none.
        let net: Int
        let source: Source
        /// The instance that contributes an abstract shape, or -1.
        let instance: Int
        /// The terminal that owns the shape, or -1.
        let terminal: Int
        /// The spacing condition that replaces the layer rules around an obstruction.
        let condition: ProcessRules.Master.SpacingCondition?
        /// The net that the shape shields, or -1.
        let shielded: Int
    }

    struct Cut {
        let layer: Int
        let rect: Rect
        let net: Int
        let lower: Int
        let upper: Int
        /// The number of the placed via that contains the cut.
        let via: Int
    }

    static let noNet = -1

    private(set) var netNames: [String] = []
    private(set) var netIndices: [String: Int] = [:]
    /// Shapes of each process layer.
    private(set) var shapes: [[Shape]]
    /// The spacing conditions of obstructions on each process layer.
    private(set) var conditions: [Set<ProcessRules.Master.SpacingCondition>]
    private(set) var cuts: [Cut] = []
    private(set) var viaCount = 0
    /// Terminal of each signal net and supply pin, with the net it belongs to.
    private(set) var terminals: [(terminal: Terminal, net: Int)] = []

    init(_ state: PhysicalState, rules: ProcessRules, budget: ExecutionBudget) throws {
        shapes = Array(repeating: [], count: rules.layers.count)
        conditions = Array(repeating: [], count: rules.layers.count)
        for name in state.nets.map(\.name) + state.supplyNets.map(\.name) where netIndices[name] == nil {
            netIndices[name] = netNames.count
            netNames.append(name)
        }
        var owner: [Terminal: Int] = [:]
        for net in state.nets {
            try budget.spend(net.terminals.count + 1)
            for terminal in net.terminals { owner[terminal] = netIndices[net.name] }
        }
        // Without a supply domain, supply pins of one name are one net and can abut.
        var unassigned: [String: Int] = [:]
        let definitions = Dictionary(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        for port in state.ports {
            try budget.spend(port.shapes.count)
            let net = owner[.port(port.name)] ?? Self.noNet
            let terminal = addTerminal(.port(port.name), net: net)
            for shape in port.shapes {
                add(shape, rules: rules, net: net, source: .constructed, instance: -1, terminal: terminal)
            }
        }
        for (index, instance) in state.instances.enumerated() {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try budget.spend(master.pins.reduce(master.obstructions.count + 1) { $0 + $1.shapes.count + 1 })
            let center = master.outline(at: pose).center
            let domain = state.domain(at: center)
            for pin in master.pins where !pin.shapes.isEmpty {
                let name = Terminal.pin(instance: instance.name, pin: pin.name)
                let net: Int
                if let connected = owner[name] {
                    net = connected
                } else if let supply = domain?.pinNets[pin.name], let connected = netIndices[supply] {
                    net = connected
                } else if pin.use == .power || pin.use == .ground, domain == nil {
                    if let shared = unassigned[pin.name] {
                        net = shared
                    } else {
                        net = netNames.count
                        unassigned[pin.name] = net
                        netNames.append("\(pin.name) (no supply domain)")
                    }
                } else {
                    net = netNames.count
                    netNames.append("\(instance.name)/\(pin.name) (unconnected)")
                }
                let terminal = addTerminal(name, net: net)
                for shape in pin.shapes {
                    add(LayerRect(shape.layer, master.place(shape.rect, at: pose)), rules: rules, net: net,
                        source: .pin, instance: index, terminal: terminal)
                }
            }
            for obstruction in master.obstructions {
                add(LayerRect(obstruction.shape.layer, master.place(obstruction.shape.rect, at: pose)), rules: rules,
                    net: Self.noNet, source: .obstruction, instance: index, terminal: -1, condition: obstruction.condition)
            }
        }
        try budget.spend(state.blockages.count + state.fill.count)
        for blockage in state.blockages {
            guard let layer = blockage.layer else { continue }
            add(LayerRect(layer, blockage.rect), rules: rules, net: Self.noNet, source: .obstruction, instance: -1, terminal: -1)
        }
        for net in state.nets {
            try budget.spend(net.wires.count + net.patches.count + net.vias.count)
            let index = netIndices[net.name] ?? Self.noNet
            for wire in net.wires { addMetal(LayerRect(wire.layer, wire.rect), rules: rules, net: index) }
            for patch in net.patches { addMetal(patch, rules: rules, net: index) }
            for via in net.vias { try addVia(via, definitions: definitions, rules: rules, net: index, budget: budget) }
        }
        for net in state.supplyNets {
            try budget.spend(net.shapes.count + net.vias.count)
            let index = netIndices[net.name] ?? Self.noNet
            for shape in net.shapes { addMetal(LayerRect(shape.layer, shape.rect), rules: rules, net: index) }
            for via in net.vias { try addVia(via, definitions: definitions, rules: rules, net: index, budget: budget) }
            for shield in net.shields {
                try budget.spend(shield.shapes.count + shield.vias.count)
                let shielded = netIndices[shield.net] ?? Self.noNet
                for shape in shield.shapes { addMetal(shape, rules: rules, net: index, shielded: shielded) }
                for via in shield.vias { try addVia(via, definitions: definitions, rules: rules, net: index, shielded: shielded, budget: budget) }
            }
        }
        for (index, shape) in state.fill.enumerated() {
            netNames.append("fill \(index)")
            addMetal(shape, rules: rules, net: netNames.count - 1)
        }
    }

    func name(of net: Int) -> String { net == Self.noNet ? "obstruction" : netNames[net] }

    private mutating func addTerminal(_ terminal: Terminal, net: Int) -> Int {
        terminals.append((terminal, net))
        return terminals.count - 1
    }

    private mutating func addMetal(_ shape: LayerRect, rules: ProcessRules, net: Int, shielded: Int = noNet) {
        add(shape, rules: rules, net: net, source: .constructed, instance: -1, terminal: -1, shielded: shielded)
    }

    private mutating func add(_ shape: LayerRect, rules: ProcessRules, net: Int, source: Source, instance: Int,
                              terminal: Int, condition: ProcessRules.Master.SpacingCondition? = nil, shielded: Int = noNet) {
        // The structure check reports unknown layers.
        guard let layer = rules.layerIndex(shape.layer) else { return }
        if let condition { conditions[layer].insert(condition) }
        shapes[layer].append(Shape(rect: shape.rect, net: net, source: source, instance: instance, terminal: terminal,
                                   condition: condition, shielded: shielded))
    }

    private mutating func addVia(_ via: PhysicalState.Via, definitions: [String: ViaDefinition], rules: ProcessRules,
                                 net: Int, shielded: Int = noNet, budget: ExecutionBudget) throws {
        guard let definition = definitions[via.definition] ?? rules.vias[via.definition],
              let layer = rules.layerIndex(definition.cutLayer),
              let lower = rules.layerIndex(definition.lower.layer),
              let upper = rules.layerIndex(definition.upper.layer) else { return }
        addMetal(LayerRect(definition.lower.layer, definition.lower.rect.offset(by: via.at)), rules: rules, net: net, shielded: shielded)
        addMetal(LayerRect(definition.upper.layer, definition.upper.rect.offset(by: via.at)), rules: rules, net: net, shielded: shielded)
        try budget.spend(definition.cuts.count)
        for cut in definition.cuts {
            cuts.append(Cut(layer: layer, rect: cut.offset(by: via.at), net: net, lower: lower, upper: upper, via: viaCount))
        }
        viaCount += 1
    }
}
