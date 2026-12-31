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

    public init(nets: [String]? = nil, layers: [RoutingCapacity.Layer], tile: Int64, maximumDetour: Int64, vias: [String], protection: String? = nil) {
        self.nets = nets
        self.layers = layers
        self.tile = tile
        self.maximumDetour = maximumDetour
        self.vias = vias
        self.protection = protection
    }
}
