import PhysicalDesignChecks
import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct ConstructionTests {
    private let rules = ReferenceDesign.rules
    private let design = ReferenceDesign.design
    private let budget = ExecutionBudget(.init(seconds: 30, work: 50_000_000, memoryBytes: 4_000_000_000))

    private static let plan = FloorplanParameters(
        outline: .explicit(die: Rect(0, 0, 6000, 5000), core: Rect(500, 500, 5530, 4700)), site: "unit", firstRowOrientation: .n,
        portEdges: [.init(edge: .west, layer: "m1", from: 1000, to: 4000, width: 100, depth: 200, ports: ["in"]),
                    .init(edge: .north, layer: "m2", from: 1000, to: 4000, width: 100, depth: 200, ports: ["out"])],
        taps: .init(master: "TAP", distance: 1200), endCaps: .init(left: "GAP", right: "GAP"))

    private static let grid = PowerGridParameters(
        supplies: [.init(name: "VPWR", use: .power), .init(name: "VGND", use: .ground)],
        domains: [.init(name: "core", pinNets: ["VP": "VPWR", "VN": "VGND"], rails: .init(layer: "m1", width: 200),
                        straps: [.init(layer: "m2", nets: ["VPWR", "VGND"], width: 200, spacing: 200, pitch: 2000, offset: 300)],
                        connections: [.init(from: "m1", to: "m2", rules: ["VR"])],
                        sources: [.init(net: "VPWR", layer: "m2"), .init(net: "VGND", layer: "m2")])])

    private func floorplan(_ change: (inout FloorplanParameters) -> Void = { _ in }) throws -> PhysicalState {
        var parameters = Self.plan
        change(&parameters)
        return try Floorplanner(rules: rules, design: design, budget: budget).floorplan(parameters).state.canonical()
    }

    private func build(_ change: (inout PowerGridParameters) -> Void = { _ in }, on base: PhysicalState) throws -> PhysicalState {
        var parameters = Self.grid
        change(&parameters)
        return try PowerGridBuilder(rules: rules, budget: budget).build(parameters, on: base).state.canonical()
    }

    private func violations(_ state: PhysicalState, base: PhysicalState? = nil, changed: Set<StatePart> = []) throws -> [String] {
        try RevisionChecker(rules: rules, design: design, reportLimit: 5, budget: budget)
            .check(state, base: base, changed: changed).filter { $0.outcome == .violated }
            .flatMap { outcome in outcome.violations.map { "\(outcome.name.rawValue) \($0)" } }
    }

    @Test func floorplanPassesTheIndependentChecks() throws {
        let state = try floorplan()
        #expect(try violations(state) == [])
        #expect(state.rows.map(\.orientation) == [.n, .fs, .n, .fs])
        #expect(state.rows.allSatisfy { $0.count == 50 })
        #expect(state.instances.filter { $0.origin == .mapped && $0.pose == nil }.count == 2)
    }

    @Test(arguments: [Int64(100), 150, 700, 1199, 1200, 2400, 9000]) func tapsCoverEveryRow(_ distance: Int64) throws {
        let state = try floorplan { $0.taps?.distance = distance }
        #expect(try violations(state) == [])
    }

    /// Half a site on both sides lets every second site hold a tap.
    @Test func tapDistanceBelowOneSiteIsNotRoundedDown() throws {
        let state = try floorplan { parameters in
            parameters.endCaps = nil
            parameters.taps?.distance = 50
        }
        #expect(try violations(state) == [])
        #expect(state.instances.filter { $0.master == "TAP" }.count == 4 * 26)
    }

    @Test func macroCutsTheRows() throws {
        var rules = rules
        var macro = try #require(rules.masters["TAP"])
        macro.name = "RAM"
        macro.kind = .block
        macro.width = 1010
        macro.height = 1500
        rules.masters["RAM"] = macro
        let design = MappedDesign(name: "pair", ports: design.ports,
                                  instances: design.instances + [.init(name: "ram", master: "RAM", connections: [:])])
        var parameters = Self.plan
        parameters.macros = [.init(instance: "ram", at: Point(2000, 600), orientation: .n)]
        let state = try Floorplanner(rules: rules, design: design, budget: budget).floorplan(parameters).state.canonical()
        #expect(state.rows.count == 6)
        let found = try RevisionChecker(rules: rules, design: design, reportLimit: 5, budget: budget).check(state)
        #expect(found.allSatisfy { $0.outcome != .violated })
    }

    @Test func powerGridPassesTheIndependentChecks() throws {
        let base = try floorplan()
        let state = try build(on: base)
        #expect(try violations(state, base: base, changed: [.supply, .viaDefinitions]) == [])
        let outcome = try RevisionChecker(rules: rules, design: design, reportLimit: 5, budget: budget).check(state)
            .first { $0.name == .supplyConnection }
        #expect(outcome?.outcome == .satisfied)
        #expect(state.supplyNets.allSatisfy { !$0.vias.isEmpty })
    }

    @Test func repeatedConstructionGivesTheSameState() throws {
        let first = try build(on: floorplan()), second = try build(on: floorplan())
        #expect(first == second)
    }

    private func expectRefusal(_ code: String, _ body: () throws -> PhysicalState) {
        #expect { _ = try body() } throws: { ($0 as? Refusal)?.code == code }
    }

    @Test func impossibleFloorplansAreRefused() {
        expectRefusal("unknown_site") { try floorplan { $0.site = "other" } }
        expectRefusal("no_row") { try floorplan { $0.outline = .explicit(die: Rect(0, 0, 6000, 5000), core: Rect(0, 0, 5000, 999)) } }
        expectRefusal("tap_distance") { try floorplan { $0.taps?.distance = 40 } }
        expectRefusal("port_tracks") { try floorplan { $0.portEdges[0].to = 1050 } }
        expectRefusal("port_without_position") { try floorplan { $0.portEdges.removeLast() } }
        expectRefusal("unknown_port") { try floorplan { $0.portEdges[0].ports.append("other") } }
        expectRefusal("unknown_macro") { try floorplan { $0.macros = [.init(instance: "x", at: Point(0, 0), orientation: .n)] } }
    }

    @Test func impossiblePowerGridsAreRefused() throws {
        let base = try floorplan()
        expectRefusal("supply_name") { try build({ $0.supplies[0].name = "in" }, on: base) }
        expectRefusal("unknown_supply") { try build({ $0.supplies.removeLast() }, on: base) }
        expectRefusal("via_does_not_fit") { try build({ $0.domains[0].rails.width = 60 }, on: base) }
        expectRefusal("connection_rules") { try build({ $0.domains[0].connections[0].rules = [] }, on: base) }
        expectRefusal("strap_outside_domain") { try build({ $0.domains[0].straps[0].offset = 5000 }, on: base) }
        expectRefusal("source_without_strap") { try build({ $0.domains[0].sources[0].layer = "m1" }, on: base) }
        expectRefusal("domain_cuts_row") { try build({ $0.domains[0].region = Rect(500, 500, 3000, 4700) }, on: base) }
    }
}
