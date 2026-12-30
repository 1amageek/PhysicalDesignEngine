import PhysicalDesignModel

/// Collects violations up to a report limit and counts all of them.
struct ViolationLog {
    private let limit: Int
    private(set) var count = 0
    private(set) var reported: [CheckOutcome.Violation] = []
    var checkedObjects = 0

    init(limit: Int) { self.limit = limit }

    mutating func add(_ violation: CheckOutcome.Violation) {
        count += 1
        if reported.count < limit { reported.append(violation) }
    }

    func outcome(_ name: CheckName, scope: String, source: String, isRequired: Bool = true,
                 absent: String? = nil) -> CheckOutcome {
        let outcome: CheckOutcome.Outcome = count > 0 ? .violated : checkedObjects == 0 ? .notApplicable : .satisfied
        return CheckOutcome(name: name, scope: scope, source: source, isRequired: isRequired,
                            checkedObjects: checkedObjects, outcome: outcome, violationCount: count,
                            violations: reported,
                            reason: outcome == .notApplicable ? absent ?? "The state contains no object in the scope." : nil)
    }
}
