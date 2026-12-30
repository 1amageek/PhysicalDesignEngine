import PhysicalDesignChecks
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Every expected ratio is computed by hand from the drawn rectangles.
@Suite struct AntennaTests {
    private typealias Values = PinAntenna.Values

    /// Input pins have a gate of 0.01 square microns. Metal is 0.2 microns thick.
    private static func rules(_ limits: [String: AntennaRules], input: PinAntenna? = PinAntenna(gateAreas: [.oxide1: .init(common: 0.01)]),
                              output: PinAntenna? = nil) -> ProcessRules {
        var rules = ReferenceDesign.rules
        for index in rules.layers.indices {
            if rules.layers[index].kind == .routing { rules.layers[index].thickness = 0.2 }
            if let limit = limits[rules.layers[index].name] { rules.layers[index].antenna = [.oxide1: limit] }
        }
        for index in rules.masters["INV"]!.pins.indices {
            switch rules.masters["INV"]!.pins[index].name {
            case "A": rules.masters["INV"]!.pins[index].antenna = input
            case "Y": rules.masters["INV"]!.pins[index].antenna = output
            default: break
            }
        }
        return rules
    }

    private static func outcome(_ rules: ProcessRules, _ state: PhysicalState = ReferenceDesign.state) throws -> CheckOutcome {
        let budget = ExecutionBudget(.init(seconds: 30, work: 10_000_000, memoryBytes: 4_000_000_000))
        return try #require(try RevisionChecker(rules: rules, design: ReferenceDesign.design, reportLimit: 100, budget: budget).check(state)
            .first { $0.name == .antennaRatio })
    }

    /// Returns the thousandths that the check measures at the gate of the net `in`, with limits of zero.
    private static func measured(_ rules: ProcessRules, _ state: PhysicalState = ReferenceDesign.state) throws -> [String: Int64] {
        let violations = try outcome(rules, state).violations.filter { $0.objects == ["in", "u1/A"] }
        return Dictionary(violations.map { ("\($0.layer ?? "") \($0.rule)", $0.measured ?? -1) }, uniquingKeysWith: { _, _ in -1 })
    }

    private static let zero = AntennaRules(plain: [.area: 0, .cumulativeArea: 0, .sideArea: 0, .cumulativeSideArea: 0])
    private static let zeroCut = AntennaRules(plain: [.area: 0, .cumulativeArea: 0])

    /// The net `in` with one bridge on m2 between its port and its gate.
    private static var bridged: PhysicalState {
        var state = ReferenceDesign.state
        state.nets[0].wires = [.init(layer: "m2", from: Point(0, 450), to: Point(300, 450), width: 100, fromExtension: 50, toExtension: 50)]
        state.nets[0].vias = [.init(definition: "V", at: Point(0, 450)), .init(definition: "V", at: Point(300, 450))]
        return state
    }

    @Test func areaAndSidewallOfMergedMetal() throws {
        // 550 by 100: 0.055 / 0.01, and 1.3 of edge times 0.2 / 0.01.
        #expect(try Self.measured(Self.rules(["m1": Self.zero])) ==
            ["m1 area": 5500, "m1 cumulativeArea": 5500, "m1 sideArea": 26_000, "m1 cumulativeSideArea": 26_000])
        // The patch adds 0.01 of area and overhangs, which gives 1.6 of edge.
        var state = ReferenceDesign.state
        state.nets[0].patches = [LayerRect("m1", Rect(300, 500, 400, 600))]
        #expect(try Self.measured(Self.rules(["m1": Self.zero]), state) ==
            ["m1 area": 6500, "m1 cumulativeArea": 6500, "m1 sideArea": 32_000, "m1 cumulativeSideArea": 32_000])
    }

    /// The metal of the port is not connected to the gate before m2 exists.
    @Test func laterConnectionsDoNotCount() throws {
        #expect(try Self.measured(Self.rules(["m1": Self.zero, "v1": Self.zeroCut, "m2": Self.zero]), Self.bridged) == [
            "m1 area": 1000, "m1 cumulativeArea": 1000, "m1 sideArea": 8000, "m1 cumulativeSideArea": 8000,
            "v1 area": 250, "v1 cumulativeArea": 250,
            "m2 area": 4000, "m2 cumulativeArea": 5000, "m2 sideArea": 20_000, "m2 cumulativeSideArea": 28_000,
        ])
    }

    @Test func metalInsideTheCellCountsOnce() throws {
        // 0.02 of inner metal: (0.055 + 0.02) / 0.01. The declared ratio of 3 already holds it: 3 + 5.5.
        let gate: [AntennaRules.Oxide: Values] = [.oxide1: .init(common: 0.01)]
        let partial = PinAntenna(gateAreas: gate, metalArea: .init(layers: ["m1": 0.02]))
        #expect(try Self.measured(Self.rules(["m1": Self.zeroCut], input: partial)) == ["m1 area": 7500, "m1 cumulativeArea": 7500])
        let declared = PinAntenna(gateAreas: gate, metalArea: .init(layers: ["m1": 0.02]), metalRatios: [.oxide1: ["m1": 3]])
        #expect(try Self.measured(Self.rules(["m1": Self.zeroCut], input: declared)) == ["m1 area": 7500, "m1 cumulativeArea": 8500])
    }

    @Test func gatesOfOneConductorShareItsArea() throws {
        // Both inputs are on the net, which has 1350 by 100 of m1 on one line and 0.02 of gates.
        var state = ReferenceDesign.state
        state.nets[0].terminals.append(.pin(instance: "u2", pin: "A"))
        state.nets[0].wires[0].to.x = 1100
        state.nets.removeAll { $0.name == "n1" }
        let ratios = try Self.outcome(Self.rules(["m1": AntennaRules(plain: [.area: 0])]), state).violations.map(\.measured)
        #expect(ratios == [6750, 6750])
    }

    @Test(arguments: [(0.0, 10.0), (0.5, 15), (1, 20), (2, 20)])
    func limitFollowsTheDiffusionArea(_ area: Double, _ limit: Double) {
        let points: [AntennaRules.Point] = [.init(diffusionArea: 0, ratio: 10), .init(diffusionArea: 1, ratio: 20)]
        let rules = AntennaRules(plain: [.area: 3], diffusion: [.area: points])
        #expect(rules.limit(.area, diffusionArea: area) == limit)
        #expect(rules.limit(.area, diffusionArea: nil) == 3)
        #expect(AntennaRules(diffusion: [.area: points]).limit(.area, diffusionArea: nil) == 10)
        #expect(rules.limit(.sideArea, diffusionArea: area) == nil)
        #expect(AntennaRules(plain: [.area: 3]).limit(.area, diffusionArea: area) == nil)
    }

    /// The output of `u1` protects the gate on `n1`, which has 700 by 100 of metal. Nothing protects `in`.
    @Test func diffusionOfADriverRaisesTheLimit() throws {
        let limits = AntennaRules(plain: [.area: 6], diffusion: [.area: [.init(diffusionArea: 0, ratio: 6.5), .init(diffusionArea: 0.1, ratio: 7.5)]])
        #expect(try Self.outcome(Self.rules(["m1": limits], output: PinAntenna(diffusionArea: .init(common: 0.1)))).outcome == .satisfied)
        let weak = try Self.outcome(Self.rules(["m1": limits], output: PinAntenna(diffusionArea: .init(common: 0.01))))
        #expect(weak.violations.map(\.objects) == [["n1", "u2/A"]])
        #expect(weak.violations.map(\.measured) == [7000] && weak.violations.map(\.required) == [6600])
        // A driver without a declared area has a diffusion of zero area.
        #expect(try Self.outcome(Self.rules(["m1": limits])).violations.map(\.required) == [6500])
    }

    @Test func unknownPinsAreNotAccepted() throws {
        let generous = AntennaRules(plain: [.area: 100])
        let unknown = try Self.outcome(Self.rules(["m1": generous], input: nil))
        #expect(unknown.outcome == .notEvaluated && unknown.reason?.contains("2 nets") == true)
        // A pin that states diffusion alone has no gate.
        let diode = try Self.outcome(Self.rules(["m1": generous], input: PinAntenna(diffusionArea: .init(common: 1))))
        #expect(diode.outcome == .notApplicable)
    }

    @Test func statesWithoutAClaimAreNamed() throws {
        #expect(try Self.outcome(ReferenceDesign.rules).reason == "The process states no antenna ratio.")
        var state = ReferenceDesign.state
        for index in state.nets.indices { (state.nets[index].wires, state.nets[index].vias, state.nets[index].state) = ([], [], .unrouted) }
        #expect(try Self.outcome(Self.rules(["m1": Self.zero]), state).outcome == .notApplicable)
    }
}
