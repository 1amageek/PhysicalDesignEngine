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
}
