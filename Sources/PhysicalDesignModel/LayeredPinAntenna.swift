/// The declared areas behind a pin, with one value for each layer of the process.
public struct LayeredPinAntenna: Sendable {
    public struct Gate: Sendable {
        public let oxide: AntennaRules.Oxide
        public let areas: [Double]
        /// The declared ratios of the metal inside the cell.
        public let ratios: [Double?]
        public let sideRatios: [Double?]
    }

    public let gates: [Gate]
    /// Diffusion area on each layer, or `nil` where the pin reaches none.
    public let diffusion: [Double?]
    /// Conductor area inside the cell.
    public let areas: [Double]
    public let sideAreas: [Double]
    /// Whether the source tells how much gate area is behind the pin.
    public let isKnown: Bool

    public init(_ pin: ProcessRules.Master.Pin, rules: ProcessRules) {
        let antenna = pin.antenna ?? PinAntenna()
        /// The value of the closest declared layer at or below each layer.
        func carried(_ values: PinAntenna.Values) -> [Double?] {
            var last = values.common
            return rules.layers.map { layer in
                if let value = values.layers[layer.name] { last = value }
                return last
            }
        }
        func partial(_ layer: ProcessRules.Layer, _ metal: PinAntenna.Values, _ cut: PinAntenna.Values) -> Double {
            let values = layer.kind == .routing ? metal : cut
            return values.layers[layer.name] ?? values.common ?? 0
        }
        gates = AntennaRules.Oxide.allCases.compactMap { oxide -> Gate? in
            guard let areas = antenna.gateAreas[oxide], !areas.isEmpty else { return nil }
            return Gate(oxide: oxide, areas: carried(areas).map { $0 ?? 0 },
                        ratios: rules.layers.map { ($0.kind == .routing ? antenna.metalRatios : antenna.cutRatios)[oxide]?[$0.name] },
                        sideRatios: rules.layers.map { $0.kind == .routing ? antenna.metalSideRatios[oxide]?[$0.name] : nil })
        }
        var diffusion = carried(antenna.diffusionArea)
        // The standard gives a driving pin without a declared area a diffusion of zero area.
        if pin.direction == .output || pin.direction == .bidirectional { diffusion = diffusion.map { $0 ?? 0 } }
        self.diffusion = diffusion
        areas = rules.layers.map { partial($0, antenna.metalArea, antenna.cutArea) }
        sideAreas = rules.layers.map { $0.kind == .routing ? partial($0, antenna.metalSideArea, .init()) : 0 }
        isKnown = !gates.isEmpty || !antenna.diffusionArea.isEmpty || pin.direction == .output
    }
}
