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
        state.regions = [.init(name: "fence", rects: [Rect(200, 0, 600, 1000)], instances: ["u1"])]
        state.blockages = [.init(layer: nil, rect: Rect(1600, 0, 1800, 1000)), .init(layer: "m2", rect: Rect(1700, 100, 1900, 300))]
        state.tapRule = .init(master: "TAP", distance: 1700)
        state.instances.append(.init(name: "tap[0]/x", master: "TAP", pose: .init(at: Point(1900, 0), orientation: .fn), isFixed: true,
                                     origin: .physicalOnly, reason: "DEF SOURCE DIST"))
        state.instances.append(.init(name: "b1", master: "BUF", origin: .buffer, reason: "DEF SOURCE TIMING"))
        state.nets.append(.init(name: "in_b", terminals: [.pin(instance: "b1", pin: "Y")], parent: "in", state: .connected))
        state.nets[0].terminals.append(.pin(instance: "b1", pin: "A"))
        state.viaDefinitions = [ReferenceDesign.via("PG", cuts: [Rect(-85, -25, -35, 25), Rect(35, -25, 85, 25)], metal: Rect(-120, -50, 120, 50))]
        state.supplyNets[0].shapes.append(.init(layer: "m2", rect: Rect(700, -50, 900, 1050), role: .strap))
        state.supplyNets[0].shapes.append(.init(layer: "m2", rect: Rect(740, 100, 860, 220), role: .patch))
        state.supplyNets[0].vias.append(.init(definition: "PG", at: Point(800, 0)))
        state.supplyNets[0].vias.append(.init(definition: "PG", at: Point(800, 1000), role: .strap))
        state.ports[1].isFixed = false
        state.fill = [LayerRect("m2", Rect(100, 300, 300, 500))]
        return state.canonical()
    }

    private func read(_ data: Data, for state: PhysicalState) throws -> PhysicalState {
        try DEFReader(rules: rules).read(
            data, core: state.core, tapRule: state.tapRule, domains: state.domains,
            supplySources: state.supplyNets.flatMap { net in net.sources.map { .init(net: net.name, layer: $0.layer, rect: $0.rect) } })
    }

    @Test func exportFollowedByImportKeepsTheState() throws {
        let data = try DEFWriter(rules: rules).write(state)
        let result = try read(data, for: state)
        #expect(result == state)
        #expect(try DEFWriter(rules: rules).write(result) == data)
    }

    @Test func omittedWireExtensionIsHalfTheWidth() throws {
        let text = String(decoding: try DEFWriter(rules: rules).write(state), as: UTF8.self)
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
        ("unsupported_names", "BUSBITCHARS \"[]\"", "BUSBITCHARS \"<>\""),
        ("unsupported_group", "- fence u1", "- other u1"),
        ("invalid_def", "( 500 450 0 )", "( 500 x 0 )"),
    ])
    func unsupportedStatementsAreRefused(_ code: String, _ original: String, _ replacement: String) throws {
        let text = String(decoding: try DEFWriter(rules: rules).write(state), as: UTF8.self)
        try #require(text.contains(original))
        let changed = Data(text.replacingOccurrences(of: original, with: replacement).utf8)
        #expect { try read(changed, for: state) } throws: { ($0 as? Refusal)?.code == code }
    }

    @Test func inexpressibleStatesAreRefused() throws {
        func code(_ change: (inout PhysicalState) -> Void) throws -> String? {
            var state = state
            change(&state)
            do {
                _ = try DEFWriter(rules: rules).write(state)
                return nil
            } catch let refusal as Refusal { return refusal.code }
        }
        #expect(try code { _ in } == nil)
        #expect(try code { $0.nets[0].wires[0].width = 200 } == "wire_width_in_def")
        #expect(try code { $0.nets[0].guides = [LayerRect("m1", Rect(0, 0, 100, 100))] } == "guides_in_def")
        #expect(try code { $0.instances[0].name = "a b" } == "name_in_def")
        #expect(try code { $0.supplyNets[0].shapes[0].rect.y1 += 5 } == "odd_width_in_def")
    }
}
