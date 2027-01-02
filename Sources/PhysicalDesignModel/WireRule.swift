/// The width and spacing that the wires of some nets have on stated layers instead of those of the process.
public struct WireRule: Sendable, Hashable, Codable, Comparable {
    /// The values of one layer. Wires on a layer without an entry follow the process.
    public struct Layer: Sendable, Hashable, Codable, Comparable {
        public var layer: String
        public var width: Int64
        /// The least distance between a wire and the metal of all other nets except its shield.
        public var spacing: Int64
        public init(layer: String, width: Int64, spacing: Int64) {
            self.layer = layer
            self.width = width
            self.spacing = spacing
        }
        public static func < (left: Self, right: Self) -> Bool { (left.layer, left.width, left.spacing) < (right.layer, right.width, right.spacing) }
    }
    public var name: String
    public var layers: [Layer]
    public init(name: String, layers: [Layer]) {
        self.name = name
        self.layers = layers
    }
    public static func < (left: Self, right: Self) -> Bool { left.name < right.name }

    /// Returns the values that govern a wire, or `nil` when the wire follows the process.
    public func values(of wire: PhysicalState.Wire) -> Layer? { wire.role == .taper ? nil : layers.first { $0.layer == wire.layer } }
}
