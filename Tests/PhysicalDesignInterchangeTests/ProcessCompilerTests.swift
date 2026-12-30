import Foundation
import LEF
import PhysicalDesignInterchange
import PhysicalDesignModel
import Testing

@Suite struct ProcessCompilerTests {
    private static func technology(header: String = "", layer: String = "", cut: String = "WIDTH 0.05 ;", vias: String = "") -> String {
        """
        VERSION 5.7 ; UNITS DATABASE MICRONS 1000 ; END UNITS MANUFACTURINGGRID 0.005 ; \(header)
        LAYER m1 TYPE ROUTING ; DIRECTION HORIZONTAL ; PITCH 0.2 ; WIDTH 0.1 ; SPACING 0.1 ; \(layer) END m1
        LAYER v1 TYPE CUT ; SPACING 0.06 ; \(cut) END v1
        LAYER m2 TYPE ROUTING ; DIRECTION VERTICAL ; PITCH 0.2 ; WIDTH 0.1 ; SPACING 0.1 ; END m2
        \(vias)
        END LIBRARY
        """
    }

    private static func cells(header: String = "", body: String) -> String {
        "VERSION 5.7 ; \(header) MACRO C CLASS CORE ; SIZE 0.4 BY 1 ; \(body) END C END LIBRARY"
    }

    private func compile(_ technology: String = technology(), _ cells: String = cells(body: "")) throws -> ProcessRules {
        try ProcessCompiler().compile(technology: LEFLibraryReader.read(Data(technology.utf8)), cells: [LEFLibraryReader.read(Data(cells.utf8))])
    }

    private func unsupported(_ rules: ProcessRules) -> [String] { rules.statements.filter { $0.treatment == .unsupported }.map(\.subject) }

    private static let twoCuts = """
        VIA D DEFAULT LAYER m1 ; RECT -0.05 -0.05 0.05 0.2 ; LAYER v1 ; RECT -0.025 -0.025 0.025 0.025 ;
        LAYER v1 ; RECT -0.025 0.125 0.025 0.175 ; LAYER m2 ; RECT -0.05 -0.05 0.05 0.2 ; END D
        """

    @Test func viaKeepsTheCutsOfEveryLayerStatement() throws {
        let rules = try compile(Self.technology(vias: Self.twoCuts))
        #expect(rules.vias["D"]?.cuts == [Rect(-25, -25, 25, 25), Rect(-25, 125, 25, 175)])
        #expect(unsupported(rules) == [])
    }

