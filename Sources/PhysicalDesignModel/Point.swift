/// A location in database units.
public struct Point: Sendable, Hashable, Comparable, Codable {
    public var x: Int64
    public var y: Int64

    public init(_ x: Int64, _ y: Int64) {
        self.x = x
        self.y = y
    }

    public static func < (left: Point, right: Point) -> Bool {
        (left.x, left.y) < (right.x, right.y)
    }

    public init(from decoder: any Decoder) throws {
        try decoder.spendWork()
        var values = try decoder.unkeyedContainer()
        x = try values.decode(Int64.self)
        y = try values.decode(Int64.self)
        guard values.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: values, debugDescription: "A point has two coordinates.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.spendWork()
        var values = encoder.unkeyedContainer()
        try values.encode(x)
        try values.encode(y)
    }
}
