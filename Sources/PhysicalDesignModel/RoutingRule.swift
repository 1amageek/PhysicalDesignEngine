/// A nondefault rule that a routing request states for some nets.
public struct RoutingRule: Sendable, Hashable, Codable {
    /// The metal of a supply net that lies on both sides of the wires.
    public struct Shielding: Sendable, Hashable, Codable {
        /// The name of the supply net.
        public var supply: String
        /// For each layer the width of the shield and its distance from the wire.
        public var layers: [WireRule.Layer]
        /// The least part of the length of the wires that has a shield on both sides, in parts per million.
        public var coveragePPM: Int64
        public init(supply: String, layers: [WireRule.Layer], coveragePPM: Int64) {
            self.supply = supply
            self.layers = layers
            self.coveragePPM = coveragePPM
        }
    }
    public var name: String
    /// The names of the nets that follow the rule.
    public var nets: [String]
    public var layers: [WireRule.Layer]
    /// The largest distance from the box around a pin, in each direction, at which a wire can follow the process.
    public var taper: Int64
    public var shield: Shielding?

    public init(name: String, nets: [String], layers: [WireRule.Layer], taper: Int64, shield: Shielding? = nil) {
        self.name = name
        self.nets = nets
        self.layers = layers
        self.taper = taper
        self.shield = shield
    }

    /// What a net keeps in the state of this rule.
    public var wireRule: WireRule { WireRule(name: name, layers: layers.sorted()) }
}
