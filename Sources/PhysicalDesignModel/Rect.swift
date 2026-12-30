/// A closed rectangle in database units with positive or zero extent.
public struct Rect: Sendable, Hashable, Comparable, Codable {
    public var x0: Int64
    public var y0: Int64
    public var x1: Int64
    public var y1: Int64

    /// Creates the rectangle between two opposite corners.
    public init(_ x0: Int64, _ y0: Int64, _ x1: Int64, _ y1: Int64) {
        self.x0 = min(x0, x1)
        self.y0 = min(y0, y1)
        self.x1 = max(x0, x1)
        self.y1 = max(y0, y1)
    }

    public var width: Int64 { x1 - x0 }
    public var height: Int64 { y1 - y0 }
    public var shortSide: Int64 { min(width, height) }
    public var longSide: Int64 { max(width, height) }
    public var area: Int64 { width * height }
    /// The center, rounded towards the lower left corner.
    public var center: Point { Point(x0 + width / 2, y0 + height / 2) }

    /// Returns whether the closed rectangles share at least one point.
    public func touches(_ other: Rect) -> Bool {
        x0 <= other.x1 && other.x0 <= x1 && y0 <= other.y1 && other.y0 <= y1
    }

    /// Returns whether the rectangles share an area.
    public func overlaps(_ other: Rect) -> Bool {
        x0 < other.x1 && other.x0 < x1 && y0 < other.y1 && other.y0 < y1
    }

    public func contains(_ other: Rect) -> Bool {
        x0 <= other.x0 && y0 <= other.y0 && other.x1 <= x1 && other.y1 <= y1
    }

    /// Returns the shared region, or `nil` when the rectangles do not touch.
    public func intersection(_ other: Rect) -> Rect? {
        guard touches(other) else { return nil }
        return Rect(max(x0, other.x0), max(y0, other.y0), min(x1, other.x1), min(y1, other.y1))
    }

    public func union(_ other: Rect) -> Rect {
        Rect(min(x0, other.x0), min(y0, other.y0), max(x1, other.x1), max(y1, other.y1))
    }

    /// Returns the rectangle grown by the given margins on both sides of each axis.
    public func expanded(x: Int64, y: Int64) -> Rect {
        Rect(x0 - x, y0 - y, x1 + x, y1 + y)
    }

    public func offset(by point: Point) -> Rect {
        Rect(x0 + point.x, y0 + point.y, x1 + point.x, y1 + point.y)
    }

    /// The horizontal and vertical distance between the rectangles; zero when they share a projection.
    public func gap(to other: Rect) -> (x: Int64, y: Int64) {
        (max(0, max(other.x0 - x1, x0 - other.x1)), max(0, max(other.y0 - y1, y0 - other.y1)))
    }

    public static func < (left: Rect, right: Rect) -> Bool {
        (left.x0, left.y0, left.x1, left.y1) < (right.x0, right.y0, right.x1, right.y1)
    }

    public init(from decoder: any Decoder) throws {
        try decoder.spendWork()
        var values = try decoder.unkeyedContainer()
        x0 = try values.decode(Int64.self)
        y0 = try values.decode(Int64.self)
        x1 = try values.decode(Int64.self)
        y1 = try values.decode(Int64.self)
        guard values.isAtEnd, x0 <= x1, y0 <= y1 else {
            throw DecodingError.dataCorruptedError(in: values,
                debugDescription: "A rectangle is [x0, y0, x1, y1] with x0 <= x1 and y0 <= y1.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.spendWork()
        var values = encoder.unkeyedContainer()
        for value in [x0, y0, x1, y1] { try values.encode(value) }
    }
}
