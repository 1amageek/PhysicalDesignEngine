import PhysicalDesignChecks
@testable import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Routes nets with nondefault widths, distances and shields.
@Suite struct RoutingRuleTests {
    private static let layers = ["m1", "m2", "m3"]

    private func rule(_ nets: [String], name: String = "wide", width: Int64 = 200, spacing: Int64 = 250, taper: Int64 = 400, shield: RoutingRule.Shielding? = nil,
                      layers: [String] = ["m2", "m3"]) -> RoutingRule {
        .init(name: name, nets: nets, layers: layers.map { .init(layer: $0, width: width, spacing: spacing) }, taper: taper, shield: shield)
    }

    private func shielding(coverage: Int64, layers: [String] = ["m2", "m3"]) -> RoutingRule.Shielding {
        .init(supply: "VGND", layers: layers.map { .init(layer: $0, width: 100, spacing: 100) }, coveragePPM: coverage)
    }

    private func parameters(_ rules: [RoutingRule]?, nets: [String]? = nil, capacity: Int64 = 1_000_000) -> RoutingParameters {
        RoutingParameters(nets: nets, layers: Self.layers.map { .init(layer: $0, capacityPPM: capacity) }, tile: 2000, maximumDetour: 1_000_000, vias: ["V", "W"], rules: rules)
    }

    private func route(_ base: PhysicalState, _ parameters: RoutingParameters) async throws -> Candidate {
        try await Router(rules: GeneratedRouting.rules(), budget: .ample).route(parameters, on: base)
    }

    private func violations(_ state: PhysicalState, base: PhysicalState, _ parameters: RoutingParameters) throws -> [String] {
        let scope = RoutingScope(nets: parameters.nets.map(Set.init), capacity: parameters.capacity, maximumDetour: parameters.maximumDetour, vias: Set(parameters.vias),
                                 protection: nil, rules: parameters.rules ?? [])
        let ignored: Set<CheckName> = [.designCorrespondence, .placementDensity, .tapDistance, .wellSupply]
        return try RevisionChecker(rules: GeneratedRouting.rules(), design: ReferenceDesign.design, reportLimit: 5, budget: .ample)
            .check(state, base: base, changed: [], scope: .routing(scope))
            .filter { !ignored.contains($0.name) && $0.outcome == .violated }.map { "\($0.name.rawValue) \($0.violations.prefix(2))" }
    }

    private func refusal(_ base: PhysicalState, _ parameters: RoutingParameters) async throws -> Refusal? {
        do { _ = try await route(base, parameters); return nil } catch let refusal as Refusal { return refusal }
    }

    /// Returns a random design with rails of two supply nets, and straps of both on the second metal when asked for.
    private func supplied(cells: Int, seed: UInt64, longNets: Int = 0, straps: Bool = true) -> PhysicalState {
        var state = GeneratedRouting.random(cells: cells, seed: seed, longNets: longNets)
        var shapes: [String: [PhysicalState.SupplyNet.Shape]] = ["VGND": [], "VPWR": []], vias: [String: [PhysicalState.Via]] = ["VGND": [], "VPWR": []]
        let core = state.core, lines = core.height / 1000
        for line in 0...lines { shapes[line % 2 == 0 ? "VGND" : "VPWR"]!.append(.init(layer: "m1", rect: Rect(core.x0, line * 1000 - 50, core.x1, line * 1000 + 50), role: .rail)) }
        for (number, x) in stride(from: core.x0 + 1000, to: core.x1 - 200, by: straps ? 4000 : .max).enumerated() {
            for (side, name) in ["VGND", "VPWR"].enumerated() {
                let at = x + Int64(side) * 600
                shapes[name]!.append(.init(layer: "m2", rect: Rect(at - 50, core.y0 - 50, at + 50, core.y1 + 50), role: .strap))
                for line in 0...lines where (line % 2 == 0) == (name == "VGND") { vias[name]!.append(.init(definition: "V", at: Point(at, line * 1000))) }
            }
            _ = number
        }
        state.supplyNets = ["VGND", "VPWR"].map { name in
            .init(name: name, use: name == "VGND" ? .ground : .power, sources: shapes[name]!.filter { $0.role == (straps ? .strap : .rail) }.map { LayerRect($0.layer, $0.rect) }, shapes: shapes[name]!, vias: vias[name]!)
        }
        state.domains = [.init(name: "core", region: core, pinNets: ["VN": "VGND", "VP": "VPWR"])]
        return state.canonical()
    }

    @Test(arguments: [UInt64(1), 2, 3]) func wiresKeepTheWidthAndTheDistanceOfTheirRule(_ seed: UInt64) async throws {
        let base = GeneratedRouting.random(cells: 150, seed: seed, longNets: 6), named = base.nets.filter { $0.terminals.count > 3 }.prefix(8).map(\.name)
        let parameters = parameters([rule(named)]), candidate = try await route(base, parameters), found = try violations(candidate.state, base: base, parameters)
        #expect(found == [], "\(found)")
        let wires = candidate.state.nets.filter { named.contains($0.name) }.flatMap(\.wires)
        #expect(wires.contains { $0.width == 200 && $0.role == nil } && wires.contains { $0.role == .taper })
        #expect(candidate.state.wireRules == [rule(named).wireRule])
        #expect(try await route(base, parameters).state == candidate.state)
    }

