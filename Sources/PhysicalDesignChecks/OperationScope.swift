/// The part of an operation's request that limits what the operation can change.
public enum OperationScope: Sendable, Hashable {
    case placement(PlacementScope)
    case routing(RoutingScope)

    var placement: PlacementScope? { if case .placement(let scope) = self { scope } else { nil } }
    var routing: RoutingScope? { if case .routing(let scope) = self { scope } else { nil } }
}
