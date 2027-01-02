import Foundation
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct DEFTests {
    private let rules = ReferenceDesign.rules

    /// The reference state with one object of every statement that DEF supports.
    private var state: PhysicalState {
        var state = ReferenceDesign.state
        state.tracks = [.init(layer: "m1", axis: .y, start: 100, step: 200, count: 5)]
        state.routingCells = [.init(axis: .x, start: 0, step: 500, count: 5), .init(axis: .y, start: 0, step: 500, count: 3)]
        state.nets[0].patches = [LayerRect("m1", Rect(300, 380, 340, 520))]
        state.regions = [.init(name: "fence", rects: [Rect(200, 0, 600, 1000)], instances: ["u1"])]
        state.blockages = [.init(layer: nil, rect: Rect(1600, 0, 1800, 1000)), .init(layer: "m2", rect: Rect(1700, 100, 1900, 300))]
        state.tapRule = .init(master: "TAP", distance: 1700)
        state.instances.append(.init(name: "tap[0]/x", master: "TAP", pose: .init(at: Point(1900, 0), orientation: .fn), isFixed: true,
                                     origin: .physicalOnly, reason: "DEF SOURCE DIST"))
        state.instances.append(.init(name: "gap", master: "GAP", pose: .init(at: Point(1800, 0), orientation: .n), origin: .fill, reason: "DEF SOURCE DIST"))
        state.instances.append(.init(name: "b1", master: "BUF", origin: .buffer, reason: "DEF SOURCE TIMING"))
        state.nets.append(.init(name: "in_b", terminals: [.pin(instance: "b1", pin: "Y")], parent: "in", state: .connected))
        state.nets[0].terminals.append(.pin(instance: "b1", pin: "A"))
        state.viaDefinitions = [ReferenceDesign.via("PG", cuts: [Rect(-85, -25, -35, 25), Rect(35, -25, 85, 25)], metal: Rect(-120, -50, 120, 50))]
        state.supplyNets[0].shapes.append(.init(layer: "m2", rect: Rect(700, -50, 900, 1050), role: .strap))
        state.supplyNets[0].shapes.append(.init(layer: "m2", rect: Rect(740, 100, 860, 220), role: .patch))
        state.supplyNets[0].vias.append(.init(definition: "PG", at: Point(800, 0)))
        state.supplyNets[0].vias.append(.init(definition: "PG", at: Point(800, 1000), role: .strap))
        state.wireRules = [.init(name: "wide", layers: [.init(layer: "m2", width: 200, spacing: 300)])]
        state.nets.append(.init(name: "ruled", terminals: [], state: .connected, rule: "wide", wires: [
            .init(layer: "m2", from: Point(100, 600), to: Point(400, 600), width: 200, fromExtension: 100, toExtension: 0),
            .init(layer: "m2", from: Point(400, 600), to: Point(500, 600), width: 100, fromExtension: 0, toExtension: 50, role: .taper),
            .init(layer: "m1", from: Point(500, 600), to: Point(500, 700), width: 100, fromExtension: 50, toExtension: 50),
        ], vias: [.init(definition: "V", at: Point(500, 600))]))
        state.supplyNets[0].shields = [
            .init(net: "n1", shapes: [LayerRect("m2", Rect(0, 0, 50, 400))], vias: []),
            .init(net: "ruled", shapes: [LayerRect("m2", Rect(100, 300, 400, 400)), LayerRect("m2", Rect(100, 800, 400, 900))], vias: [.init(definition: "V", at: Point(200, 350))]),
        ]
        state.ports[1].isFixed = false
        state.fill = [LayerRect("m2", Rect(100, 300, 300, 500))]
        return state.canonical()
    }

    private func read(_ data: Data, for state: PhysicalState, supplySources: [DEFReader.SupplySource] = []) throws -> PhysicalState {
        try DEFReader(rules: rules, budget: .ample).read(data, core: state.core, tapRule: state.tapRule, domains: state.domains, supplySources: supplySources)
    }

    @Test func exportFollowedByImportKeepsTheState() throws {
        let data = try DEFWriter(rules: rules, budget: .ample).write(state)
        let result = try read(data, for: state)
        #expect(result == state)
        #expect(try DEFWriter(rules: rules, budget: .ample).write(result) == data)
    }

    /// Another tool states the single port of a pin and names its divider.
    @Test func equalStatementsOfAnotherToolGiveTheSameState() throws {
        var state = state
        state.instances[state.instances.firstIndex { $0.name == "tap[0]/x" }!].name = "tap[0].x"
        state = state.canonical()
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
            .replacingOccurrences(of: "DIVIDERCHAR \"/\"", with: "DIVIDERCHAR \"|\"")
            .replacingOccurrences(of: "+ DIRECTION INPUT + USE SIGNAL", with: "+ DIRECTION INPUT + USE SIGNAL + PORT")
            .replacingOccurrences(of: "+ USE POWER + SPECIAL", with: "+ USE POWER")
        try #require(text.contains("+ PORT") && text.contains("\"|\""))
        #expect(try read(Data(text.utf8), for: state) == state)
    }

    /// Other tools need an entry for every routing layer in a rule.
    @Test func rulesTapersAndShieldsHaveTheirStatements() throws {
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
        for part in ["+ HARDSPACING", "+ LAYER m1 WIDTH 100", "+ LAYER m2 WIDTH 200 SPACING 300", "+ NONDEFAULTRULE wide", "TAPER ( 400 600 0 )", "+ SHIELD n1 m2", "+ SHIELD ruled m2"] {
            #expect(text.contains(part), "\(part)")
        }
    }

    @Test func supplyPinsOfCellsAreConnectedInEveryDomain() throws {
        var state = state
        func text() throws -> String { String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self) }
        #expect(try text().contains("- VPWR ( PIN VPWR ) ( * VP )"))

        // The pin has another net in the second domain, so each cell is named.
        let core = state.core, middle = (core.x0 + core.x1) / 2
        let nets = try #require(state.domains.first).pinNets
        state.supplyNets.append(.init(name: "VDD2", use: .power, sources: [], shapes: [], vias: []))
        state.domains = [.init(name: "left", region: Rect(core.x0, core.y0, middle, core.y1), pinNets: nets),
                         .init(name: "right", region: Rect(middle, core.y0, core.x1, core.y1), pinNets: nets.merging(["VP": "VDD2"]) { $1 })]
        state = state.canonical()
        let written = try text()
        #expect(!written.contains("( * VP )") && written.contains("( u1 VP )") && written.contains("( * VN )"))
        #expect(try read(Data(written.utf8), for: state) == state)
        let moved = written.replacingOccurrences(of: "( u1 VP )", with: "").replacingOccurrences(of: "- VDD2", with: "- VDD2 ( u1 VP )")
        #expect { try read(Data(moved.utf8), for: state) } throws: { ($0 as? Refusal)?.code == "unsupported_special_net" }
    }

    @Test func callerSuppliesOnlyTheSourcesThatTheDEFLacks() throws {
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
        let sources = state.supplyNets.flatMap { net in net.sources.map { DEFReader.SupplySource(net: net.name, layer: $0.layer, rect: $0.rect) } }
        try #require(!sources.isEmpty)
        #expect { try read(Data(text.utf8), for: state, supplySources: sources) } throws: { ($0 as? Refusal)?.code == "repeated_supply" }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let kept = lines.filter { !$0.contains("+ SPECIAL") }
        let removed = lines.count - kept.count
        let without = kept.joined(separator: "\n").replacingOccurrences(of: #"\( PIN V\w+ \) "#, with: "", options: .regularExpression).replacingOccurrences(of: "PINS \(state.ports.count + removed) ;", with: "PINS \(state.ports.count) ;")
        #expect(try read(Data(without.utf8), for: state, supplySources: sources) == state)
        #expect(try read(Data(without.utf8), for: state).supplyNets.allSatisfy(\.sources.isEmpty))
    }

    /// Other tools repeat a coordinate with an asterisk and put metal beside the end of a wire.
    @Test func shortRoutesOfAnotherToolGiveTheSameState() throws {
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
        let short = text.replacingOccurrences(of: "( 500 450 0 ) ( 1100 450 0 )", with: "( 500 450 0 ) ( 1100 * 0 )")
        try #require(short != text)
        #expect(try read(Data(short.utf8), for: state) == state)
        let beside = text.replacingOccurrences(of: "m1 ( 300 380 ) RECT ( 0 0 40 140 )", with: "m1 ( 320 450 ) RECT ( -20 -70 20 70 )")
        try #require(beside != text)
        #expect(try read(Data(beside.utf8), for: state) == state)
        // Nothing precedes the first point, so its asterisk has no meaning.
        let open = Data(text.replacingOccurrences(of: "( 500 450 0 )", with: "( * 450 0 )").utf8)
        #expect(throws: Refusal.self) { try read(open, for: state) }
    }

    @Test func omittedWireExtensionIsHalfTheWidth() throws {
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
            .replacingOccurrences(of: "( 500 450 0 ) ( 1100 450 0 )", with: "( 500 450 ) ( 1100 450 )")
        let wire = try #require(try read(Data(text.utf8), for: state).nets.first { $0.name == "n1" }?.wires.first)
        #expect(wire.rect == Rect(450, 400, 1150, 500))
    }

    @Test(arguments: [
        ("unsupported_statement", "+ SOURCE NETLIST ;", "+ SOURCE NETLIST + HALO 1 1 1 1 ;"),
        ("unsupported_statement", "END DESIGN", "SCANCHAINS 0 ;\nEND SCANCHAINS\nEND DESIGN"),
        ("unsupported_statement", "- fence ( 200 0 ) ( 600 1000 )", "- fence ( 200 0 ) ( 600 1000 ) + PROPERTY p 1"),
        ("unsupported_region", "+ TYPE FENCE", "+ TYPE GUIDE"),
        ("unsupported_component", "+ SOURCE DIST", "+ SOURCE USER"),
        ("database_units", "MICRONS 1000", "MICRONS 2000"),
        ("unknown_site", "ROW R0 unit", "ROW R0 other"),
        ("unsupported_attribute", "( u1 Y ) ( u2 A ) + USE SIGNAL", "( u1 Y ) ( u2 A ) + USE CLOCK"),
        ("unsupported_attribute", "- in + NET in", "- in + NET n1"),
        ("unsupported_attribute", "+ DIRECTION INPUT + USE SIGNAL", "+ DIRECTION INPUT + USE CLOCK"),
        ("unsupported_names", "DIVIDERCHAR \"/\"", "DIVIDERCHAR \"|\""),
        ("unsupported_pin", "+ USE POWER + SPECIAL", "+ USE GROUND + SPECIAL"),
        ("unsupported_attribute", "- VPWR + NET VPWR", "- supply + NET VPWR"),
        ("unsupported_names", "BUSBITCHARS \"[]\"", "BUSBITCHARS \"<>\""),
        ("unsupported_group", "- fence u1", "- other u1"),
        ("invalid_def", "( 500 450 0 )", "( 500 x 0 )"),
        ("unsupported_tracks", " STEP 200 LAYER m1 ;", " STEP 200 ;"),
        ("unknown_layer", " STEP 200 LAYER m1 ;", " STEP 200 MASK 1 LAYER m1 ;"),
        ("unsupported_blockage", "- LAYER m2 RECT ( 1700 100 ) ( 1900 300 ) ;", "- LAYER m2 ;"),
        ("unsupported_fill", "- LAYER m2 RECT ( 100 300 ) ( 300 500 ) ;", "- LAYER m2 ;"),
        ("unsupported_row", "DO 20 BY 1", "DO -5 BY 1"),
        ("unsupported_row", "DO 20 BY 1", "DO 0 BY 1"),
        ("unsupported_rule", "+ HARDSPACING", ""),
        ("unsupported_rule", "+ LAYER m1 WIDTH 100", "+ LAYER m1 WIDTH 140"),
        ("unsupported_attribute", "+ LAYER m1 WIDTH 100", "+ LAYER m1 WIDTH 100 WIREEXT 10"),
        ("unknown_rule", "+ NONDEFAULTRULE wide", "+ NONDEFAULTRULE other"),
        ("unsupported_via", "+ RECT m2 ( -120 -50 ) ( 120 50 )", "+ RECT v1 ( -120 -50 ) ( 120 50 )"),
    ])
    func unsupportedStatementsAreRefused(_ code: String, _ original: String, _ replacement: String) throws {
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
        try #require(text.contains(original))
        let changed = Data(text.replacingOccurrences(of: original, with: replacement).utf8)
        #expect { try read(changed, for: state) } throws: { ($0 as? Refusal)?.code == code }
    }

    @Test func inexpressibleStatesAreRefused() throws {
        func code(_ change: (inout PhysicalState) -> Void) throws -> String? {
            var state = state
            change(&state)
            do {
                _ = try DEFWriter(rules: rules, budget: .ample).write(state)
                return nil
            } catch let refusal as Refusal { return refusal.code }
        }
        #expect(try code { _ in } == nil)
        #expect(try code { $0.nets[0].wires[0].width = 200 } == "wire_width_in_def")
        #expect(try code { state in state.nets[state.nets.firstIndex { $0.name == "ruled" }!].wires[0].width += 10 } == "wire_width_in_def")
        #expect(try code { $0.wireRules = [] } == "unknown_rule")
        #expect(try code { $0.instances[0].name = "a b" } == "name_in_def")
        #expect(try code { $0.supplyNets[0].name = $0.ports[0].name } == "supply_port_name")
        #expect(try code { $0.supplyNets[0].shapes[0].rect.y1 += 5 } == "odd_width_in_def")
    }

    /// Each object is compared on its own, so a source with one more or one less differs.
    @Test func repeatedObjectsAreKept() throws {
        let text = String(decoding: try DEFWriter(rules: rules, budget: .ample).write(state), as: UTF8.self)
        let line = "TRACKS Y 100 DO 5 STEP 200 LAYER m1 ;"
        try #require(text.contains(line))
        let result = try read(Data(text.replacingOccurrences(of: line, with: "\(line)\n\(line)").utf8), for: state)
        #expect(result.tracks.count == state.tracks.count + 1)
    }
}
