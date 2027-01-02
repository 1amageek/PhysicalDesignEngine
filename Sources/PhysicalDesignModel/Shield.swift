/// Supply metal beside the wires of one signal net.
///
/// A shield is stored with its supply net, which owns the metal. It goes with the wires of the signal net.
public struct Shield: Sendable, Hashable, Codable, Comparable {
    /// The signal net beside which the metal lies.
    public var net: String
    public var shapes: [LayerRect]
    public var vias: [PhysicalState.Via]
    public init(net: String, shapes: [LayerRect], vias: [PhysicalState.Via]) {
        self.net = net
        self.shapes = shapes
        self.vias = vias
    }
    public static func < (left: Self, right: Self) -> Bool { left.net < right.net }
}
