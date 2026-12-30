import PhysicalDesignChecks
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct WellTests {
    /// Inverters have wells without contacts. The tap connects both wells to its metal.
    private static let rules: ProcessRules = {
        var rules = ReferenceDesign.rules
        func wells(_ width: Int64, n: String, p: String) -> [ProcessRules.Master.Well] {
            [.init(kind: .n, rect: Rect(0, 500, width, 1050), pin: n), .init(kind: .p, rect: Rect(20, 0, 40, 20), pin: p)]
        }
        rules.masters["INV"]!.pins += [.init(name: "VPB", direction: .bidirectional, use: .power, shapes: [], isWellOnly: true),
                                       .init(name: "VNB", direction: .bidirectional, use: .ground, shapes: [], isWellOnly: true)]
        rules.masters["INV"]!.wells = wells(400, n: "VPB", p: "VNB")
        rules.masters["TAP"]!.pins = [
            .init(name: "VN", direction: .bidirectional, use: .ground, shapes: [LayerRect("m1", Rect(0, -50, 100, 50))]),
            .init(name: "VP", direction: .bidirectional, use: .power, shapes: [LayerRect("m1", Rect(0, 950, 100, 1050))]),
        ]
        rules.masters["TAP"]!.wells = wells(100, n: "VP", p: "VN")
        return rules
    }()

    /// The inverters of the reference state cover 200 to 600 and 1000 to 1400.
    private static func state(taps: [Int64], gaps: [Int64] = []) -> PhysicalState {
        var state = ReferenceDesign.state
        for (master, position) in taps.map({ ("TAP", $0) }) + gaps.map({ ("GAP", $0) }) {
            state.instances.append(.init(name: "x\(position)", master: master, pose: .init(at: Point(position, 0), orientation: .n),
                                         origin: .physicalOnly, reason: "well"))
        }
        state.domains[0].pinNets.merge(["VPB": "VPWR", "VNB": "VGND"]) { $1 }
        return state.canonical()
    }

    private static func outcome(_ state: PhysicalState, _ rules: ProcessRules = rules) throws -> CheckOutcome {
        let budget = ExecutionBudget(.init(seconds: 30, work: 10_000_000, memoryBytes: 4_000_000_000))
        return try #require(try RevisionChecker(rules: rules, design: ReferenceDesign.design, reportLimit: 100, budget: budget).check(state)
            .first { $0.name == .wellSupply })
    }

    private static func facts(_ outcome: CheckOutcome) -> [String] { outcome.violations.map { "\($0.rule) \($0.objects.joined(separator: " "))" } }

    @Test func everyWellWithAContactIsSupplied() throws {
        let outcome = try Self.outcome(Self.state(taps: [600, 900]))
        #expect(outcome.outcome == .satisfied && outcome.checkedObjects == 3, "\(outcome)")
    }

    @Test(arguments: [([600], ["wellContact u2/VPB VPWR"]), ([900], ["wellContact u1/VPB VPWR"]),
                      // The well of a distant tap is a well of its own. One tap serves the whole substrate.
                      ([1800], ["wellContact u1/VPB VPWR", "wellContact u2/VPB VPWR"])] as [([Int64], [String])])
    func wellWithoutAContactIsFound(_ taps: [Int64], _ expected: [String]) throws {
        #expect(Self.facts(try Self.outcome(Self.state(taps: taps))) == expected)
    }

    @Test func substrateWithoutAContactIsFound() throws {
        #expect(Self.facts(try Self.outcome(Self.state(taps: []))) ==
            ["wellContact u1/VPB VPWR", "wellContact u1/VNB VGND", "wellContact u2/VPB VPWR"])
    }

    /// Metal that does not reach a source supplies nothing.
    @Test func contactNeedsASuppliedRail() throws {
        var state = Self.state(taps: [600, 900])
        state.supplyNets[state.supplyNets.firstIndex { $0.name == "VPWR" }!].sources = []
        #expect(Self.facts(try Self.outcome(state)) == ["wellContact u1/VPB VPWR", "wellContact u2/VPB VPWR"])
    }

    @Test func wellOfTwoNetsIsFound() throws {
        var state = Self.state(taps: [600, 900])
        state.domains[0].pinNets["VPB"] = "VGND"
        #expect(Self.facts(try Self.outcome(state)) == ["wellNet u1/VPB VGND VPWR", "wellNet u2/VPB VGND VPWR"])
        state.domains[0].pinNets["VPB"] = nil
        #expect(Self.facts(try Self.outcome(state)) == ["pinWithoutNet u1/VPB", "pinWithoutNet u2/VPB"])
    }

    /// Wells that touch in one corner do not conduct.
    @Test func cornerDoesNotJoinWells() throws {
        var rules = Self.rules
        rules.masters["TAP"]!.wells[0].rect = Rect(0, 1050, 100, 1100)
        try #require(rules.masters["TAP"]!.wells[0].kind == .n)
        #expect(Self.facts(try Self.outcome(Self.state(taps: [600, 900]), rules)) == ["wellContact u1/VPB VPWR", "wellContact u2/VPB VPWR"])
    }

    @Test func undescribedWellsAreNotAccepted() throws {
        let outcome = try Self.outcome(Self.state(taps: [600, 900], gaps: [700]))
        #expect(outcome.outcome == .notEvaluated && outcome.reason?.contains("GAP") == true)
        #expect(try Self.outcome(Self.state(taps: [600], gaps: [700])).outcome == .violated)
        #expect(try Self.outcome(ReferenceDesign.state, ReferenceDesign.rules).outcome == .notApplicable)
    }
}
