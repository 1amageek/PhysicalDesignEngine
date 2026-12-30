/// The treatment of one kind of statement in the selected process sources.
public struct ProcessStatement: Sendable, Hashable, Codable, Comparable {
    public enum Class: String, Sendable, Hashable, Codable { case evaluated, irrelevant, unsupported }

    /// The statement keyword with its scope, for example `LAYER AREA`.
    public var statement: String
    /// The layer or master that an unsupported statement governs; empty for all objects.
    public var subject: String
    public var treatment: Class
    public var reason: String

    public init(_ statement: String, subject: String = "", _ treatment: Class, _ reason: String) {
        self.statement = statement
        self.subject = subject
        self.treatment = treatment
        self.reason = reason
    }

    public static func < (left: Self, right: Self) -> Bool {
        (left.statement, left.subject) < (right.statement, right.subject)
    }
}
