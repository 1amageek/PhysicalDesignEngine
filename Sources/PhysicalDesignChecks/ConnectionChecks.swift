import PhysicalDesignModel

/// Evaluates the connectivity of signal and supply nets.
struct ConnectionChecks {
    private let state: PhysicalState
    private let rules: ProcessRules
    private let conductors: ConductorSet
    private let limit: Int
    private let budget: ExecutionBudget
    private let roots: [Int]
    private let terminalRoots: [Terminal: Int]
    private let componentOf: (Int, Int) -> Int
    /// Roots that contain a declared source, for each supply net.
    private let supplied: [Int: Set<Int>]

    init(state: PhysicalState, rules: ProcessRules, conductors: ConductorSet, metal: ConductorChecks, limit: Int,
         budget: ExecutionBudget) throws {
        self.state = state
        self.rules = rules
        self.conductors = conductors
        self.limit = limit
        self.budget = budget
        let connectivity = try metal.connectivity()
        roots = connectivity.components
        componentOf = connectivity.componentOf
        terminalRoots = Dictionary(zip(conductors.terminals.map(\.terminal), connectivity.terminals),
                                   uniquingKeysWith: { first, _ in first })
        var supplied: [Int: Set<Int>] = [:]
        for net in state.supplyNets {
            guard let index = conductors.netIndices[net.name] else { continue }
            for source in net.sources {
                guard let layer = rules.layerIndex(source.layer) else { continue }
                let near = metal.indices[layer].indices(touching: source.rect)
                try budget.spend(near.count + 1)
                for shape in near {
                    let piece = conductors.shapes[layer][shape]
                    guard piece.net == index, piece.rect.overlaps(source.rect) else { continue }
                    supplied[index, default: []].insert(connectivity.components[connectivity.componentOf(layer, shape)])
                }
            }
        }
        self.supplied = supplied
    }

    func netStateOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        // Constructed metal of each net, to find parts that no terminal reaches.
        var metal: [Int: [(layer: Int, shape: Int)]] = [:]
        for (layer, shapes) in conductors.shapes.enumerated() {
            try budget.spend(shapes.count)
            for (index, shape) in shapes.enumerated() where shape.source == .constructed && shape.net != ConductorSet.noNet {
                metal[shape.net, default: []].append((layer, index))
            }
        }
        for net in state.nets {
            try budget.spend(net.terminals.count + 1)
            log.checkedObjects += 1
            let located = net.terminals.map { terminalRoots[$0] }
            let isJoined = net.terminals.count < 2 || (!located.contains(nil) && Set(located).count == 1)
            let actual: PhysicalState.Net.State = isJoined ? .connected
                : net.isRouted ? .partial
                : !net.guides.isEmpty ? .guided : .unrouted
            if actual != net.state {
                log.add(.init(rule: "recordedState", objects: [net.name, net.state.rawValue, actual.rawValue]))
            }
            guard isJoined, let index = conductors.netIndices[net.name] else { continue }
            let joined = Set(located.compactMap { $0 })
            for part in metal[index] ?? [] where !joined.contains(roots[componentOf(part.layer, part.shape)]) {
                log.add(.init(rule: "isolatedMetal", objects: [net.name], layer: rules.layers[part.layer].name,
                              region: conductors.shapes[part.layer][part.shape].rect))
            }
        }
        return log.outcome(.netState, scope: "Signal nets", source: "shapes and guides")
    }

    func supplyOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        let scope = "Grid shapes and supply pins of placed cells; pins with well shapes only are excluded"
        guard !state.domains.isEmpty else {
            return log.outcome(.supplyConnection, scope: scope, source: "domains", absent: "The state has no supply domain.")
        }
        for net in state.supplyNets {
            guard let index = conductors.netIndices[net.name] else { continue }
            log.checkedObjects += 1
            if supplied[index] == nil { log.add(.init(rule: "source", objects: [net.name])) }
        }
        let supply = Set(state.supplyNets.compactMap { conductors.netIndices[$0.name] })
        for (layer, shapes) in conductors.shapes.enumerated() {
            for (index, shape) in shapes.enumerated() where shape.source == .constructed && supply.contains(shape.net) {
                try budget.spend()
                log.checkedObjects += 1
                if supplied[shape.net]?.contains(roots[componentOf(layer, index)]) != true {
                    log.add(.init(rule: "gridShape", objects: [conductors.name(of: shape.net)],
                                  layer: rules.layers[layer].name, region: shape.rect))
                }
            }
        }
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            let center = master.outline(at: pose).center
            let domain = state.domain(at: center)
            for pin in master.pins where (pin.use == .power || pin.use == .ground) && !pin.isWellOnly {
                try budget.spend()
                log.checkedObjects += 1
                let name = "\(instance.name)/\(pin.name)"
                guard let net = domain?.pinNets[pin.name], conductors.netIndices[net] != nil else {
                    log.add(.init(rule: "pinWithoutNet", objects: [name]))
                    continue
                }
                guard isSupplied(.pin(instance: instance.name, pin: pin.name), by: net) else {
                    log.add(.init(rule: "pinConnection", objects: [name, net]))
                    continue
                }
            }
        }
        return log.outcome(.supplyConnection, scope: scope, source: "domains and declared sources")
    }

    /// Returns whether the metal of a terminal reaches a declared source of the net.
    func isSupplied(_ terminal: Terminal, by net: String) -> Bool {
        guard let index = conductors.netIndices[net], let root = terminalRoots[terminal] else { return false }
        return supplied[index]?.contains(root) == true
    }
}
