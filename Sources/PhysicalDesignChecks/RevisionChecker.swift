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

    /// Returns the outcome of every check in name order.
    ///
    /// - Parameters:
    ///   - base: The state that the operation started from.
    ///   - changed: The parts that the operation is allowed to change.
    public func check(_ state: PhysicalState, base: PhysicalState? = nil,
                      changed: Set<StatePart> = []) throws -> [CheckOutcome] {
        let states = StateChecks(state: state, design: design, rules: rules, bufferMasters: bufferMasters, limit: reportLimit, budget: budget)
        var outcomes = try states.structureOutcomes()
        outcomes.append(try states.correspondenceOutcome())
        outcomes.append(try states.containmentOutcome())
        outcomes.append(try states.legalityOutcome())
        outcomes.append(try states.tapOutcome())
        outcomes.append(states.preservationOutcome(base: base, changed: changed))

        let conductors = try ConductorSet(state, rules: rules, budget: budget)
        let metal = try ConductorChecks(conductors, rules: rules, limit: reportLimit, budget: budget)
        outcomes.append(metal.shortOutcome())
        outcomes.append(try metal.widthOutcome())
        outcomes.append(try metal.spacingOutcome())
        outcomes.append(contentsOf: try metal.areaOutcomes())
        outcomes.append(contentsOf: try metal.cutOutcomes())
        let connection = try ConnectionChecks(state: state, rules: rules, conductors: conductors, metal: metal,
                                              limit: reportLimit, budget: budget)
        outcomes.append(try connection.netStateOutcome())
        outcomes.append(try connection.supplyOutcome())
        outcomes.append(connection.wellOutcome())
        outcomes.append(connection.antennaOutcome())
        return outcomes.sorted { $0.name < $1.name }
    }
}
