import PhysicalDesignModel

/// Constructs the `placement` operation.
public struct Placer: Sendable {
    private let rules: ProcessRules
    private let budget: ExecutionBudget
    private let slack: (any SlackEstimator)?

    /// - Parameter slack: Measures the setup slack. Required when the objective weights timing.
    public init(rules: ProcessRules, budget: ExecutionBudget, slack: (any SlackEstimator)? = nil) {
        self.rules = rules
        self.budget = budget
        self.slack = slack
    }

    public func place(_ parameters: PlacementParameters, on base: PhysicalState) throws -> Candidate {
        try parameters.validate(for: base)
        let objective = parameters.objective
        guard objective.timing == 0 || slack != nil else {
            throw Refusal.input("timing_corners", field: "parameters.timing", "The objective weights timing without a corner.",
                                correction: "Supply the constraints and at least one corner.")
        }
        let movable = Set(parameters.movable ?? base.instances.filter { !$0.isFixed }.map(\.name))
        // FIXME(INCOMPLETE_IMPLEMENTATION): Movable macros have no implementation. Every placement request ends
        // here when it names one. placement must not be reported as conforming to PD-22 before they have one.
        for instance in base.instances where movable.contains(instance.name) && rules.masters[instance.master]?.kind == .block {
            throw Refusal(.unsupportedOperation, code: "movable_macro", subject: instance.name, "A macro cannot be moved yet.")
        }
        let problem = try PlacementProblem(base, movable: movable, rules: rules, budget: budget)
        guard !problem.instances.isEmpty else { return try measured(base, parameters) }
        var weights = NetWeights(count: problem.netCount)
        var global = try GlobalPlacer(problem, area: base.core, target: Double(parameters.density.maximumPPM) / 1e6, weights: weights.values, budget: budget)
        var map = objective.congestion > 0 ? try CongestionMap(base, capacity: parameters.congestion, rules: rules, budget: budget) : nil
        // Which weights are positive decides the sequence of solutions. Their values only select one of them.
        var selector = SolutionSelector(objective), best = base, isFirst = true
        while true {
            let state = try finish(global.place(), problem, base, parameters, weights: weights, congestion: isFirst ? nil : map)
            isFirst = false
            let pins = try NetPins(state, rules: rules, budget: budget)
            var terms = SolutionSelector.Terms(wirelength: pins.halfPerimeterWirelength)
            try map?.setDemand(starts: pins.starts, x: pins.x, y: pins.y, budget: budget)
            if let map { terms.overflow = map.overflow.reduce(0) { $0 + $1.length } }
            let corners = objective.timing > 0 ? try slacks(state, pins) : []
            terms.negativeSlack = corners.reduce(0) { $0 - $1.totalNegative }
            if selector.add(terms) { best = state }
            guard selector.isOpen else { break }
            var isChanged = false
            if let map, terms.overflow > 0 { isChanged = global.widenCells(in: map) }
            if terms.negativeSlack > 0 {
                weights.raise(for: corners)
                global.setWeights(weights.values)
                isChanged = true
            }
            guard isChanged else { break }
        }
        return try measured(best, parameters)
    }

    /// Returns the slacks of a state whose pins all have a position.
    private func slacks(_ state: PhysicalState, _ pins: NetPins) throws -> [CornerSlack] {
        guard let slack else { return [] }
        for (index, net) in state.nets.enumerated() where pins.starts[index + 1] - pins.starts[index] != net.terminals.count {
            throw Refusal(.infeasible, code: "unplaced_pin", subject: net.name, "A pin of the net has no position, so its wires have no length.")
        }
        return try slack.slacks(for: NetTrees(pins, budget: budget))
    }

    /// Makes a global placement legal and improves it.
    private func finish(_ wished: (x: [Double], y: [Double]), _ problem: PlacementProblem, _ base: PhysicalState, _ parameters: PlacementParameters,
                        weights: NetWeights, congestion: CongestionMap?) throws -> PhysicalState {
        let legal = try RowLegalizer(problem: problem, budget: budget).legalize(x: wished.x, y: wished.y)
        let layout = try PlacementLayout(problem, legal, orientations: base.rows.map(\.orientation), core: base.core, density: parameters.density,
                                         weights: weights.sixteenths, budget: budget)
        let canMirror = problem.instances.map { rules.masters[base.instances[$0].master]?.permits(.fn) ?? false }
        var detail = DetailedPlacer(layout, canMirror: canMirror, congestion: congestion, budget: budget)
        try detail.improve()
        var state = base
        for (cell, index) in problem.instances.enumerated() {
            let place = detail.layout.current(cell), orientation = base.rows[problem.segments[place.segment].row].orientation
            let outline = detail.layout.outline(cell, place.segment, place.site)
            state.instances[index].pose = .init(at: Point(outline.x0, outline.y0),
                                                orientation: place.isMirrored ? orientation.mirroredAboutY : orientation)
        }
        let moved = Set(problem.instances.lazy.filter { state.instances[$0].pose != base.instances[$0].pose }.map { state.instances[$0].name })
        for index in state.nets.indices {
            let isMoved = state.nets[index].terminals.contains { terminal in
                if case .pin(let instance, _) = terminal { moved.contains(instance) } else { false }
            }
            if isMoved { state.nets[index] = state.nets[index].unrouted() }
        }
        return state
    }

    private func measured(_ state: PhysicalState, _ parameters: PlacementParameters) throws -> Candidate {
        let pins = try NetPins(state, rules: rules, budget: budget)
        var map = try CongestionMap(state, capacity: parameters.congestion, rules: rules, budget: budget)
        try map.setDemand(starts: pins.starts, x: pins.x, y: pins.y, budget: budget)
        var measurements = [Measurement(name: "halfPerimeterWirelength", unit: "databaseUnit", value: pins.halfPerimeterWirelength)]
        for overflow in map.overflow {
            measurements += [Measurement(name: "overflow", subject: overflow.layer, unit: "databaseUnit", value: overflow.length),
                             Measurement(name: "overflowTiles", subject: overflow.layer, unit: "count", value: overflow.tiles),
                             Measurement(name: "maximumUse", subject: overflow.layer, unit: "partsPerMillion", value: overflow.maximumUsePPM)]
        }
        for corner in try slacks(state, pins) {
            if let worst = corner.worst {
                measurements.append(Measurement(name: "worstSetupSlack", subject: corner.corner, unit: "femtosecond", value: worst))
            }
            measurements += [Measurement(name: "totalNegativeSetupSlack", subject: corner.corner, unit: "femtosecond", value: corner.totalNegative),
                             Measurement(name: "unconstrainedEndpoints", subject: corner.corner, unit: "count", value: corner.unconstrainedEndpoints)]
        }
        return Candidate(state: state, measurements: measurements)
    }
}
