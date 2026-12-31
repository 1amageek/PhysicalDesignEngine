import PhysicalDesignModel

/// Constructs the `routing` operation.
public struct Router: Sendable {
    private let rules: ProcessRules
    private let budget: ExecutionBudget

    public init(rules: ProcessRules, budget: ExecutionBudget) {
        self.rules = rules
        self.budget = budget
    }

    public func route(_ parameters: RoutingParameters, on original: PhysicalState) throws -> Candidate {
        let selected = try selectedNets(parameters, original)
        var state = original.withoutFill()
        for net in selected { state.nets[net] = state.nets[net].unrouted() }
        let negotiation = try RoutingNegotiation(state: state, nets: selected.filter { state.nets[$0].terminals.count > 1 },
                                                 parameters: parameters, rules: rules, budget: budget)
        try negotiation.run()
        for (net, metal) in negotiation.results() {
            state.nets[net].wires = metal.wires.sorted()
            state.nets[net].vias = metal.vias.sorted()
            state.nets[net].patches = metal.patches.sorted()
            state.nets[net].state = .connected
        }
        return Candidate(state: state, measurements: RoutingMeasurement(rules: rules).measurements(of: state, parameters: parameters))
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
