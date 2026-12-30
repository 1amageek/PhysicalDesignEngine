import PhysicalDesignModel


/// The sources of a setup analysis for a placement.
public struct TimingParameters: Sendable, Hashable, Codable {
    /// Cell delays and wires at one operating condition.
    public struct Corner: Sendable, Hashable, Codable {
        public var name: String
        /// Liberty assets of the process manifest that together declare every connected cell once.
        public var libraries: [String]
        /// Milliohm for each micrometer of wire.
        public var resistance: Int64
        /// Attofarad for each micrometer of wire.
        public var capacitance: Int64

        public init(name: String, libraries: [String], resistance: Int64, capacitance: Int64) {
            self.name = name
            self.libraries = libraries
            self.resistance = resistance
            self.capacitance = capacitance
        }
    }

    /// The SDC source.
    public var constraints: FileReference
    public var corners: [Corner]

    public init(constraints: FileReference, corners: [Corner]) {
        self.constraints = constraints
        self.corners = corners
    }

    /// Refuses values that no analysis can use.
    func validate() throws {
        func require(_ isValid: Bool, _ code: String, _ field: String, _ message: String, _ correction: String) throws {
            guard !isValid else { return }
            throw Refusal.input(code, field: "parameters.timing.\(field)", message, correction: correction)
        }
        try require(!corners.isEmpty, "timing_corners", "corners", "The list is empty.", "Supply at least one corner.")
        try require(Set(corners.map(\.name)).count == corners.count, "repeated_corner", "corners", "A name is repeated.", "Name each corner once.")
        for (index, corner) in corners.enumerated() {
            try require(!corner.libraries.isEmpty && Set(corner.libraries).count == corner.libraries.count, "timing_libraries",
                        "corners[\(index)].libraries", "The list is empty or repeats an asset.", "Name each Liberty asset once.")
            for (value, field) in [(corner.resistance, "resistance"), (corner.capacitance, "capacitance")] {
                try require((0...AdmittedRange.limit).contains(value), "value_range", "corners[\(index)].\(field)",
                            "The value \(value) is not between 0 and \(AdmittedRange.limit).", "Supply a value of the range.")
            }
        }
    }
}
