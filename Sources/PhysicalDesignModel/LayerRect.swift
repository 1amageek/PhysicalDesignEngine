/// A rectangle on a named layer.
public struct LayerRect: Sendable, Hashable, Codable, Comparable {
    public var layer: String
    public var rect: Rect

    public init(_ layer: String, _ rect: Rect) {
        self.layer = layer
        self.rect = rect
    }

    public static func < (left: Self, right: Self) -> Bool {
        (left.layer, left.rect) < (right.layer, right.rect)
    }
}
