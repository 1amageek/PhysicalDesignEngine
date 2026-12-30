/// The facts of an operation that ended without a revision.
public struct Refusal: Error, Sendable, Hashable, Codable {
    /// Why no revision exists.
    public enum Reason: String, Sendable, Hashable, Codable {
        case inputContract, unsupportedStatement, unsupportedOperation
        case violatedCheck, infeasible, exhaustedLimit
    }

    public var reason: Reason
    /// A stable identifier of the condition.
    public var code: String
    /// The observed condition.
    public var message: String
    /// The field, object, layer or rule that the condition concerns.
    public var subject: String
    /// The correction of the named input field. It is present only for `inputContract`.
    public var suggestedActions: [String]

    public init(_ reason: Reason, code: String, subject: String, _ message: String) {
        self.reason = reason
        self.code = code
        self.message = message
        self.subject = subject
        suggestedActions = []
    }

    /// Creates a violation of the input contract with the correction that satisfies it.
    public static func input(_ code: String, field: String, _ message: String, correction: String) -> Refusal {
        var refusal = Refusal(.inputContract, code: code, subject: field, message)
        refusal.suggestedActions = [correction]
        return refusal
    }
}