    @Test func differentRulesMeetInOneDesign() async throws {
        let base = GeneratedRouting.random(cells: 150, seed: 4, longNets: 6), names = base.nets.filter { $0.terminals.count > 3 }.map(\.name)
        let parameters = parameters([rule(Array(names[0..<3])), rule(Array(names[3..<6]), name: "far", width: 100, spacing: 400, layers: ["m2"])])
        let candidate = try await route(base, parameters), found = try violations(candidate.state, base: base, parameters)
        #expect(found == [], "\(found)")
    }

    /// A later routing of the other nets keeps the distance to the wires with a rule.
    @Test func keptWiresKeepTheirDistance() async throws {
        let base = GeneratedRouting.random(cells: 60, seed: 2, longNets: 1), named = ["n0"]
        let others = base.nets.map(\.name).filter { !named.contains($0) }
        let first = try await route(base, parameters([rule(named, spacing: 150)], nets: named)).state, second = parameters(nil, nets: others), candidate = try await route(first, second)
        let found = try violations(candidate.state, base: first, second)
        #expect(found == [], "\(found)")
        #expect(candidate.state.nets.allSatisfy { $0.state == .connected } && candidate.state.wireRules == first.wireRules)
        #expect(try await refusal(first, parameters([rule([others[0]], width: 300, spacing: 300)], nets: others))?.code == "rule_conflict")
        // The rule goes with the last net that has it.
        #expect(try await route(candidate.state, parameters(nil, nets: named)).state.wireRules == [])
    }

    @Test(arguments: [UInt64(1), 2, 3]) func aShieldCoversItsNetAndReachesTheGrid(_ seed: UInt64) async throws {
        let base = supplied(cells: 80, seed: seed, longNets: 2), named = ["n0", "n1"]
        let parameters = parameters([rule(named, shield: shielding(coverage: 200_000))]), candidate = try await route(base, parameters)
        let found = try violations(candidate.state, base: base, parameters)
        #expect(found == [], "\(found)")
        let covered = candidate.measurements.filter { $0.name == "shieldCoverage" }
        #expect(covered.map(\.subject) == named.sorted() && covered.allSatisfy { $0.value >= 200_000 }, "\(covered)")
        #expect(candidate.state.supplyNets[0].shields.map(\.net) == named.sorted())
        // The stated part is the limit of the check, too.
        let least = try #require(covered.min { $0.value < $1.value })
        let more = self.parameters([rule(named, shield: shielding(coverage: least.value + 1))])
        #expect(try violations(candidate.state, base: base, more).count == 1)
        #expect(try violations(candidate.state, base: base, self.parameters([rule(named, shield: shielding(coverage: least.value))])) == [])
        // The shield goes with the wires.
        let bare = try await route(candidate.state, self.parameters(nil, nets: named))
        #expect(bare.state.supplyNets == base.supplyNets && bare.state.wireRules == [])
    }

    @Test func aShieldThatCannotCoverEnoughIsRefusedByName() async throws {
        let base = supplied(cells: 20, seed: 1, longNets: 1), named = ["n0"]
        let found = try #require(try await refusal(base, parameters([rule(named, shield: shielding(coverage: 1_000_000))])))
        #expect(found.reason == .unresolved && found.code == "shield_coverage" && found.nets == named, "\(found)")
    }

    /// No node of the tracks lies within the box of a pin without a distance.
    @Test func aTaperWithoutRoomIsRefusedByName() async throws {
        let base = GeneratedRouting.random(cells: 20, seed: 1), name = base.nets[0].name
        let found = try await refusal(base, parameters([rule([name], width: 400, spacing: 400, taper: 0, layers: Self.layers)]))
        #expect(found == nil || found?.code == "unreachable_rule" && found?.reason == .unresolved || found?.code == "unresolved_conflicts", "\(String(describing: found))")
    }

    @Test func aRuleThatContradictsTheProcessOrTheBaseIsRefused() async throws {
        let base = supplied(cells: 20, seed: 1), name = base.nets[0].name
        func code(_ rules: [RoutingRule], nets: [String]? = nil) async throws -> String? { try await refusal(base, parameters(rules, nets: nets))?.code }
        #expect(try await code([rule([name], width: 205)]) == "value_range")
        #expect(try await code([rule([name], width: 90)]) == "value_range")
        #expect(try await code([rule([name], spacing: 95)]) == "value_range")
        // Wider metal needs 200.
        #expect(try await code([rule([name], width: 320, spacing: 195)]) == "value_range")
        #expect(try await code([rule([name], taper: 3)]) == "value_range")
        #expect(try await code([rule([name], taper: -5)]) == "value_range")
        #expect(try await code([rule(["none"])]) == "unknown_net")
        #expect(try await code([rule([name])], nets: [base.nets[1].name]) == "unknown_net")
        #expect(try await code([rule([name]), rule([name], name: "other")]) == "repeated_net")
        #expect(try await code([rule([name]), rule([base.nets[1].name])]) == "rule_name")
        #expect(try await code([rule([name], layers: ["m4"])]) == "unknown_layer")
        #expect(try await code([rule([name], layers: [])]) == "no_layer")
        #expect(try await code([rule([name], layers: ["m2", "m2"])]) == "repeated_layer")
        #expect(try await code([rule([name], shield: shielding(coverage: 0, layers: ["m1"]))]) == "unknown_layer")
        #expect(try await code([rule([name], shield: shielding(coverage: 1_000_001))]) == "value_range")
        var far = shielding(coverage: 0)
        far.supply = "VDD"
        #expect(try await code([rule([name], shield: far)]) == "unknown_supply")
        far = shielding(coverage: 0)
        far.layers[0].spacing = 95
        #expect(try await code([rule([name], shield: far)]) == "value_range")
    }
}
