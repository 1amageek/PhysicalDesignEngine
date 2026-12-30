import PhysicalDesignModel

/// The caller's decisions for a placement. Lengths are database units.
public struct PlacementParameters: Sendable, Hashable, Codable {
    /// The importance of each term. Only the ratio of the weights matters.
    public struct Objective: Sendable, Hashable, Codable {
        public var wirelength: Int64
        public var congestion: Int64
        public var timing: Int64

        public init(wirelength: Int64, congestion: Int64, timing: Int64) {
            self.wirelength = wirelength
            self.congestion = congestion
            self.timing = timing
        }
    }

    /// The instances to move; every instance that is not fixed when absent.
    public var movable: [String]?
    public var density: DensityLimit
    public var objective: Objective
    public var congestion: RoutingCapacity
    /// The distance that other cells keep from a macro that moves.
    public var macroHalo: Int64?

    public init(movable: [String]? = nil, density: DensityLimit, objective: Objective, congestion: RoutingCapacity, macroHalo: Int64? = nil) {
        self.movable = movable
        self.density = density
        self.objective = objective
        self.congestion = congestion
        self.macroHalo = macroHalo
    }

    /// Refuses decisions that no placement can follow.
    func validate(for state: PhysicalState) throws {
        func require(_ isValid: Bool, _ code: String, _ field: String, _ message: String, _ correction: String) throws {
            guard !isValid else { return }
            throw Refusal.input(code, field: "parameters.\(field)", message, correction: correction)
        }
        func requireRange(_ value: Int64, _ range: ClosedRange<Int64>, _ field: String) throws {
            try require(range.contains(value), "value_range", field, "The value \(value) is not between \(range.lowerBound) and \(range.upperBound).",
                        "Supply a value of the range.")
        }
        try requireRange(density.tile, 1...AdmittedRange.limit, "density.tile")
        try requireRange(density.maximumPPM, 1...1_000_000, "density.maximumPPM")
        try requireRange(congestion.tile, 1...AdmittedRange.limit, "congestion.tile")
        for (side, area, field) in [(density.tile, state.core, "density.tile"), (congestion.tile, state.die, "congestion.tile")] {
            let tiles = Double(area.width / side + 1) * Double(area.height / side + 1)
            try require(tiles <= 16_000_000, "tile_count", field, "The tile divides the design into more than 16000000 tiles.", "Supply a larger tile.")
        }
        for (weight, field) in [(objective.wirelength, "wirelength"), (objective.congestion, "congestion"), (objective.timing, "timing")] {
            try requireRange(weight, 0...1000, "objective.\(field)")
        }
        try require(objective.wirelength + objective.congestion + objective.timing > 0, "objective", "objective", "Every weight is zero.",
                    "Supply a positive weight.")
        try require(!congestion.layers.isEmpty && Set(congestion.layers.map(\.layer)).count == congestion.layers.count, "repeated_layer",
                    "congestion.layers", "The list is empty or repeats a layer.", "Name each layer once.")
        for layer in congestion.layers { try requireRange(layer.capacityPPM, 0...1_000_000, "congestion.layers.\(layer.layer)") }
        guard let movable else { return }
        try require(Set(movable).count == movable.count, "repeated_instance", "movable", "An instance is repeated.", "Name each instance once.")
        let fixed = Dictionary(state.instances.map { ($0.name, $0.isFixed) }, uniquingKeysWith: { first, _ in first })
        for name in movable {
            try require(fixed[name] == false, "movable_instance", "movable", "\(name) is \(fixed[name] == nil ? "no instance" : "fixed").",
                        "Name instances of the base that are not fixed.")
        }
    }
}
