/// The shapes of a via around its origin.
public struct ViaDefinition: Sendable, Hashable, Codable, Comparable {
    public var name: String
    public var lower: LayerRect
    public var cutLayer: String
    public var cuts: [Rect]
    public var upper: LayerRect

    public init(name: String, lower: LayerRect, cutLayer: String, cuts: [Rect], upper: LayerRect) {
        self.name = name
        self.lower = lower
        self.cutLayer = cutLayer
        self.cuts = cuts.sorted()
        self.upper = upper
    }

    public static func < (left: Self, right: Self) -> Bool { left.name < right.name }
}
