import PhysicalDesignModel

/// Evaluates every rule of a physical state.
///
/// The checker receives a state that was decoded from its stored bytes. It has no
/// access to constructors, so an outcome cannot repeat a constructor's assumption.
public struct RevisionChecker: Sendable {
    private let rules: ProcessRules
    private let design: MappedDesign
    private let bufferMasters: Set<String>
    private let reportLimit: Int
    private let budget: ExecutionBudget

    /// - Parameter bufferMasters: The masters that a cell library source proves to be non-inverting
    ///   buffers. An inserted buffer of any other master is a violation.
    public init(rules: ProcessRules, design: MappedDesign, bufferMasters: Set<String> = [], reportLimit: Int, budget: ExecutionBudget) {
        self.rules = rules
        self.design = design
        self.bufferMasters = bufferMasters
        self.reportLimit = reportLimit
        self.budget = budget
    }

    /// Returns the unsupported process statements that govern an object of the state.
    ///
    /// Rules that these statements hold are not part of any check, so a state that they govern cannot be published.
    public func unsupportedStatements(governing state: PhysicalState) throws -> [ProcessStatement] {
        let definitions = Dictionary(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var vias: Set<String> = [], layers: Set<String> = [], masters: Set<String> = []
        func add(_ names: some Sequence<String>, to set: inout Set<String>) throws {
            for name in names {
                try budget.spend()
                set.insert(name)
            }
        }
        for net in state.nets {
            try add(net.vias.lazy.map(\.definition), to: &vias)
            try add(net.wires.lazy.map(\.layer), to: &layers)
            try add(net.patches.lazy.map(\.layer), to: &layers)
        }
        for net in state.supplyNets {
            try add(net.vias.lazy.map(\.definition), to: &vias)
            try add(net.shapes.lazy.map(\.layer), to: &layers)
            for shield in net.shields {
                try add(shield.vias.lazy.map(\.definition), to: &vias)
                try add(shield.shapes.lazy.map(\.layer), to: &layers)
            }
        }
        for port in state.ports { try add(port.shapes.lazy.map(\.layer), to: &layers) }
        try add(state.fill.lazy.map(\.layer), to: &layers)
        try add(state.instances.lazy.map(\.master), to: &masters)
        for via in vias {
            guard let definition = definitions[via] ?? rules.vias[via] else { continue }
            layers.formUnion([definition.lower.layer, definition.cutLayer, definition.upper.layer])
        }
        return try rules.statements.filter { statement in
            try budget.spend()
            guard statement.treatment == .unsupported else { return false }
            return switch statement.scope {
            case .library: true
            case .layer: statement.subject.isEmpty ? !layers.isEmpty : layers.contains(statement.subject)
            case .via: statement.subject.isEmpty ? !vias.isEmpty : vias.contains(statement.subject)
            case .master: statement.subject.isEmpty ? !masters.isEmpty : masters.contains(statement.subject)
            }
        }
    }

    /// Returns the outcome of every check in name order.
    ///
    /// - Parameters:
    ///   - base: The state that the operation started from.
    ///   - changed: The parts that the operation is allowed to change.
    ///   - scope: What the request allows the operation to change and demands from it.
    public func check(_ state: PhysicalState, base: PhysicalState? = nil,
                      changed: Set<StatePart> = [], scope: OperationScope? = nil) throws -> [CheckOutcome] {
        let states = StateChecks(state: state, design: design, rules: rules, bufferMasters: bufferMasters, limit: reportLimit, budget: budget)
        if let range = try states.rangeOutcome() { return Self.unexamined(after: range) }
        var outcomes = try states.structureOutcomes()
        outcomes.append(try states.correspondenceOutcome())
        outcomes.append(try states.containmentOutcome())
        outcomes.append(try states.legalityOutcome(scope?.placement))
        outcomes.append(try states.densityOutcome(scope?.placement))
        outcomes.append(try states.routingLimitsOutcome(scope?.routing))
        outcomes.append(try states.tapOutcome())
        // A placement that moves nothing keeps the fill. Any other change removes it.
        let kept = try base.map { base in
            try budget.spend(base.instances.count)
            return scope?.placement != nil && base == state ? base : base.withoutFill()
        }
        outcomes.append(try states.preservationOutcome(base: kept, changed: changed, scope))

        let conductors = try ConductorSet(state, rules: rules, budget: budget)
        let metal = try ConductorChecks(conductors, rules: rules, limit: reportLimit, budget: budget)
        outcomes.append(metal.shortOutcome())
        outcomes.append(try metal.widthOutcome())
        outcomes.append(try metal.spacingOutcome())
        outcomes.append(try metal.wireRulesOutcome(state))
        outcomes.append(contentsOf: try metal.areaOutcomes())
        outcomes.append(contentsOf: try metal.cutOutcomes())
        outcomes.append(try metal.cutCountOutcome())
        let connection = try ConnectionChecks(state: state, rules: rules, conductors: conductors, metal: metal,
                                              limit: reportLimit, budget: budget)
        outcomes.append(try connection.netStateOutcome())
        outcomes.append(try connection.supplyOutcome())
        outcomes.append(try WellChecks(state: state, rules: rules, limit: reportLimit, budget: budget,
                                       isSupplied: connection.isSupplied(_:by:)).outcome())
        outcomes.append(try AntennaChecks(state: state, rules: rules, conductors: conductors, metal: metal,
                                          limit: reportLimit, budget: budget).outcome())
        return outcomes.sorted { $0.name < $1.name }
    }

    /// Returns the outcomes of a state with numbers that no check can compute with.
    private static func unexamined(after range: CheckOutcome) -> [CheckOutcome] {
        CheckName.allCases.map { name in
            guard name != range.name else { return range }
            return CheckOutcome(name: name, scope: "None", source: "none", isRequired: name != .antennaRatio && name != .wellSupply, checkedObjects: 0,
                                outcome: .notEvaluated, reason: "A number of the state is outside the accepted range.")
        }.sorted { $0.name < $1.name }
    }
}
