/// A measured value of a candidate.
public struct Measurement: Sendable, Hashable, Codable {
    public var name: String
    /// The layer, net or corner that the value belongs to.
    public var subject: String?
    public var unit: String
    public var value: Int64

    public init(name: String, subject: String? = nil, unit: String, value: Int64) {
        self.name = name
        self.subject = subject
        self.unit = unit
        self.value = value
    }

    /// Returns the ratio of two areas in parts per million.
    public static func partsPerMillion(_ part: Double, of whole: Int64) throws -> Int64 {
        let ratio = part / Double(whole) * 1_000_000
        guard ratio.isFinite, abs(ratio) < 1e18 else {
            throw Refusal(.unsupportedStatement, code: "area_range", subject: "measurements", "A ratio of areas exceeds the integer range.")
        }
        return Int64(ratio)
    }
}
