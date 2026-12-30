import PhysicalDesignChecks
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Rules that depend on nearby cuts, on the width of the metal or on an obstruction.
///
/// Each rule has a case at its limit and one that is a grid step of 5 beyond it.
@Suite struct ConditionalRuleTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let violated: Set<CheckName>
        let rules: @Sendable (inout ProcessRules) -> Void
        let state: @Sendable (inout PhysicalState) -> Void

        init(_ name: String, _ violated: Set<CheckName>, rules: @escaping @Sendable (inout ProcessRules) -> Void,
             state: @escaping @Sendable (inout PhysicalState) -> Void = { _ in }) {
            testDescription = name
            self.violated = violated
            self.rules = rules
            self.state = state
        }
    }

    /// Replaces the via of the net `out` by a column of cuts of 50 with equal gaps.
    private static func column(_ count: Int64, gap: Int64) -> @Sendable (inout PhysicalState) -> Void {
        { state in
            let cuts = (0..<count).map { Rect(-25, -25 + $0 * (50 + gap), 25, 25 + $0 * (50 + gap)) }
            state.viaDefinitions = [ReferenceDesign.via("X", cuts: cuts, metal: Rect(-50, -50, 50, 25 + (count - 1) * (50 + gap) + 25))]
            state.nets[state.nets.firstIndex { $0.name == "out" }!].vias[0].definition = "X"
        }
    }

    private static func adjacent(_ spacing: Int64, count: Int = 2, within: Int64) -> @Sendable (inout ProcessRules) -> Void {
        { $0.layers[1].adjacentCutSpacing = .init(spacing: spacing, count: count, within: within) }
    }

    private static func cuts(on layer: Int, _ rule: ProcessRules.Layer.WideMetalCuts) -> @Sendable (inout ProcessRules) -> Void {
        { $0.layers[layer].wideMetalCuts = [rule] }
    }

    /// Gives the cell GAP an obstruction. Its left edge is 150 from the metal of the net `out`.
    private static func obstruction(_ rect: Rect, _ condition: ProcessRules.Master.SpacingCondition?) -> @Sendable (inout ProcessRules) -> Void {
        { $0.masters["GAP"]?.obstructions = [.init(LayerRect("m2", rect), condition: condition)] }
    }

    private static let gapCell: @Sendable (inout PhysicalState) -> Void = {
        $0.instances.append(.init(name: "gap", master: "GAP", pose: .init(at: Point(1500, 0), orientation: .n),
                                  origin: .physicalOnly, reason: "gap"))
    }
    private static let thin = Rect(0, 300, 100, 700), wide = Rect(0, 300, 350, 700)

    static let cases: [Case] = [
        Case("crowded cuts at the larger distance", [], rules: adjacent(90, within: 100), state: column(3, gap: 90)),
        Case("crowded cuts below the larger distance", [.cutSpacing], rules: adjacent(90, within: 100), state: column(3, gap: 85)),
        Case("cuts at the crowding distance", [], rules: adjacent(120, within: 100), state: column(3, gap: 100)),
        Case("cuts below the crowding distance", [.cutSpacing], rules: adjacent(120, within: 100), state: column(3, gap: 95)),
        Case("one cut fewer than the crowding count", [], rules: adjacent(120, within: 100), state: column(2, gap: 60)),

        Case("one cut on metal of the limiting width", [], rules: cuts(on: 2, .init(count: 2, width: 100))),
        Case("one cut on wider metal", [.cutCount], rules: cuts(on: 2, .init(count: 2, width: 95))),
        Case("two cuts on wider metal", [], rules: cuts(on: 2, .init(count: 2, width: 95)), state: column(2, gap: 60)),
        Case("rule for vias from below on upper metal", [.cutCount], rules: cuts(on: 2, .init(side: .below, count: 2, width: 95))),
        Case("rule for vias from above on upper metal", [], rules: cuts(on: 2, .init(side: .above, count: 2, width: 95))),
        Case("rule for vias from above on lower metal", [.cutCount], rules: cuts(on: 0, .init(side: .above, count: 2, width: 95))),
        Case("cuts close enough to count together", [], rules: cuts(on: 2, .init(count: 2, width: 95, within: 65)), state: column(2, gap: 60)),
        Case("cuts too far apart to count together", [.cutCount], rules: cuts(on: 2, .init(count: 2, width: 95, within: 60)),
             state: column(2, gap: 60)),

        Case("obstruction at its own distance", [], rules: obstruction(thin, .minimumSpacing(150)), state: gapCell),
        Case("obstruction below its own distance", [.metalSpacing], rules: obstruction(thin, .minimumSpacing(155)), state: gapCell),
        Case("wide obstruction with its drawn width", [.metalSpacing], rules: obstruction(wide, nil), state: gapCell),
        Case("wide obstruction as minimum width", [], rules: obstruction(wide, .effectiveWidth(0)), state: gapCell),
        Case("obstruction with the limiting width", [], rules: obstruction(thin, .effectiveWidth(300)), state: gapCell),
        Case("obstruction with a larger width", [.metalSpacing], rules: obstruction(thin, .effectiveWidth(305)), state: gapCell),
    ]

    private func budget() -> ExecutionBudget { ExecutionBudget(.init(seconds: 30, work: 10_000_000, memoryBytes: 4_000_000_000)) }

    @Test(arguments: cases)
    func exactlyTheExpectedChecksReject(_ item: Case) throws {
        var rules = ReferenceDesign.rules, state = ReferenceDesign.state
        item.rules(&rules)
        item.state(&state)
        let violated = try RevisionChecker(rules: rules, design: ReferenceDesign.design, reportLimit: 10, budget: budget())
            .check(state).filter { $0.outcome == .violated }
        #expect(Set(violated.map(\.name)) == item.violated, "\(violated.flatMap(\.violations))")
    }

    @Test(arguments: [
        (ProcessStatement.Scope.layer, "v1", true), (.layer, "v2", false), (.layer, "", true),
        (.via, "V", true), (.via, "W", false), (.master, "INV", true), (.master, "INV2", false), (.library, "", true),
    ])
    func onlyStatementsAboutUsedObjectsGovernTheState(_ scope: ProcessStatement.Scope, _ subject: String, _ governs: Bool) throws {
        var rules = ReferenceDesign.rules
        rules.statements = [ProcessStatement("RULE", scope: scope, subject: subject, .unsupported, "Test."),
                            ProcessStatement("OTHER", scope: .library, .irrelevant, "Test.")]
        let checker = RevisionChecker(rules: rules, design: ReferenceDesign.design, reportLimit: 0, budget: budget())
        #expect(try checker.unsupportedStatements(governing: ReferenceDesign.state).map(\.statement) == (governs ? ["RULE"] : []))
    }
}
