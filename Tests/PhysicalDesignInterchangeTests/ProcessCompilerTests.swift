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
