/// The treatment of one kind of statement in the selected process sources.
public struct ProcessStatement: Sendable, Hashable, Codable, Comparable {
    public enum Class: String, Sendable, Hashable, Codable { case evaluated, irrelevant, unsupported }

    /// The kind of object that a statement governs.
    public enum Scope: String, Sendable, Hashable, Codable { case library, layer, via, master }

    /// The statement keyword with its scope, for example `LAYER AREA`.
    public var statement: String
    public var scope: Scope
    /// The layer, via or master that an unsupported statement governs; empty for all objects of the scope.
    public var subject: String
    public var treatment: Class
    public var reason: String

    public init(_ statement: String, scope: Scope, subject: String = "", _ treatment: Class, _ reason: String) {
        self.scope = scope
        self.statement = statement
        self.subject = subject
        self.treatment = treatment
        self.reason = reason
    }

    public static func < (left: Self, right: Self) -> Bool {
        (left.statement, left.subject, left.reason) < (right.statement, right.subject, right.reason)
    }
}
