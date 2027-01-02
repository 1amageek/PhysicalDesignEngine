import PhysicalDesignChecks
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Compares states with a nondefault rule and a shield with the request that demands them.
@Suite struct RoutingRuleTests {
    /// `n1` leaves its first pin in the default width. The rest has the rule, and a shield lies below and above it.
    private static let state: PhysicalState = {
        var state = ReferenceDesign.state
        let index = state.nets.firstIndex { $0.name == "n1" }!
        func wire(_ from: Int64, _ to: Int64, _ width: Int64, _ role: PhysicalState.Wire.Role?) -> PhysicalState.Wire {
            .init(layer: "m1", from: Point(from, 450), to: Point(to, 450), width: width, fromExtension: 0, toExtension: 0, role: role)
        }
        state.wireRules = [.init(name: "wide", layers: [.init(layer: "m1", width: 140, spacing: 150)])]
        state.nets[index].rule = "wide"
        state.nets[index].wires = [wire(500, 600, 100, .taper), wire(600, 1100, 140, nil)]
        state.supplyNets[0].shields = [.init(net: "n1", shapes: [LayerRect("m1", Rect(700, 160, 900, 260)), LayerRect("m1", Rect(750, 640, 950, 740))], vias: [])]
        return state
    }()

    private static func rule(width: Int64 = 140, taper: Int64 = 50, supply: String = "VGND", distance: Int64 = 120, coverage: Int64 = 300_000) -> RoutingRule {
        .init(name: "wide", nets: ["n1"], layers: [.init(layer: "m1", width: width, spacing: 150)], taper: taper,
              shield: .init(supply: supply, layers: [.init(layer: "m1", width: 100, spacing: distance)], coveragePPM: coverage))
    }

    private func violations(_ rules: [RoutingRule], nets: Set<String>? = ["n1"], _ change: (inout PhysicalState) -> Void = { _ in }) throws -> [String] {
        var state = Self.state
        change(&state)
        let scope = RoutingScope(nets: nets, capacity: .init(tile: 2000, layers: [.init(layer: "m1", capacityPPM: 1_000_000)]), maximumDetour: 1_000_000,
                                 vias: ["V"], protection: nil, rules: rules)
        return try RevisionChecker(rules: ReferenceDesign.rules, design: ReferenceDesign.design, reportLimit: 10, budget: .ample)
            .check(state, base: state, scope: .routing(scope)).first { $0.name == .routingLimits }!.violations.map(\.rule)
    }

    @Test func aStateWithTheRequestedRuleIsAccepted() throws {
        #expect(try violations([Self.rule()]) == [])
    }

    /// Both sides of the wire of 500 have metal from 750 to 900.
    @Test func theCoveredPartIsExact() throws {
        #expect(try violations([Self.rule(coverage: 300_001)]) == ["shieldCoverage"])
        #expect(try violations([Self.rule()]) { $0.supplyNets[0].shields[0].shapes.removeLast() } == ["shieldCoverage"])
        #expect(try violations([Self.rule()]) { $0.supplyNets[0].shields = [] } == ["shieldCoverage"])
    }

    /// The box around the pin ends at 550, and the tapered wire at 600.
    @Test func theTaperEndsAtItsDistance() throws {
        #expect(try violations([Self.rule(taper: 49)]) == ["taperDistance"])
    }

    @Test func theRuleHasToBeTheRequestedOne() throws {
        #expect(try violations([Self.rule(width: 150)]) == ["requestedRule"])
        #expect(try violations([Self.rule()]) { $0.wireRules[0].name = "other"; $0.nets[1].rule = "other" } == ["requestedRule"])
        #expect(try violations([]) == ["requestedRule", "requestedShield"])
        #expect(try violations([], nets: ["in"]) == [])
    }

    @Test func aShieldHasToLieBesideItsWire() throws {
        #expect(try violations([Self.rule(distance: 125)]) == ["shieldPlace", "shieldPlace", "shieldCoverage"])
        #expect(try violations([Self.rule(supply: "VPWR")]) == ["requestedShield", "shieldCoverage"])
        #expect(try violations([Self.rule()]) { $0.supplyNets[0].shields[0].vias = [.init(definition: "X", at: Point(800, 200))] } == ["routingVia"])
    }
}
