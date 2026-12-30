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
                : !net.wires.isEmpty || !net.vias.isEmpty ? .partial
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
        // Roots that contain a declared source, for each supply net.
        var supplied: [Int: Set<Int>] = [:]
        for net in state.supplyNets {
            guard let index = conductors.netIndices[net.name] else { continue }
            log.checkedObjects += 1
            for source in net.sources {
                guard let layer = rules.layerIndex(source.layer) else { continue }
                for (shape, metal) in conductors.shapes[layer].enumerated()
                where metal.net == index && metal.rect.overlaps(source.rect) {
                    supplied[index, default: []].insert(roots[componentOf(layer, shape)])
                }
            }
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
            let center = ConductorSet.outline(of: master, at: pose).center
            let domain = state.domains.first { $0.region.contains(Rect(center.x, center.y, center.x, center.y)) }
            for pin in master.pins where (pin.use == .power || pin.use == .ground) && !pin.isWellOnly {
                try budget.spend()
                log.checkedObjects += 1
                let name = "\(instance.name)/\(pin.name)"
                guard let net = domain?.pinNets[pin.name], let index = conductors.netIndices[net] else {
                    log.add(.init(rule: "pinWithoutNet", objects: [name]))
                    continue
                }
                guard let root = terminalRoots[.pin(instance: instance.name, pin: pin.name)],
                      supplied[index]?.contains(root) == true else {
                    log.add(.init(rule: "pinConnection", objects: [name, net]))
                    continue
                }
            }
        }
        return log.outcome(.supplyConnection, scope: scope, source: "domains and declared sources")
    }

    func wellOutcome() -> CheckOutcome {
        // FIXME(INCOMPLETE_IMPLEMENTATION): Well continuity is not computed. RevisionChecker publishes
        // this outcome for every state. It must not be reported as satisfied before the wells of
        // every placed cell come from a source that describes them.
        let count = state.instances.filter { instance in
            instance.pose != nil && rules.masters[instance.master]?.pins.contains(where: \.isWellOnly) == true
        }.count
        return CheckOutcome(name: .wellSupply, scope: "Supply pins with well shapes only", source: "cell abstracts",
                            isRequired: false, checkedObjects: count, outcome: count == 0 ? .notApplicable : .notEvaluated,
                            reason: count == 0 ? "No placed cell has such a pin."
                                : "The abstracts do not describe the wells of all cells, so well continuity is unknown.")
    }

    // FIXME(INCOMPLETE_IMPLEMENTATION): Antenna ratios are not computed. RevisionChecker
    // publishes this outcome for every state. Routing and antennaRepair must not be
    // reported as available until the ratio of every gate pin is measured here.
    func antennaOutcome() -> CheckOutcome {
        let count = state.nets.filter { !$0.wires.isEmpty }.count
        return CheckOutcome(name: .antennaRatio, scope: "Gate pins on signal nets with wires", source: "LAYER ANTENNA",
                            isRequired: false, checkedObjects: count, outcome: count == 0 ? .notApplicable : .notEvaluated,
                            reason: count == 0 ? "No signal net has a wire." : "This version does not measure antenna ratios.")
    }
}
