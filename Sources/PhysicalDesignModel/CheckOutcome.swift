/// The result of one named rule applied to one named scope.
public struct CheckOutcome: Sendable, Hashable, Codable {
    public enum Outcome: String, Sendable, Hashable, Codable {
        case satisfied, violated, notApplicable, notEvaluated
    }

    /// One violation with the facts that locate and quantify it.
    public struct Violation: Sendable, Hashable, Codable {
        public var rule: String
        public var objects: [String]
        public var layer: String?
        public var region: Rect?
        public var measured: Int64?
        public var required: Int64?

        public init(rule: String, objects: [String], layer: String? = nil, region: Rect? = nil,
                    measured: Int64? = nil, required: Int64? = nil) {
            self.rule = rule
            self.objects = objects
            self.layer = layer
            self.region = region
            self.measured = measured
            self.required = required
        }
    }

    public var name: CheckName
    public var scope: String
    /// Where the rule comes from.
    public var source: String
    public var isRequired: Bool
    public var checkedObjects: Int
    public var outcome: Outcome
    /// The exact number of violations, also beyond the report limit.
    public var violationCount: Int
    public var violations: [Violation]
    /// The premise of `notApplicable` or the reason of `notEvaluated`.
    public var reason: String?

    public init(name: CheckName, scope: String, source: String, isRequired: Bool = true, checkedObjects: Int,
                outcome: Outcome, violationCount: Int = 0, violations: [Violation] = [], reason: String? = nil) {
        self.name = name
        self.scope = scope
        self.source = source
        self.isRequired = isRequired
        self.checkedObjects = checkedObjects
        self.outcome = outcome
        self.violationCount = violationCount
        self.violations = violations
        self.reason = reason
    }
}
