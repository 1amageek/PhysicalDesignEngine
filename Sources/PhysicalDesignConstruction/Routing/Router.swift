import PhysicalDesignModel

/// Constructs the `routing` operation.
public struct Router: Sendable {
    private let rules: ProcessRules
    private let budget: ExecutionBudget
    private let searchCount: Int

    public init(rules: ProcessRules, budget: ExecutionBudget) { self.init(rules: rules, budget: budget, searchCount: 8) }

    /// - Parameter searchCount: The largest number of searches at a time. No result depends on it.
    init(rules: ProcessRules, budget: ExecutionBudget, searchCount: Int) {
        self.searchCount = searchCount
        self.rules = rules
        self.budget = budget
    }

    public func route(_ parameters: RoutingParameters, on original: PhysicalState) async throws -> Candidate {
        try parameters.validate(for: original)
        let selected = try selectedNets(parameters, original)
        var state = original.withoutFill()
        state = state.unrouting(Set(selected.map { state.nets[$0].name }))
        let negotiation = try RoutingNegotiation(state: state, nets: selected.filter { state.nets[$0].terminals.count > 1 },
                                                 parameters: parameters, rules: rules, budget: budget, searchCount: searchCount)
        try await negotiation.run()
        let count = state.instances.count
        state = negotiation.state
        for (net, metal) in negotiation.results() {
            state.nets[net].wires = metal.wires.sorted()
            state.nets[net].vias = metal.vias.sorted()
            state.nets[net].patches = metal.patches.sorted()
            state.nets[net].state = .connected
        }
        let measurements = RoutingMeasurement(rules: rules).measurements(of: state, parameters: parameters)
            + negotiation.field.tiles.measurements(rules: rules)
            + [Measurement(name: "protectionCells", unit: "count", value: Int64(state.instances.count - count))]
        return Candidate(state: state, measurements: measurements)
    }

    private func selectedNets(_ parameters: RoutingParameters, _ state: PhysicalState) throws -> [Int] {
        guard let names = parameters.nets else { return Array(state.nets.indices) }
        let places = Dictionary(uniqueKeysWithValues: state.nets.enumerated().map { ($1.name, $0) })
        return try Set(names.enumerated().map { index, name in
            guard let place = places[name] else {
                throw Refusal.input("unknown_net", field: "parameters.nets[\(index)]", "The base has no signal net \(name).",
                                    correction: "Name signal nets of the base.")
            }
            return place
        }).sorted()
    }
}
