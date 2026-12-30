import PhysicalDesignModel
import PhysicalDesignPublication

/// The recorded outcome of one run.
public struct PhysicalDesignResult: Sendable, Hashable, Codable {
    public static let currentSchemaVersion = 1

    public enum Status: String, Sendable, Hashable, Codable { case completed, blocked, failed, cancelled }

    /// What is known about the publication of a revision.
    public enum Publication: String, Sendable, Hashable, Codable { case committed, none, unknown }

    /// A stored file of an export.
    public struct Output: Sendable, Hashable, Codable {
        public var format: String
        public var object: ObjectID
        public var byteCount: Int64
    }

    /// A fault of storage or of the implementation.
    public struct Failure: Sendable, Hashable, Codable {
        public var code: String
        public var message: String
    }

    public var schemaVersion = currentSchemaVersion
    public var run: String
    public var operation: OperationName
    /// The digest of the request without its run name.
    public var request: ObjectID
    public var status: Status
    public var publication: Publication
    public var revision: ObjectID?
    public var output: Output?
    public var checks: [CheckOutcome]
    public var measurements: [Measurement]
    public var valueOrigins: [ValueOrigin]
    public var refusal: Refusal?
    public var failure: Failure?

    init(run: String, operation: OperationName, request: ObjectID, status: Status, publication: Publication,
         revision: ObjectID? = nil, output: Output? = nil, checks: [CheckOutcome] = [], measurements: [Measurement] = [],
         valueOrigins: [ValueOrigin] = [], refusal: Refusal? = nil, failure: Failure? = nil) {
        self.run = run
        self.operation = operation
        self.request = request
        self.status = status
        self.publication = publication
        self.revision = revision
        self.output = output
        self.checks = checks
        self.measurements = measurements
        self.valueOrigins = valueOrigins
        self.refusal = refusal
        self.failure = failure
    }
}
