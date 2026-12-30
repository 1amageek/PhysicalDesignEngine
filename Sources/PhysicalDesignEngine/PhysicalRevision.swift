import PhysicalDesignModel
import PhysicalDesignPublication

/// An immutable physical implementation, identified by the digest of these bytes.
public struct PhysicalRevision: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 2

    public var schemaVersion = currentSchemaVersion
    public var package: String
    public var operation: OperationName
    public var request: ObjectID
    public var base: ObjectID?
    public var state: ObjectID
    /// The check outcomes of this revision.
    public var checks: ObjectID
    /// The treatment of every statement kind in the process sources.
    public var statements: ObjectID
    public var design: PhysicalDesignRequest.Design
    public var process: PhysicalDesignRequest.Process
}
