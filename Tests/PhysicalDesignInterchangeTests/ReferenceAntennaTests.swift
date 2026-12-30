import Foundation
import LEF
@testable import PhysicalDesignChecks
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Compares antenna ratios with the report of an independent tool on the same routed design.
///
/// `OPEN_PROCESS_DIRECTORY` names the process views and `REFERENCE_ROUTING_DIRECTORY` the results of
/// `Acceptance/route.tcl`. Both are third-party or generated files and not part of the package.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["OPEN_PROCESS_DIRECTORY"] != nil
                    && ProcessInfo.processInfo.environment["REFERENCE_ROUTING_DIRECTORY"] != nil))
struct ReferenceAntennaTests {
    struct Design: Sendable {
        let name: String
        let technology: String
        let cells: [String]
        let core: Rect
        let pinNets: [String: String]
        let violated: Int
    }

    private struct Key: Hashable {
        let pin: String
        let layer: String
        let kind: AntennaRules.Kind
    }

    static let designs = [
        Design(name: "sky130hd-gcd", technology: "sky130_fd_sc_hd.tlef", cells: ["sky130_fd_sc_hd_merged.lef"], core: Rect(2300, 2720, 87860, 89760),
               pinNets: ["VGND": "VSS", "VNB": "VSS", "VPB": "VDD", "VPWR": "VDD"], violated: 3),
        Design(name: "ihp-sg13g2-gcd", technology: "sg13g2_tech.lef", cells: ["sg13g2_stdcell.lef"], core: Rect(17760, 18900, 192480, 196560),
               pinNets: ["VDD": "VDD", "VSS": "VSS"], violated: 0),
    ]

    @Test(arguments: designs)
    func everyRatioAgreesWithTheReference(_ design: Design) throws {
        let environment = ProcessInfo.processInfo.environment
        let process = URL(filePath: try #require(environment["OPEN_PROCESS_DIRECTORY"]))
        let routed = URL(filePath: try #require(environment["REFERENCE_ROUTING_DIRECTORY"])).appending(path: design.name)
        func view(_ name: String) throws -> LEFDocument { try LEFLibraryReader.read(Data(contentsOf: process.appending(path: name))) }
        let rules = try ProcessCompiler().compile(technology: view(design.technology), cells: design.cells.map(view), budget: .ample)
        var state = try DEFReader(rules: rules, budget: .ample).read(Data(contentsOf: routed.appending(path: "routed.def")), core: design.core, tapRule: nil,
                                                     domains: [.init(name: "CORE", region: design.core, pinNets: design.pinNets)], supplySources: [])
        // The reference does not count the metal of the ports. The standard counts all connected metal,
        // so the package does. Without the port shapes, both see the same conductors.
        for index in state.ports.indices { state.ports[index].shapes = [] }
        let budget = ExecutionBudget(.init(seconds: 120, work: 1_000_000_000, memoryBytes: 8_000_000_000))
        let conductors = try ConductorSet(state, rules: rules, budget: budget)
        let metal = try ConductorChecks(conductors, rules: rules, limit: 100, budget: budget)
        var measured: [Key: AntennaChecks.Measurement] = [:]
        let outcome = try AntennaChecks(state: state, rules: rules, conductors: conductors, metal: metal, limit: 100, budget: budget).outcome {
            guard case .pin(let instance, let pin) = $0.terminal else { return }
            measured[Key(pin: "\(instance)/\(pin)", layer: $0.layer, kind: $0.kind)] = $0
        }
        let reference = try Self.report(routed.appending(path: "antenna.rpt"), rules: rules)
        try #require(!reference.isEmpty)
        var differences: [String] = [], compared = 0
        for (key, expected) in reference {
            guard let found = measured[key] else {
                if expected.ratio != 0 { differences.append("\(key.pin) \(key.layer) \(key.kind): missing, reference \(expected.ratio)") }
                continue
            }
            compared += 1
            // The report prints two decimals.
            if abs(found.ratio - expected.ratio) > 0.0051 + 1e-6 * expected.ratio {
                differences.append("\(key.pin) \(key.layer) \(key.kind): \(found.ratio), reference \(expected.ratio)")
            }
            if abs((found.limit ?? 0) - expected.limit) > 0.0051 {
                differences.append("\(key.pin) \(key.layer) \(key.kind): limit \(found.limit ?? 0), reference \(expected.limit)")
            }
        }
        let extra = measured.filter { reference[$0.key] == nil && $0.value.ratio > 0 }
        print("\(design.name): compared \(compared) of \(reference.count) reference values, \(measured.count) measured, \(extra.count) extra, \(differences.count) differences; \(outcome.outcome) \(outcome.violationCount) \(outcome.reason ?? "")")
        #expect(differences.isEmpty, "\(differences.count) differences: \(differences.sorted().prefix(30).joined(separator: "\n"))")
        #expect(extra.isEmpty, "\(extra.keys.prefix(10))")
        #expect(outcome.violationCount == design.violated, "\(outcome.violations)")
    }

    private static func report(_ url: URL, rules: ProcessRules) throws -> [Key: (ratio: Double, limit: Double)] {
        var result: [Key: (ratio: Double, limit: Double)] = [:]
        var pin = "", layer = "", ratio = 0.0
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let words = line.split(separator: " ")
            guard let first = words.first else { continue }
            switch first {
            case "Pin:": pin = String(try #require(words.dropFirst().first))
            case "Layer:": layer = String(try #require(words.last))
            case "Partial", "Cumulative": ratio = try #require(words.last.flatMap { Double($0) })
            case "Required":
                let isRouting = rules.layers.first { $0.name == layer }?.kind == .routing
                let kind: AntennaRules.Kind? = if line.contains("(Gate area)") { .area }
                    else if line.contains("(Side area)") { isRouting ? .sideArea : nil }
                    else if line.contains("(Cumulative area)") { .cumulativeArea }
                    else if line.contains("(Cumulative side area)") { isRouting ? .cumulativeSideArea : nil } else { nil }
                let limit = try #require(words.dropFirst(2).first.flatMap { Double($0) })
                if let kind { result[Key(pin: pin, layer: layer, kind: kind)] = (ratio, limit) }
            default: break
            }
        }
        return result
    }
}
