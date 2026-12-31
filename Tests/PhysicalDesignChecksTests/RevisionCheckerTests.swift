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

    /// The two inverters cover 800 of the 2000 units of the row.
    @Test(arguments: [(400_000, true), (399_999, false)]) func densityLimitIsExact(_ limit: Int64, _ isSatisfied: Bool) throws {
        let scope = PlacementScope(movable: nil, density: .init(tile: 2000, maximumPPM: limit))
        #expect(try placementViolations(ReferenceDesign.state, scope) == (isSatisfied ? [] : [.placementDensity]))
        // In tiles of half the size, the second inverter alone covers 400 of 1000 units.
        #expect(try placementViolations(ReferenceDesign.state, .init(movable: nil, density: .init(tile: 1000, maximumPPM: limit))) == (isSatisfied ? [] : [.placementDensity]))
    }

    @Test func fixedCellsTakeAwayFreeArea() throws {
        // 400 of the 1600 units that the first inverter leaves free.
        func scope(_ limit: Int64) -> PlacementScope { .init(movable: ["u2"], density: .init(tile: 2000, maximumPPM: limit)) }
        #expect(try placementViolations(ReferenceDesign.state, scope(250_000)) == [])
        #expect(try placementViolations(ReferenceDesign.state, scope(249_999)) == [.placementDensity])
    }

    @Test func aPlacementChangesOnlyWhatItsRequestNames() throws {
        let scope = PlacementScope(movable: ["u2"], density: .init(tile: 2000, maximumPPM: 1_000_000)), base = ReferenceDesign.state
        func violations(_ change: (inout PhysicalState) -> Void) throws -> [CheckName] {
            var state = base
            change(&state)
            return try placementViolations(state, scope)
        }
        func move(_ index: Int, _ state: inout PhysicalState, stripping nets: [Int]) {
            state.instances[index].pose?.at.x += 100
            for net in nets { state.nets[net] = state.nets[net].unrouted() }
        }
        #expect(try violations { move(1, &$0, stripping: [1, 2]) } == [])
        // A net of the moved pin keeps its metal, and a net without a moved pin loses it.
        #expect(try violations { move(1, &$0, stripping: [1]) }.contains(.preservation))
        #expect(try violations { move(1, &$0, stripping: [0, 1, 2]) } == [.preservation])
        #expect(try violations { move(0, &$0, stripping: [0, 1]) } == [.preservation])
        #expect(try violations { $0.instances[1].isFixed = true } == [.preservation])
        #expect(try violations { $0.instances[1].pose = nil; for net in [1, 2] { $0.nets[net] = $0.nets[net].unrouted() } }.contains(.cellLegality))
    }

    private func placementViolations(_ state: PhysicalState, _ scope: PlacementScope) throws -> [CheckName] {
        try RevisionChecker(rules: ReferenceDesign.rules, design: ReferenceDesign.design, reportLimit: 5, budget: .ample)
            .check(state, base: ReferenceDesign.state, changed: [.instances, .nets], scope: .placement(scope)).filter { $0.outcome == .violated }.map(\.name)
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

    private func violated(_ state: PhysicalState, _ change: (inout ProcessRules) -> Void) throws -> [CheckName] {
        var rules = ReferenceDesign.rules
        change(&rules)
        let budget = ExecutionBudget(.init(seconds: 30, work: 10_000_000, memoryBytes: 4_000_000_000))
        return try RevisionChecker(rules: rules, design: ReferenceDesign.design, reportLimit: 5, budget: budget).check(state)
            .filter { $0.outcome == .violated }.map(\.name)
    }

    /// A wire can use every part of its pin, also where the pin is drawn in pieces below one obstruction.
    @Test func wireOnAPinInPiecesIsNoShort() throws {
        let found = try violated(ReferenceDesign.state) { rules in
            let pin = Rect(50, 400, 150, 500), index = rules.masters["INV"]!.pins.firstIndex { $0.name == "A" }!
            rules.masters["INV"]!.pins[index].shapes = [LayerRect("m1", Rect(50, 400, 100, 500)), LayerRect("m1", Rect(100, 400, 150, 500))]
            rules.masters["INV"]!.obstructions = [.init(LayerRect("m1", pin))]
        }
        #expect(found == [])
    }

    @Test func viaOfTheTechnologyLiesOnTheGrid() throws {
        #expect(try violated(ReferenceDesign.state) { $0.vias["V"]!.lower.rect.x1 += 1 } == [.manufacturingGrid])
    }

    @Test(arguments: [Int64.min, Int64.max, AdmittedRange.limit + 1])
    func numbersOutsideTheRangeEndTheExamination(_ value: Int64) throws {
        let changes: [(inout PhysicalState) -> Void] = [
            { $0.die.x0 = min($0.die.x0, value) }, { $0.die.x1 = max($0.die.x1, value) }, { $0.instances[0].pose!.at.x = value },
            { $0.nets[0].wires[0].to.x = value }, { $0.nets[0].wires[0].width = value }, { $0.rows[0].count = value },
            { $0.nets[2].vias[0].at.y = value }, { $0.fill = [LayerRect("m1", Rect(0, 0, 100, value))] },
        ]
        for change in changes {
            var state = ReferenceDesign.state
            change(&state)
            guard state != ReferenceDesign.state else { continue }
            let found = try outcomes(state)
            #expect(Set(found.map(\.name)) == Set(CheckName.allCases))
            #expect(found.allSatisfy { $0.outcome == ($0.name == .structure ? .violated : .notEvaluated) })
        }
    }

    /// A cell at the end of the range reaches beyond it.
    @Test func placedShapesOutsideTheRangeEndTheExamination() throws {
        var state = ReferenceDesign.state
        state.instances[0].pose!.at.x = AdmittedRange.limit
        #expect(try outcomes(state).first { $0.name == .structure }?.violations.first?.rule == "coordinateRange")
    }
}
