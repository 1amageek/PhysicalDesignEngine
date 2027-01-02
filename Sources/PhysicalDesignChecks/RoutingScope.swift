import PhysicalDesignModel

/// What the request of a routing allows and demands.
public struct RoutingScope: Sendable, Hashable {
    /// The nets whose metal and protection cells can change, or `nil` for every signal net.
    public var nets: Set<String>?
    /// The layers of the wires and the part of their free tracks in each tile.
    public var capacity: RoutingCapacity
    /// The largest length by which a net can exceed the spanning tree of its pins.
    public var maximumDetour: Int64
    public var vias: Set<String>
    /// The master of the cells that the routing can add, or `nil` for none.
    public var protection: String?
    /// The nondefault rules. A selected net without one follows the process.
    public var rules: [RoutingRule]

    public init(nets: Set<String>?, capacity: RoutingCapacity, maximumDetour: Int64, vias: Set<String>, protection: String?, rules: [RoutingRule] = []) {
        self.nets = nets
        self.capacity = capacity
        self.maximumDetour = maximumDetour
        self.vias = vias
        self.protection = protection
        self.rules = rules
    }

    func selects(_ net: PhysicalState.Net) -> Bool { nets?.contains(net.name) ?? true }
}
