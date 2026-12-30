import PhysicalDesignPublication

/// One exact input file below the project root.
public struct FileReference: Sendable, Hashable, Codable {
    /// The path relative to the project root.
    public var path: String
    public var sha256: ObjectID
    public var byteCount: Int64

    public init(path: String, sha256: ObjectID, byteCount: Int64) {
        self.path = path
        self.sha256 = sha256
        self.byteCount = byteCount
    }
}