    @Test func antennaStatementsAreCompiled() throws {
        let layer = "THICKNESS 0.3 ; ANTENNAMODEL OXIDE1 ; ANTENNAAREARATIO 40 ; ANTENNACUMDIFFSIDEAREARATIO PWL ( ( 0 5 ) ( 2 9 ) ) ; ANTENNAMODEL OXIDE2 ; ANTENNADIFFAREARATIO 7 ;"
        let pin = """
            PIN A DIRECTION INPUT ; ANTENNAPARTIALMETALAREA 0.5 LAYER m1 ; ANTENNADIFFAREA 0.2 ; ANTENNAMODEL OXIDE1 ; ANTENNAGATEAREA 0.1 LAYER m1 ;
            ANTENNAMAXAREACAR 5 LAYER m1 ; ANTENNAMODEL OXIDE2 ; ANTENNAGATEAREA 0.4 ; PORT LAYER m1 ; RECT 0 0 0.1 0.1 ; END END A
            """
        let rules = try compile(Self.technology(layer: layer, cut: "WIDTH 0.05 ; ANTENNAAREARATIO 3 ;"), Self.cells(body: pin))
        #expect(rules.layers[0].thickness == 0.3)
        #expect(rules.layers[0].antenna == [
            .oxide1: .init(plain: [.area: 40], diffusion: [.cumulativeSideArea: [.init(diffusionArea: 0, ratio: 5), .init(diffusionArea: 2, ratio: 9)]]),
            .oxide2: .init(diffusion: [.area: [.init(diffusionArea: 0, ratio: 7)]]),
        ])
        #expect(rules.layers[1].antenna == [.oxide1: .init(plain: [.area: 3])])
        #expect(rules.masters["C"]?.pins.first?.antenna == PinAntenna(
            gateAreas: [.oxide1: .init(layers: ["m1": 0.1]), .oxide2: .init(common: 0.4)], diffusionArea: .init(common: 0.2),
            metalArea: .init(layers: ["m1": 0.5]), metalRatios: [.oxide1: ["m1": 5]]))
        #expect(unsupported(rules) == [])
        // Without a thickness, the sidewall area of the layer is unknown.
        #expect(try unsupported(compile(Self.technology(layer: "ANTENNASIDEAREARATIO 400 ;"))) == ["m1"])
    }

    @Test func wellShapesKeepTheirPin() throws {
        let wells = """
            PROPERTYDEFINITIONS LAYER LEF58_TYPE STRING ; END PROPERTYDEFINITIONS
            LAYER nw TYPE MASTERSLICE ; PROPERTY LEF58_TYPE "TYPE NWELL ;" ; END nw LAYER other TYPE MASTERSLICE ; END other
            """
        let body = """
            ORIGIN 0.1 0 ; PIN P DIRECTION INOUT ; USE POWER ; PORT LAYER nw ; RECT 0 0.5 0.4 1 ; END END P
            OBS LAYER nw ; RECT 0 0 0.1 0.1 ; LAYER other ; RECT 0 0 0.4 1 ; END
            """
        let rules = try compile(Self.technology(header: wells), Self.cells(body: body))
        #expect(rules.masters["C"]?.wells == [.init(kind: .n, rect: Rect(100, 0, 200, 100)), .init(kind: .n, rect: Rect(100, 500, 500, 1000), pin: "P")])
        #expect(rules.masters["C"]?.pins.first?.isWellOnly == true)
    }

    @Test func conditionalCutRulesAreCompiled() throws {
        let rules = try compile(Self.technology(layer: "MINIMUMCUT 2 WIDTH 0.3 WITHIN 0.2 FROMABOVE ; MINIMUMCUT 4 WIDTH 0.7 ;",
                                                cut: "WIDTH 0.05 ; SPACING 0.09 ADJACENTCUTS 3 WITHIN 0.1 ;"))
        #expect(rules.layers[0].wideMetalCuts == [.init(side: .above, count: 2, width: 300, within: 200), .init(count: 4, width: 700)])
        #expect(rules.layers[1].adjacentCutSpacing == .init(spacing: 90, count: 3, within: 100))
        #expect(rules.layers[1].maximumSpacing == 60)
        #expect(unsupported(rules) == [])
    }

    /// Without a declared size, only one common size of all vias defines the rule.
    @Test func cutSizeWithoutADeclarationComesFromTheVias() throws {
        let agreed = try compile(Self.technology(cut: "", vias: Self.twoCuts))
        #expect(agreed.layers[1].width == 50 && unsupported(agreed) == [])
        for vias in ["", Self.twoCuts.replacing("0.125 0.025 0.175", with: "0.125 0.025 0.180")] {
            #expect(try unsupported(compile(Self.technology(cut: "", vias: vias))) == ["v1"])
        }
    }

    @Test(arguments: [
        ("", "", ProcessRules.Master.SpacingCondition.effectiveWidth(0)), ("USEMINSPACING OBS ON ;", "", .effectiveWidth(0)),
        ("USEMINSPACING OBS OFF ;", "", nil), ("", "USEMINSPACING OBS OFF ;", nil),
    ])
    func obstructionSpacingFollowsTheStandard(_ technology: String, _ cells: String,
                                              _ expected: ProcessRules.Master.SpacingCondition?) throws {
        let body = "OBS LAYER m1 ; RECT 0 0 0.1 0.1 ; LAYER m2 SPACING 0.21 ; RECT 0 0 0.1 0.1 ; END"
        let rules = try compile(Self.technology(header: technology), Self.cells(header: cells, body: body))
        #expect(rules.masters["C"]?.obstructions.map(\.condition) == [expected, .minimumSpacing(210)])
        #expect(unsupported(rules) == [])
    }

    @Test func conflictingObstructionSpacingIsRefused() {
        #expect { try compile(Self.technology(header: "USEMINSPACING OBS ON ;"), Self.cells(header: "USEMINSPACING OBS OFF ;", body: "")) }
            throws: { ($0 as? Refusal)?.code == "conflicting_statements" }
    }

    @Test(arguments: [
        ("PROPERTY CatenaDesignType \"deviceLevel\" ;", false), ("PROPERTY LEF58_EDGETYPE \"EDGETYPE LEFT a ;\" ;", true),
        ("FIXEDMASK ;", true), ("PIN A TAPERRULE t ; END A", true),
        ("PIN A PORT LAYER m1 SPACING 0.2 ; RECT 0 0 0.1 0.1 ; END END A", true),
        ("OBS LAYER m1 EXCEPTPGNET ; RECT 0 0 0.1 0.1 ; END", true),
    ])
    func statementsThatCanHoldARuleAreUnsupported(_ body: String, _ isUnsupported: Bool) throws {
        let definitions = "PROPERTYDEFINITIONS MACRO CatenaDesignType STRING ; MACRO LEF58_EDGETYPE STRING ; END PROPERTYDEFINITIONS"
        #expect(try unsupported(compile(Self.technology(header: definitions), Self.cells(header: definitions, body: body))) == (isUnsupported ? ["C"] : []))
    }
}
