import PhysicalDesignModel

/// Constructs the `placement` operation.
public struct Placer: Sendable {
    /// A legal placement and the value of each term of the objective.
    private struct Solution {
        var state: PhysicalState
        var pins: NetPins
        var wirelength: Int64
        /// The demand beyond the capacity of all layers, or zero when congestion has no weight.
        var overflow: Int64 = 0
    }

    private let rules: ProcessRules
    private let budget: ExecutionBudget

    public init(rules: ProcessRules, budget: ExecutionBudget) {
        self.rules = rules
        self.budget = budget
    }

    public func place(_ parameters: PlacementParameters, on base: PhysicalState) throws -> Candidate {
        try parameters.validate(for: base)
        let movable = Set(parameters.movable ?? base.instances.filter { !$0.isFixed }.map(\.name))
        // FIXME(INCOMPLETE_IMPLEMENTATION): The timing term and movable macros have no implementation. Every
        // placement request ends here when it weights timing or names a movable macro. placement must not be
        // reported as conforming to PD-22 before both have one.
        guard parameters.objective.timing == 0 else {
            throw Refusal(.unsupportedOperation, code: "unsupported_objective", subject: "parameters.objective.timing", "Timing cannot be weighted yet.")
        }
        for instance in base.instances where movable.contains(instance.name) && rules.masters[instance.master]?.kind == .block {
            throw Refusal(.unsupportedOperation, code: "movable_macro", subject: instance.name, "A macro cannot be moved yet.")
        }
        let problem = try PlacementProblem(base, movable: movable, rules: rules, budget: budget)
        guard !problem.instances.isEmpty else { return try measured(base, parameters) }
        var global = try GlobalPlacer(problem, area: base.core, target: Double(parameters.density.maximumPPM) / 1e6,
                                      weights: [Double](repeating: 1, count: problem.netCount), budget: budget)
        guard parameters.objective.congestion > 0 else {
            return try measured(finish(global.place(), problem, base, parameters, congestion: nil).state, parameters)
        }
        var map = try CongestionMap(base, capacity: parameters.congestion, rules: rules, budget: budget)
        // The weights select one of the solutions and have no influence on them. So a larger positive weight
        // never leads to a worse value of its term. The first solution is the one without a weight for
        // congestion. No solution with more overflow is a choice, so the step from zero has the same property.
        var first: Solution?, best: (cost: Double, state: PhysicalState)?, least = Double.infinity
        while true {
            var solution = try finish(global.place(), problem, base, parameters, congestion: first == nil ? nil : map)
            try map.setDemand(starts: solution.pins.starts, x: solution.pins.x, y: solution.pins.y, budget: budget)
            solution.overflow = map.overflow.reduce(0) { $0 + $1.length }
            let scale = first ?? solution
            first = scale
            let cost = Double(parameters.objective.wirelength) * Double(solution.wirelength) / Double(max(1, scale.wirelength))
                + Double(parameters.objective.congestion) * Double(solution.overflow) / Double(max(1, scale.overflow))
            if solution.overflow <= scale.overflow, best.map({ cost < $0.cost }) ?? true { best = (cost, solution.state) }
            guard solution.overflow > 0, Double(solution.overflow) < least * 0.99, global.widenCells(in: map) else { break }
            least = Double(solution.overflow)
        }
        return try measured(best?.state ?? base, parameters)
    }

    /// Makes a global placement legal and improves it.
    private func finish(_ wished: (x: [Double], y: [Double]), _ problem: PlacementProblem, _ base: PhysicalState, _ parameters: PlacementParameters,
                        congestion: CongestionMap?) throws -> Solution {
        let legal = try RowLegalizer(problem: problem, budget: budget).legalize(x: wished.x, y: wished.y)
        let layout = try PlacementLayout(problem, legal, orientations: base.rows.map(\.orientation), core: base.core, density: parameters.density,
                                         weights: [Int64](repeating: 1, count: problem.netCount), budget: budget)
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
        let pins = try NetPins(state, rules: rules, budget: budget)
        return Solution(state: state, pins: pins, wirelength: pins.halfPerimeterWirelength)
    }

    private func measured(_ state: PhysicalState, _ parameters: PlacementParameters) throws -> Candidate {
        let pins = try NetPins(state, rules: rules, budget: budget)
        var map = try CongestionMap(state, capacity: parameters.congestion, rules: rules, budget: budget)
        try map.setDemand(starts: pins.starts, x: pins.x, y: pins.y, budget: budget)
        return Candidate(state: state, measurements: [
            Measurement(name: "halfPerimeterWirelength", unit: "databaseUnit", value: pins.halfPerimeterWirelength),
        ] + map.overflow.flatMap {
            [Measurement(name: "overflow", subject: $0.layer, unit: "databaseUnit", value: $0.length),
             Measurement(name: "overflowTiles", subject: $0.layer, unit: "count", value: $0.tiles),
             Measurement(name: "maximumUse", subject: $0.layer, unit: "partsPerMillion", value: $0.maximumUsePPM)]
        })
    }
}
