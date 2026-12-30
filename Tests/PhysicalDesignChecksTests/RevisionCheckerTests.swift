import PhysicalDesignChecks
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct RevisionCheckerTests {
    private func outcomes(_ state: PhysicalState, base: PhysicalState? = nil, changed: Set<StatePart> = [],
                          reportLimit: Int = 10) throws -> [CheckOutcome] {
        let budget = ExecutionBudget(.init(seconds: 30, work: 10_000_000, memoryBytes: 4_000_000_000))
        return try RevisionChecker(rules: ReferenceDesign.rules, design: ReferenceDesign.design,
                                   bufferMasters: ["BUF"], reportLimit: reportLimit,
                                   budget: budget).check(state, base: base, changed: changed)
    }

    @Test(arguments: Defect.legal + Defect.defective)
    func exactlyTheExpectedChecksReject(_ defect: Defect) throws {
        var state = ReferenceDesign.state
        defect.apply(&state)
        let violated = try outcomes(state).filter { $0.outcome == .violated }
        #expect(Set(violated.map(\.name)) == defect.violated, "\(violated.flatMap(\.violations))")
    }

    @Test func everyCheckHasOneOutcome() throws {
        let names = try outcomes(ReferenceDesign.state).map(\.name)
        #expect(names.count == Set(names).count)
        #expect(Set(names) == Set(CheckName.allCases))
    }

    @Test func changeOutsideTheOperationIsRejected() throws {
        var state = ReferenceDesign.state
        state.supplyNets[0].sources[0].rect = Rect(0, -50, 200, 50)
        let base = ReferenceDesign.state
        func preservation(_ changed: Set<StatePart>) throws -> CheckOutcome.Outcome? {
            try outcomes(state, base: base, changed: changed).first { $0.name == .preservation }?.outcome
        }
        #expect(try preservation([.nets]) == .violated)
        #expect(try preservation([.supply]) == .satisfied)
    }

    @Test func reportLimitKeepsTheFullCount() throws {
        var state = ReferenceDesign.state
        state.fill = (0..<4).map { LayerRect("m2", Rect(200 + $0 * 250, 300, 300 + $0 * 250, 400)) }
        let area = try #require(try outcomes(state, reportLimit: 1).first { $0.name == .metalArea })
        #expect(area.violationCount == 4)
        #expect(area.violations.count == 1)
    }

    @Test func exhaustedWorkStopsTheCheck() {
        let budget = ExecutionBudget(.init(seconds: 30, work: 5, memoryBytes: 4_000_000_000))
        let checker = RevisionChecker(rules: ReferenceDesign.rules, design: ReferenceDesign.design, reportLimit: 1, budget: budget)
        #expect(throws: ExecutionBudget.Exhausted.self) { try checker.check(ReferenceDesign.state) }
    }
}
