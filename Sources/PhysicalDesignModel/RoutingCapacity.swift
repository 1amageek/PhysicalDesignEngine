/// The routing resources that an estimate of congestion may use.
public struct RoutingCapacity: Sendable, Hashable, Codable {
    public struct Layer: Sendable, Hashable, Codable {
        public var layer: String
        /// The part of the free tracks that signal nets can use.
        public var capacityPPM: Int64

        public init(layer: String, capacityPPM: Int64) {
            self.layer = layer
            self.capacityPPM = capacityPPM
        }
    }

    /// The side of a square tile.
    public var tile: Int64
    public var layers: [Layer]

    public init(tile: Int64, layers: [Layer]) {
        self.tile = tile
        self.layers = layers
    }
}
