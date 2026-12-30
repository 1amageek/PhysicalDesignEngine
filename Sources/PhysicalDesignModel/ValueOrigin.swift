/// The process source of a value that the request omitted.
public struct ValueOrigin: Sendable, Hashable, Codable {
    public var field: String
    public var source: String

    public init(field: String, source: String) {
        self.field = field
        self.source = source
    }
}
