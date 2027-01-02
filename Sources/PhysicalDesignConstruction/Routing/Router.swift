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
        try requireRules(parameters, selected, original)
        var state = original.withoutFill()
        state = state.unrouting(Set(selected.map { state.nets[$0].name }))
        // Shields and wires with a rule of kept nets stay. Their names keep their meaning.
        try requireDistinctRules(parameters, state)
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
        let covered = addRules(parameters.rules ?? [], negotiation, to: &state)
        let measurements = RoutingMeasurement(rules: rules).measurements(of: state, parameters: parameters)
            + negotiation.field.tiles.measurements + covered
            + [Measurement(name: "protectionCells", unit: "count", value: Int64(state.instances.count - count))]
        return Candidate(state: state, measurements: measurements)
    }

    /// Records the rules and shields of the routed nets.
    ///
    /// - Returns: The covered part of each net with a shield.
    private func addRules(_ requested: [RoutingRule], _ negotiation: RoutingNegotiation, to state: inout PhysicalState) -> [Measurement] {
        var covered: [(net: String, part: Int64)] = [], used: Set<Int> = []
        for job in negotiation.jobs {
            guard let number = job.rule else { continue }
            let rule = requested[number], name = state.nets[job.net].name
            used.insert(number)
            state.nets[job.net].rule = rule.name
            guard let shield = rule.shield, let supply = state.supplyNets.firstIndex(where: { $0.name == shield.supply }) else { continue }
            if !job.metal.shield.isEmpty { state.supplyNets[supply].shields.append(.init(net: name, shapes: job.metal.shield, vias: job.metal.shieldVias)) }
            // A net without wires that the shield can cover has nothing to cover.
            let isEmpty = job.metal.shieldable == 0
            covered.append((name, isEmpty ? 1_000_000 : Int64((Double(job.metal.shielded) * 1e6 / Double(job.metal.shieldable)).rounded(.down))))
        }
        let present = Set(state.wireRules.map(\.name))
        state.wireRules += used.sorted().map { requested[$0].wireRule }.filter { !present.contains($0.name) }
        for index in state.supplyNets.indices { state.supplyNets[index].shields.sort() }
        return covered.sorted { $0.net < $1.net }.map { Measurement(name: "shieldCoverage", subject: $0.net, unit: "ppm", value: $0.part) }
    }

    /// Refuses rules that contradict the process or the base.
    private func requireRules(_ parameters: RoutingParameters, _ selected: [Int], _ state: PhysicalState) throws {
        func require(_ isValid: Bool, _ code: String, _ field: String, _ message: String, _ correction: String) throws {
            guard !isValid else { return }
            throw Refusal.input(code, field: "parameters.rules\(field)", message, correction: correction)
        }
        let names = Set(selected.map { state.nets[$0].name }), layers = Set(parameters.layers.map(\.layer)), grid = max(1, rules.manufacturingGrid)
        var rulesOfNets: Set<String> = [], ruleNames: Set<String> = []
        for (number, rule) in (parameters.rules ?? []).enumerated() {
            let place = "[\(number)]"
            try budget.spend(rule.nets.count + rule.layers.count + 1)
            try require(!rule.name.isEmpty && !rule.name.contains(where: \.isWhitespace) && ruleNames.insert(rule.name).inserted, "rule_name", "\(place).name",
                        "The name \(rule.name) is repeated, empty or contains a space.", "Give each rule another name without spaces.")
            for (index, net) in rule.nets.enumerated() {
                try require(names.contains(net), "unknown_net", "\(place).nets[\(index)]", "The request does not route a net \(net).", "Name selected signal nets.")
                try require(rulesOfNets.insert(net).inserted, "repeated_net", "\(place).nets[\(index)]", "The net \(net) already has a rule.", "Name each net in one rule.")
            }
            try require(!rule.layers.isEmpty, "no_layer", "\(place).layers", "The list is empty.", "Name at least one layer of the routing.")
            try require(Set(rule.layers.map(\.layer)).count == rule.layers.count, "repeated_layer", "\(place).layers", "A layer is repeated.", "Name each layer once.")
            try require((0...AdmittedRange.limit).contains(rule.taper) && rule.taper % grid == 0, "value_range", "\(place).taper",
                        "The value \(rule.taper) is negative, too large or no multiple of the manufacturing grid.", "Supply a multiple of \(grid).")
            for (index, values) in rule.layers.enumerated() {
                let field = "\(place).layers[\(index)]"
                guard layers.contains(values.layer), let layer = rules.layer(values.layer) else {
                    throw Refusal.input("unknown_layer", field: "parameters.rules\(field).layer", "\(values.layer) is no layer of the routing.", correction: "Name a layer of parameters.layers.")
                }
                try require(values.width >= layer.width && values.width <= min(layer.maximumWidth ?? .max, AdmittedRange.limit) && values.width % (2 * grid) == 0, "value_range",
                            "\(field).width", "The width \(values.width) is less than that of the layer, too large or no multiple of twice the manufacturing grid.",
                            "Supply a multiple of \(2 * grid) from \(layer.width) on.")
                let least = layer.spacing(width: values.width, parallelRunLength: .max)
                try require((least...AdmittedRange.limit).contains(values.spacing), "value_range", "\(field).spacing",
                            "The process needs the distance \(least) for the width \(values.width). The rule states \(values.spacing).", "Supply at least \(least).")
            }
            guard let shield = rule.shield else { continue }
            try require(state.supplyNets.contains { $0.name == shield.supply && !$0.shapes.isEmpty }, "unknown_supply", "\(place).shield.supply",
                        "The base has no supply net \(shield.supply) with metal.", "Name a supply net of the base.")
            try require((0...1_000_000).contains(shield.coveragePPM), "value_range", "\(place).shield.coveragePPM",
                        "The value \(shield.coveragePPM) is not between 0 and 1000000.", "Supply a value of the range.")
            try require(!shield.layers.isEmpty, "no_layer", "\(place).shield.layers", "The list is empty.", "Name at least one layer of the rule.")
            try require(Set(shield.layers.map(\.layer)).count == shield.layers.count, "repeated_layer", "\(place).shield.layers", "A layer is repeated.", "Name each layer once.")
            for (index, values) in shield.layers.enumerated() {
                let field = "\(place).shield.layers[\(index)]"
                guard let wire = rule.layers.first(where: { $0.layer == values.layer }), let layer = rules.layer(values.layer) else {
                    throw Refusal.input("unknown_layer", field: "parameters.rules\(field).layer", "\(values.layer) is no layer of the rule.", correction: "Name a layer of the rule.")
                }
                try require(values.width >= max(layer.minimumWidth, 1) && values.width <= min(layer.maximumWidth ?? .max, AdmittedRange.limit) && values.width % grid == 0, "value_range",
                            "\(field).width", "The width \(values.width) is not allowed on the layer or no multiple of the manufacturing grid.", "Supply a multiple of \(grid) from \(layer.minimumWidth) on.")
                let least = layer.spacing(width: max(values.width, wire.width), parallelRunLength: .max)
                try require((least...AdmittedRange.limit).contains(values.spacing) && values.spacing % grid == 0, "value_range", "\(field).spacing",
                            "The distance \(values.spacing) is less than the process needs or no multiple of the manufacturing grid.", "Supply a multiple of \(grid) from \(least) on.")
            }
        }
    }

    /// Refuses a rule whose name means something else on a net that keeps its wires.
    private func requireDistinctRules(_ parameters: RoutingParameters, _ kept: PhysicalState) throws {
        for (index, rule) in (parameters.rules ?? []).enumerated() {
            guard let present = kept.wireRules.first(where: { $0.name == rule.name }), present.layers.sorted() != rule.wireRule.layers else { continue }
            throw Refusal.input("rule_conflict", field: "parameters.rules[\(index)].name", "A net that keeps its wires has another rule \(rule.name).",
                                correction: "Use another name or the same layers, widths and distances.")
        }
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
