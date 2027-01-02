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
        parameters.macros = [.init(instance: "ram", at: Point(2000, 600), orientation: .n, halo: 0)]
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

    /// A macro with supply pins and signal metal on the strap layer, at one of the straps of each net.
    private func memory(halo: Int64?, pin: Rect = Rect(100, 100, 300, 1400), at position: Point = Point(2300, 1500)) throws -> (PhysicalState, [CheckOutcome]) {
        var rules = rules
        rules.layers += [.init(name: "v2", kind: .cut, width: 50, spacingRows: [.init(width: 0, spacings: [60])]),
                         .init(name: "m3", kind: .routing, direction: .horizontal, pitch: Point(200, 200), offset: Point(100, 100),
                               width: 100, spacingRows: [.init(width: 0, spacings: [100])])]
        rules.viaRules["VS"] = .init(name: "VS", lower: "m2", cut: "v2", upper: "m3", lowerEnclosure: Point(20, 20), upperEnclosure: Point(20, 20),
                                     cutRect: Rect(-25, -25, 25, 25), cutPitch: Point(110, 110))
        rules.masters["RAM"] = .init(
            name: "RAM", kind: .block, width: 1000, height: 1500, site: nil, isSymmetricAboutX: true, isSymmetricAboutY: true,
            isSymmetricUnderRotation: true,
            pins: [.init(name: "VP", direction: .bidirectional, use: .power, shapes: [LayerRect("m2", pin)]),
                   .init(name: "VN", direction: .bidirectional, use: .ground, shapes: [LayerRect("m2", Rect(700, 100, 900, 1400))])],
            obstructions: [.init(LayerRect("m2", Rect(450, 100, 550, 1400)))], layoutCell: "RAM", layoutOrigin: Point(0, 0))
        let design = MappedDesign(name: "pair", ports: design.ports,
                                  instances: design.instances + [.init(name: "ram", master: "RAM", connections: [:])])
        var plan = Self.plan, grid = Self.grid
        plan.macros = [.init(instance: "ram", at: position, orientation: .n, halo: 300)]
        grid.domains[0].straps.append(.init(layer: "m3", nets: ["VPWR", "VGND"], width: 200, spacing: 200, pitch: 1000, offset: 300))
        grid.domains[0].connections.append(.init(from: "m2", to: "m3", rules: ["VS"]))
        grid.domains[0].macroHalo = halo
        let base = try Floorplanner(rules: rules, design: design, budget: budget).floorplan(plan).state.canonical()
        let state = try PowerGridBuilder(rules: rules, budget: budget).build(grid, on: base).state.canonical()
        return (state, try RevisionChecker(rules: rules, design: design, reportLimit: 5, budget: budget).check(state)
            .filter { $0.outcome == .violated })
    }

    /// The center of the second pin lies between two points of the manufacturing grid.
    @Test(arguments: [Rect(100, 100, 300, 1400), Rect(100, 100, 305, 1400)])
    func macroIsSuppliedAndCutsOnlyTheStrapsOfItsLayers(_ pin: Rect) throws {
        let (state, violated) = try memory(halo: 100, pin: pin)
        #expect(violated.flatMap(\.violations) == [])
        let hole = Rect(2200, 1400, 3400, 3100)
        let straps = state.supplyNets.flatMap(\.shapes).filter { $0.role == .strap }
        #expect(!straps.contains { $0.layer == "m2" && $0.rect.overlaps(hole) })
        #expect(straps.contains { $0.layer == "m2" && $0.rect.y1 == 1400 } && straps.contains { $0.layer == "m2" && $0.rect.y0 == 3100 })
        #expect(straps.contains { $0.layer == "m3" && $0.rect.overlaps(hole) })
        #expect(state.rows.allSatisfy { !Rect($0.origin.x, $0.origin.y, $0.origin.x + $0.count * 100, $0.origin.y + 1000)
            .overlaps(Rect(2000, 1200, 3600, 3300)) })
    }

    /// The checker, not the builder, finds a pin that no strap can reach.
    @Test func macroPinWithoutRoomForAViaIsReported() throws {
        let (_, violated) = try memory(halo: 100, pin: Rect(100, 100, 180, 1400))
        #expect(violated.map(\.name) == [.supplyConnection])
        #expect(violated.first?.violations.map(\.objects) == [["ram/VP", "VPWR"]])
    }

    @Test func distanceToAMacroHasNoDefault() {
        #expect { try memory(halo: nil) } throws: { ($0 as? Refusal)?.code == "macro_halo" }
    }

    /// The upper cut needs more metal than the rail is wide. Only the layer between them can widen.
    @Test(arguments: [true, false])
    func stackOnANarrowRailWidensTheLayerBetween(_ fits: Bool) throws {
        var rules = rules
        rules.layers += [.init(name: "v2", kind: .cut, width: 100, spacingRows: [.init(width: 0, spacings: [100])],
                               enclosures: [.init(side: .below, first: 100, second: 100), .init(side: .above, first: 50, second: 50)]),
                         .init(name: "m3", kind: .routing, direction: .vertical, pitch: Point(200, 200), offset: Point(100, 100),
                               width: 100, spacingRows: [.init(width: 0, spacings: [100])])]
        rules.viaRules["VW"] = .init(name: "VW", lower: "m2", cut: "v2", upper: "m3", lowerEnclosure: Point(100, 100),
                                     upperEnclosure: Point(fits ? 50 : 55, 50), cutRect: Rect(-50, -50, 50, 50), cutPitch: Point(200, 200))
        var grid = Self.grid
        grid.domains[0].straps = [.init(layer: "m3", nets: ["VPWR", "VGND"], width: 200, spacing: 200, pitch: 2000, offset: 300)]
        grid.domains[0].connections = [.init(from: "m1", to: "m3", rules: ["VR", "VW"])]
        grid.domains[0].sources = [.init(net: "VPWR", layer: "m3"), .init(net: "VGND", layer: "m3")]
        let builder = PowerGridBuilder(rules: rules, budget: budget), base = try floorplan()
        guard fits else {
            #expect { try builder.build(grid, on: base) } throws: { ($0 as? Refusal)?.code == "via_does_not_fit" }
            return
        }
        let state = try builder.build(grid, on: base).state.canonical()
        let violated = try RevisionChecker(rules: rules, design: design, reportLimit: 5, budget: budget).check(state).filter { $0.outcome == .violated }
        #expect(violated.flatMap(\.violations) == [])
        let patches = state.supplyNets.flatMap(\.shapes).filter { $0.role == .patch }
        #expect(!patches.isEmpty && patches.allSatisfy { $0.layer == "m2" && $0.rect.height >= 300 })
    }

    /// Three neighbors closer than 100 need a distance of 90, which the rule of the array does not have.
    @Test func largeArrayKeepsTheDistanceOfCrowdedCuts() throws {
        var rules = rules
        rules.layers[1].adjacentCutSpacing = .init(spacing: 90, count: 3, within: 100)
        var grid = Self.grid
        grid.domains[0].rails.width = 400
        grid.domains[0].straps[0].width = 400
        // Clear of the port on the same layer, which needs a larger distance from wide metal.
        grid.domains[0].straps[0].offset = 900
        let base = try floorplan()
        let state = try PowerGridBuilder(rules: rules, budget: budget).build(grid, on: base).state.canonical()
        let violated = try RevisionChecker(rules: rules, design: design, reportLimit: 5, budget: budget).check(state).filter { $0.outcome == .violated }
        #expect(violated.flatMap(\.violations) == [])
        #expect(state.viaDefinitions.contains { $0.cuts.count >= 4 })
    }

    /// A shield goes with the wires of its net, so a new grid keeps it or is refused.
    @Test func aNewGridKeepsTheShieldsOfItsNets() throws {
        var base = try build(on: floorplan())
        let shield = Shield(net: "n1", shapes: [LayerRect("m2", Rect(3300, 2000, 3400, 2400))], vias: [])
        base.supplyNets[0].shields = [shield]
        #expect(try build(on: base).supplyNets.map(\.shields) == [[shield], []])
        let name = base.supplyNets[0].name
        base.supplyNets[0].name = "OTHER"
        base.supplyNets.append(.init(name: name, use: .ground, sources: [], shapes: [], vias: []))
        expectRefusal("shielding_supply") { try build(on: base) }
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
        expectRefusal("unknown_macro") { try floorplan { $0.macros = [.init(instance: "x", at: Point(0, 0), orientation: .n, halo: 0)] } }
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

    private func taps(_ state: PhysicalState) -> [Int64] { state.instances.filter { $0.master == "TAP" }.compactMap { $0.pose?.at.x }.sorted() }

    /// Placement blockages and regions lie on the positions that taps would take in an empty row.
    @Test func tapsAvoidBlockagesAndRegionBoundaries() throws {
        let blocked = [Rect(1500, 500, 1950, 4700), Rect(3040, 1500, 3060, 2500)]
        let state = try floorplan { parameters in
            parameters.blockages = blocked.map { .init(layer: nil, rect: $0) }
            parameters.regions = [.init(name: "A", rects: [Rect(2550, 500, 4950, 2500)], instances: [])]
        }
        #expect(try violations(state) == [])
        let region = try #require(state.regions.first)
        #expect(!region.instances.isEmpty && region.instances.allSatisfy { $0.hasPrefix("TAP") })
    }

    @Test func blockedEndCapsAreRefused() {
        expectRefusal("end_cap_blocked") { try floorplan { $0.blockages = [.init(layer: nil, rect: Rect(550, 600, 560, 700))] } }
        expectRefusal("end_cap_blocked") { try floorplan { $0.regions = [.init(name: "A", rects: [Rect(550, 500, 900, 1500)], instances: [])] } }
    }

    @Test func partOfAStrapWithoutAConnectionIsRefused() throws {
        // The macro leaves a part of each strap that no rail crosses.
        #expect { try memory(halo: 100, at: Point(2300, 2700)) } throws: { ($0 as? Refusal)?.code == "strap_without_connection" }
    }

    @Test func numbersOutsideTheRangeAreRefused() throws {
        expectRefusal("coordinate_range") { try floorplan { $0.outline = .explicit(die: Rect(0, 0, .max, 5000), core: Rect(0, 0, 5000, 4000)) } }
        expectRefusal("coordinate_range") { try floorplan { $0.taps?.distance = .max } }
        expectRefusal("coordinate_range") { try floorplan { $0.outline = .utilization(partsPerMillion: 1, heightPerWidthPartsPerMillion: 1, margins: [AdmittedRange.limit, 0, 0, 0]) } }
        let base = try floorplan()
        expectRefusal("coordinate_range") { try build({ $0.domains[0].straps[0].pitch = .max }, on: base) }
    }
}
