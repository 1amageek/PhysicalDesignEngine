import PhysicalDesignChecks
@testable import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct RoutingTests {
    private static func rules(antenna limit: Double? = nil) -> ProcessRules { GeneratedRouting.rules(antenna: limit) }

    private func parameters(nets: [String]? = nil, layers: [String] = ["m1", "m2", "m3"], capacity: Int64 = 1_000_000, detour: Int64 = 1_000_000,
                            vias: [String] = ["V", "W"], protection: String? = nil) -> RoutingParameters {
        RoutingParameters(nets: nets, layers: layers.map { .init(layer: $0, capacityPPM: capacity) }, tile: 2000, maximumDetour: detour, vias: vias, protection: protection)
    }

    private func route(_ base: PhysicalState, _ parameters: RoutingParameters, _ rules: ProcessRules = rules(), budget: ExecutionBudget = .ample) async throws -> Candidate {
        try await Router(rules: rules, budget: budget).route(parameters, on: base)
    }

    /// Returns the checks that a routed state violates. The reference design owns the netlist, so its correspondence does not count here.
    private func violations(_ state: PhysicalState, base: PhysicalState, _ parameters: RoutingParameters, _ rules: ProcessRules = rules()) throws -> [String] {
        let ignored: Set<CheckName> = [.designCorrespondence, .placementDensity, .tapDistance, .supplyConnection, .wellSupply]
        return try RevisionChecker(rules: rules, design: ReferenceDesign.design, reportLimit: 5, budget: .ample)
            .check(state, base: base, changed: [], scope: .routing(RoutingScope(nets: parameters.nets.map(Set.init))))
            .filter { !ignored.contains($0.name) && $0.outcome == .violated }.map { "\($0.name.rawValue) \($0.violations.prefix(2))" }
    }

    private func design(rows: Int, sites: Int64, _ instances: [PhysicalState.Instance], _ nets: [PhysicalState.Net]) -> PhysicalState {
        GeneratedRouting.state(rows: rows, sites: sites, instances, nets)
    }

    private func random(cells: Int, seed: UInt64) -> PhysicalState { GeneratedRouting.random(cells: cells, seed: seed) }

    private func cell(_ name: String, _ x: Int64) -> PhysicalState.Instance { GeneratedRouting.cell(name, x) }

    private func net(_ name: String, from driver: String, to load: String) -> PhysicalState.Net {
        .init(name: name, terminals: [.pin(instance: driver, pin: "Y"), .pin(instance: load, pin: "A")], state: .unrouted)
    }

    private func length(_ candidate: Candidate) -> Int64 { candidate.measurements.filter { $0.name == "wireLength" }.reduce(0) { $0 + $1.value } }

    private func refusal(_ body: () async throws -> Void) async throws -> Refusal? {
        do { try await body(); return nil } catch let refusal as Refusal { return refusal }
    }

    @Test(arguments: [40, 150], [UInt64(1), 2, 3]) func randomDesignsAreConnectedWithoutViolation(_ cells: Int, _ seed: UInt64) async throws {
        let base = random(cells: cells, seed: seed), parameters = parameters(), candidate = try await route(base, parameters)
        #expect(candidate.state.nets.allSatisfy { $0.state == .connected })
        let found = try violations(candidate.state, base: base, parameters)
        #expect(found == [], "\(found)")
        #expect(try await route(base, parameters).state == candidate.state)
    }

    /// Nets with many pins across the design keep their connections that are in no conflict.
    @Test(arguments: [UInt64(1), 2, 3]) func longNetsAreConnectedWithoutViolation(_ seed: UInt64) async throws {
        let base = GeneratedRouting.random(cells: 600, seed: seed, longNets: 40), parameters = parameters()
        let candidate = try await route(base, parameters)
        #expect(candidate.state.nets.allSatisfy { $0.state == .connected })
        let found = try violations(candidate.state, base: base, parameters)
        #expect(found == [], "\(found)")
    }

    /// Nets without a common tile are routed at the same time.
    @Test(arguments: [1, 8]) func theNumberOfSearchesChangesNothing(_ count: Int) async throws {
        let base = GeneratedRouting.random(cells: 600, seed: 5, longNets: 40), used = ExecutionBudget.ample
        let expected = try await Router(rules: Self.rules(), budget: used, searchCount: 3).route(parameters(), on: base)
        let found = ExecutionBudget.ample
        let candidate = try await Router(rules: Self.rules(), budget: found, searchCount: count).route(parameters(), on: base)
        #expect(candidate.state == expected.state)
        #expect(candidate.measurements == expected.measurements)
        #expect(found.usedWork == used.usedWork)
        // A limit of the counted work ends every run at the same net.
        func refusal(_ count: Int) async throws -> Refusal? {
            let small = ExecutionBudget(.init(seconds: 300, work: used.usedWork / 2, memoryBytes: 8_000_000_000))
            return try await self.refusal { _ = try await Router(rules: Self.rules(), budget: small, searchCount: count).route(parameters(), on: base) }
        }
        let first = try #require(try await refusal(3))
        #expect(first.nets?.isEmpty == false)
        #expect(try await refusal(count) == first)
    }

    /// Pins on one track with nothing between them need a straight wire.
    @Test(arguments: [Int64(800), 4000, 30_000]) func aFreeConnectionHasTheLeastLength(_ distance: Int64) async throws {
        let base = design(rows: 2, sites: 400, [cell("a", 0), cell("b", distance)], [net("n", from: "a", to: "b")])
        let candidate = try await route(base, parameters())
        // From the right pin of one cell to the left pin of the other. The search accepts one part in twenty more.
        #expect(length(candidate) <= (distance - 200) * 105 / 100, "\(candidate.state.nets[0].wires)")
        #expect(try violations(candidate.state, base: base, parameters()) == [])
    }

    /// Both nets are shortest on the track of the pins, which only one of them can use between the cells.
    @Test func netsThatCompeteForATrackAreBothConnected() async throws {
        let base = design(rows: 2, sites: 60, [cell("a", 0), cell("b", 1000), cell("c", 3000), cell("d", 4000)],
                          [net("n0", from: "a", to: "c"), net("n1", from: "b", to: "d")])
        let candidate = try await route(base, parameters())
        #expect(try violations(candidate.state, base: base, parameters()) == [])
        // The optimum is two straight wires, one of which leaves its track and returns.
        #expect(length(candidate) <= 2 * 2800 + 4 * 400)
    }

    @Test func onlyNamedNetsChange() async throws {
        let base = try await route(random(cells: 60, seed: 4), parameters()).state
        let named = parameters(nets: ["n3", "n7"]), candidate = try await route(base, named)
        for (before, after) in zip(base.nets, candidate.state.nets) where !["n3", "n7"].contains(before.name) { #expect(before == after) }
        #expect(candidate.state.nets.allSatisfy { $0.state == .connected })
        #expect(try violations(candidate.state, base: base, named) == [])
        #expect(try await refusal { _ = try await route(base, parameters(nets: ["absent"])) }?.code == "unknown_net")
    }

    /// Everything else in the state belongs to other operations.
    @Test func aRoutingThatMovesACellIsRefusedByTheCheck() async throws {
        let base = random(cells: 40, seed: 1)
        var state = try await route(base, parameters()).state
        state.instances[3].isFixed.toggle()
        #expect(try violations(state, base: base, parameters()).contains { $0.hasPrefix("preservation") })
    }

    // MARK: Refusals

    @Test func aPinWithoutAWayIsNamed() async throws {
        var base = design(rows: 2, sites: 60, [cell("a", 0), cell("b", 3000)], [net("n", from: "a", to: "b")])
        base.blockages = ["m1", "m2", "m3"].map { .init(layer: $0, rect: Rect(1500, -1000, 1900, 3000)) }
        let found = try #require(try await refusal { _ = try await route(base, parameters()) })
        #expect(found.nets == ["n"])
        #expect(found.reason == .infeasible)
    }

    @Test func aLimitNamesTheNetsThatAreNotConnected() async throws {
        let base = random(cells: 150, seed: 1), used = ExecutionBudget.ample
        _ = try await route(base, parameters(), budget: used)
        let small = ExecutionBudget(.init(seconds: 300, work: used.usedWork * 9 / 10, memoryBytes: 8_000_000_000))
        let found = try #require(try await refusal { _ = try await route(base, parameters(), budget: small) })
        #expect(found.reason == .exhaustedLimit)
        #expect(found.nets?.isEmpty == false)
    }

    @Test func invalidParametersAreNamed() async throws {
        let base = design(rows: 2, sites: 60, [cell("a", 0), cell("b", 1000)], [net("n", from: "a", to: "b")])
        var tile = parameters(), detour = parameters()
        tile.tile = 0
        detour.maximumDetour = -1
        let cases: [(RoutingParameters, String, String)] = [
            (tile, "value_range", "parameters.tile"), (detour, "value_range", "parameters.maximumDetour"),
            (parameters(capacity: 1_000_001), "value_range", "parameters.layers[0].capacityPPM"),
            (parameters(layers: []), "no_layer", "parameters.layers"), (parameters(layers: ["m9"]), "unknown_layer", "parameters.layers"),
            (parameters(layers: ["m2", "m1"]), "layer_order", "parameters.layers[1]"), (parameters(layers: ["m1", "m1"]), "layer_order", "parameters.layers[1]"),
            (parameters(vias: []), "missing_via", "parameters.vias"), (parameters(vias: ["V", "V"]), "repeated_via", "parameters.vias"),
            (parameters(vias: ["X"]), "unknown_via", "parameters.vias[0]"), (parameters(nets: ["n", "n"]), "repeated_net", "parameters.nets"),
            (parameters(protection: "none"), "unknown_master", "parameters.protection"), (parameters(protection: "INV"), "protection_master", "parameters.protection"),
        ]
        for (parameters, code, field) in cases {
            let found = try await refusal { _ = try await route(base, parameters) }
            #expect(found?.code == code && found?.subject == field, "\(String(describing: found)) instead of \(code) \(field)")
        }
    }

    // MARK: Protection

    /// A wire of 12 microns has 120 times the area of the gate on every layer.
    @Test func aProtectionCellRemovesARatioThatLayersCannot() async throws {
        let rules = Self.rules(antenna: 20)
        let base = design(rows: 2, sites: 200, [cell("a", 0), cell("b", 12_000)], [net("n", from: "a", to: "b")])
        let plain = try await route(base, parameters(), rules)
        #expect(try violations(plain.state, base: base, parameters(), rules).contains { $0.hasPrefix("antennaRatio") })
        let guarded = parameters(protection: "DIODE"), candidate = try await route(base, guarded, rules)
        #expect(candidate.state.instances.count == base.instances.count + 1)
        #expect(candidate.state.instances.contains { $0.master == "DIODE" && $0.origin == .physicalOnly && $0.reason == "antenna n" })
        #expect(try violations(candidate.state, base: base, guarded, rules) == [])
        // A later routing of the net removes the cell with its wires and finds the same result.
        #expect(try await route(candidate.state, guarded, rules).state == candidate.state)
        #expect(try await route(candidate.state, parameters(), rules).state.instances == base.instances)
    }

    @Test func withoutFreeSitesTheRatioRemains() async throws {
        let rules = Self.rules(antenna: 20)
        var base = design(rows: 2, sites: 200, [cell("a", 0), cell("b", 12_000)], [net("n", from: "a", to: "b")])
        base.blockages = [.init(layer: nil, rect: Rect(0, 0, 20_000, 2000))]
        let guarded = parameters(protection: "DIODE"), candidate = try await route(base, guarded, rules)
        #expect(candidate.state.instances == base.instances)
        #expect(candidate.state.nets[0].state == .connected)
        #expect(try violations(candidate.state, base: base, guarded, rules).filter { $0.hasPrefix("antennaRatio") }.count == 1)
    }
}
