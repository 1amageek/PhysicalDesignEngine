import Foundation
import LEF
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Compiles unchanged views of the reference processes.
///
/// The variable `OPEN_PROCESS_DIRECTORY` names a directory with the files. They have their own
/// licenses and are not part of the package.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPEN_PROCESS_DIRECTORY"] != nil))
struct OpenProcessTests {
    private func compile(_ technology: String, _ cells: [String]) throws -> ProcessRules {
        let directory = URL(filePath: try #require(ProcessInfo.processInfo.environment["OPEN_PROCESS_DIRECTORY"]))
        func read(_ name: String) throws -> LEFDocument { try LEFLibraryReader.read(Data(contentsOf: directory.appending(path: name))) }
        return try ProcessCompiler().compile(technology: read(technology), cells: cells.map(read), budget: .ample)
    }

    @Test(arguments: [
        ("sg13g2_tech.lef", ["sg13g2_stdcell.lef", "RM_IHPSG13_1P_64x64_c2_bm_bist.lef"]),
        ("sky130_fd_sc_hd.tlef", ["sky130_fd_sc_hd_merged.lef", "sky130_sram_1kbyte_1rw1r_32x256_8.lef"]),
    ])
    func noStatementIsUnsupported(_ technology: String, _ cells: [String]) throws {
        let rules = try compile(technology, cells)
        #expect(rules.statements.filter { $0.treatment == .unsupported } == [])
        #expect(!rules.masters.isEmpty)
    }

    @Test func conditionalCutRulesKeepTheirValues() throws {
        let rules = try compile("sg13g2_tech.lef", ["RM_IHPSG13_1P_64x64_c2_bm_bist.lef"])
        let cuts = rules.layers.compactMap(\.adjacentCutSpacing)
        #expect(cuts == Array(repeating: .init(spacing: 290, count: 3, within: 311), count: 4))
        #expect(rules.layers.flatMap(\.wideMetalCuts) == Array(repeating: .init(count: 2, width: 1400), count: 5))
        let memory = try #require(rules.masters["RM_IHPSG13_1P_64x64_c2_bm_bist"])
        #expect(memory.kind == .block)
        #expect(memory.obstructions.contains { $0.condition == .minimumSpacing(210) })
    }
}
