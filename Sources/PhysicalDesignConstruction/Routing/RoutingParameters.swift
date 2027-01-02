import PhysicalDesignModel

/// The values that `routing` consumes.
public struct RoutingParameters: Sendable, Hashable, Codable {
    /// The names of the nets to route, or `nil` for every net that belongs to no built clock tree.
    public var nets: [String]?
    /// The layers that wires can use, from the lowest to the highest, and the part of their tracks.
    public var layers: [RoutingCapacity.Layer]
    /// The side of the square tiles in which the use of tracks is limited and measured.
    public var tile: Int64
    /// The largest length by which a net can exceed the spanning tree of its pins.
    public var maximumDetour: Int64
    /// The names of the via masters that can be used, in order of preference.
    public var vias: [String]
    /// The master of the cells that protect gates against charge, or `nil` to insert none.
    public var protection: String?
    /// The nondefault rules, or `nil` for none.
    public var rules: [RoutingRule]?

    /// The limit of the track use.
    public var capacity: RoutingCapacity { RoutingCapacity(tile: tile, layers: layers) }

    public init(nets: [String]? = nil, layers: [RoutingCapacity.Layer], tile: Int64, maximumDetour: Int64, vias: [String], protection: String? = nil,
                rules: [RoutingRule]? = nil) {
        self.nets = nets
        self.layers = layers
        self.tile = tile
        self.maximumDetour = maximumDetour
        self.vias = vias
        self.protection = protection
        self.rules = rules
    }

    /// Refuses decisions that no routing can follow. The layers and masters are checked where they are read.
    func validate(for state: PhysicalState) throws {
        func require(_ isValid: Bool, _ code: String, _ field: String, _ message: String, _ correction: String) throws {
            guard !isValid else { return }
            throw Refusal.input(code, field: "parameters.\(field)", message, correction: correction)
        }
        func requireRange(_ value: Int64, _ range: ClosedRange<Int64>, _ field: String) throws {
            try require(range.contains(value), "value_range", field, "The value \(value) is not between \(range.lowerBound) and \(range.upperBound).",
                        "Supply a value of the range.")
        }
        try requireRange(tile, 1...AdmittedRange.limit, "tile")
        let tiles = Double(state.die.width / tile + 1) * Double(state.die.height / tile + 1)
        try require(tiles <= 16_000_000, "tile_count", "tile", "The tile divides the design into more than 16000000 tiles.", "Supply a larger tile.")
        try requireRange(maximumDetour, 0...AdmittedRange.limit, "maximumDetour")
        try require(!layers.isEmpty, "no_layer", "layers", "The list is empty.", "Name at least one routing layer.")
        for (index, layer) in layers.enumerated() { try requireRange(layer.capacityPPM, 0...1_000_000, "layers[\(index)].capacityPPM") }
        try require(Set(vias).count == vias.count, "repeated_via", "vias", "A via master is repeated.", "Name each master once.")
        try require(nets.map { Set($0).count == $0.count } ?? true, "repeated_net", "nets", "A net is repeated.", "Name each net once.")
    }
}
