/// The largest part of the free row area that cells may cover in each tile.
public struct DensityLimit: Sendable, Hashable, Codable {
    /// The side of a square tile.
    public var tile: Int64
    public var maximumPPM: Int64

    public init(tile: Int64, maximumPPM: Int64) {
        self.tile = tile
        self.maximumPPM = maximumPPM
    }

    /// Returns the area that cells may cover of a free area.
    public func allowedArea(of free: Int64) -> Int64 {
        // The product exceeds 64 bits for the largest tiles.
        Int64(1_000_000).dividingFullWidth(free.multipliedFullWidth(by: maximumPPM)).quotient
    }
}
