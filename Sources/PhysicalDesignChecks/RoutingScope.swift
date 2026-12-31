/// What the request of a routing allows.
public struct RoutingScope: Sendable, Hashable {
    /// The nets whose metal and protection cells can change, or `nil` for every signal net.
    public var nets: Set<String>?

    public init(nets: Set<String>?) { self.nets = nets }
}
