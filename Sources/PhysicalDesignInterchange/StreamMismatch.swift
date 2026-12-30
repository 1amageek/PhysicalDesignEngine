/// Bytes that a codec wrote do not read back to the same geometry.
public struct StreamMismatch: Error, Sendable, Hashable {
    /// The first cell or DEF section that differs.
    public let cell: String
}
