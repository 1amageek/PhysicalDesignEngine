import Foundation
import PhysicalDesignConstruction
@testable import PhysicalDesignEngine
import PhysicalDesignModel
import PhysicalDesignTestSupport
import SetupAnalysis
import Testing
import TimingCore

@Suite struct TimingTests {
    private func corner(_ name: String, _ resistance: Int64, _ capacitance: Int64, _ libraries: [String] = ["timing"]) -> TimingParameters.Corner {
        .init(name: name, libraries: libraries, resistance: resistance, capacitance: capacitance)
    }

    private func value(_ name: String, _ corner: String, _ result: PhysicalDesignResult) throws -> Int64 {
        try #require(result.measurements.first { $0.name == name && $0.subject == corner }, "\(result)").value
    }

    /// The delays of the library are sums, so the expected slack without resistance follows by hand.
    @Test func slackHasTheUnitsOfTheRequest() async throws {
        try await Project.with { project in
            let base = try await project.placed(), state = try project.state(base)
            let timing = TimingParameters(constraints: project.constraints, corners: [
                corner("none", 0, 0), corner("load", 0, 2_000_000), corner("wire", 3_000_000, 2_000_000)])
            let result = await project.engine().execute(try project.placement("slack", base: base, movable: [], timing: timing))
            #expect(result.status == .completed, "\(result)")

            let rules = try project.rules(), pins = try NetPins(state, rules: rules, budget: .ample)
            /// Micrometers between the two pins of a net.
            func length(_ name: String) throws -> Double {
                let net = try #require(state.nets.firstIndex { $0.name == name }), pin = pins.starts[net]
                #expect(pins.starts[net + 1] == pin + 2)
                return Double(abs(pins.x[pin] - pins.x[pin + 1]) + abs(pins.y[pin] - pins.y[pin + 1])) / 2 / Double(state.databaseUnitsPerMicron)
            }
            func arrival(_ picofarad: Double) throws -> Double {
                let inner = try 0.001 + picofarad * length("n1"), outer = try picofarad * length("out")
                return 1 + 10 * inner + 1 + (0.1 + 10 * inner) + 10 * outer
            }
            // Two attofarad for each micrometer times 10^6 are two picofarad.
            for (name, picofarad) in [("none", 0.0), ("load", 2.0)] {
                let expected = try (2 - arrival(picofarad)) * 1e6
                #expect(try abs(Double(value("worstSetupSlack", name, result)) - expected) <= 1)
                #expect(try value("totalNegativeSetupSlack", name, result) == value("worstSetupSlack", name, result))
                #expect(try value("unconstrainedEndpoints", name, result) == 0)
            }

            // Resistance: the analysis of a netlist that this test writes itself.
            let library = try LibertyParser().timingView(of: Data(contentsOf: project.root.appending(path: "process/cells.lib")), cells: ["INV"])
            let netlist = SetupNetlist(name: "pair", ports: [.init(name: "in", direction: .input), .init(name: "out", direction: .output)],
                                       instances: [.init(name: "u1", cell: "INV"), .init(name: "u2", cell: "INV")],
                                       nets: [.init(name: "in", terminals: [.port(0), .pin(instance: 0, name: "A")]),
                                              .init(name: "n1", terminals: [.pin(instance: 0, name: "Y"), .pin(instance: 1, name: "A")]),
                                              .init(name: "out", terminals: [.pin(instance: 1, name: "Y"), .port(1)])])
            let constraints = try SetupConstraints(sdc: Data(contentsOf: project.root.appending(path: "pair.sdc")), timeUnit: 1e-9, capacitanceUnit: 1e-12)
            var wires = WireEstimate()
            for net in ["in", "n1", "out"] {
                let length = try length(net)
                wires.appendNet([.init(from: 0, to: 1, resistance: 3000 * length, capacitance: 2e-12 * length)])
            }
            let report = try SetupAnalyzer(netlist: netlist, views: [library], constraints: constraints).report(for: wires)
            let expected = try #require(report.worstSlack) * 1e15
            #expect(try abs(Double(value("worstSetupSlack", "wire", result)) - expected) <= 1)
            #expect(try value("worstSetupSlack", "wire", result) < value("worstSetupSlack", "load", result))
        }
    }

    @Test func weightedTimingPlacesTheDesign() async throws {
        try await Project.with { project in
            let base = try await project.placed()
            let timing = TimingParameters(constraints: project.constraints, corners: [corner("wire", 1000, 200)])
            let request = try project.placement("weighted", base: base, weight: 1, timing: timing)
            #expect(try PhysicalDesignEngine.request(from: JSONEncoder().encode(request)) == request)
            let result = await project.engine().execute(request)
            #expect(result.status == .completed && result.revision != nil, "\(result)")
            _ = try value("worstSetupSlack", "wire", result)
            // The later check reads the request again.
            let revision = try #require(result.revision)
            let check = await project.engine().execute(try project.request("check", .check(base: revision, .init(checks: [.placementDensity]))))
            #expect(check.status == .completed && check.checks.first?.outcome == .satisfied, "\(check)")
        }
    }

    @Test func unusableTimingSourcesAreRefused() async throws {
        try await Project.with { project in
            let base = try await project.placed(), text = "create_clock -name virtual -period 2\n", corner = corner("wire", 1000, 200)
            func refusal(_ run: String, _ sdc: String?, _ corners: [TimingParameters.Corner]) async throws -> [String] {
                let constraints = try sdc.map { try project.write("\(run).sdc", Data($0.utf8)) } ?? project.constraints
                let result = await project.engine().execute(try project.placement(run, base: base, movable: [], timing: .init(constraints: constraints, corners: corners)))
                #expect(result.revision == nil)
                return [result.refusal?.reason.rawValue ?? "", result.refusal?.code ?? "", result.refusal?.subject ?? ""]
            }
            let sources = "parameters.timing.constraints", libraries = "parameters.timing.corners[0].libraries"
            #expect(try await refusal("a", "current_design other\n" + text, [corner]) == ["inputContract", "timing_constraints", sources])
            #expect(try await refusal("b", text + "set_input_delay 0 -clock virtual [get_ports none]\n", [corner]) == ["inputContract", "timing_constraints", sources])
            #expect(try await refusal("c", text + "set_multicycle_path 2 -to [get_ports out]\n", [corner]) == ["unsupportedStatement", "unsupported_constraint", sources])
            #expect(try await refusal("d", nil, []) == ["inputContract", "timing_corners", "parameters.timing.corners"])
            #expect(try await refusal("e", nil, [corner, corner]) == ["inputContract", "repeated_corner", "parameters.timing.corners"])
            #expect(try await refusal("f", nil, [self.corner("x", -1, 0)]) == ["inputContract", "value_range", "parameters.timing.corners[0].resistance"])
            #expect(try await refusal("g", nil, [self.corner("x", 0, 0, [])]) == ["inputContract", "timing_libraries", libraries])
            #expect(try await refusal("h", nil, [self.corner("x", 0, 0, ["cells"])])[0] == "inputContract")
            #expect(try await refusal("i", nil, [self.corner("x", 0, 0, ["none"])])[0] == "inputContract")
            #expect(try await refusal("k", nil, [self.corner("x", 0, 0, ["timing", "picoseconds"])]) == ["unsupportedStatement", "different_units", "picoseconds"])
            let weighted = await project.engine().execute(try project.placement("j", base: base, weight: 1, timing: nil))
            #expect(weighted.refusal?.code == "timing_corners")
        }
    }

    @Test func cellWithoutATimingViewIsRefused() async throws {
        try await Project.with(library: { $0.replacing("cell(INV)", with: "cell(OTHER)") }) { project in
            let base = try await project.placed()
            let timing = TimingParameters(constraints: project.constraints, corners: [corner("wire", 0, 0)])
            let result = await project.engine().execute(try project.placement("x", base: base, movable: [], timing: timing))
            #expect(result.refusal?.code == "timing_libraries" && result.refusal?.reason == .inputContract, "\(result)")
        }
        try await Project.with(library: { String($0.prefix(300)) }) { project in
            let base = try await project.placed()
            let timing = TimingParameters(constraints: project.constraints, corners: [corner("wire", 0, 0)])
            let result = await project.engine().execute(try project.placement("x", base: base, movable: [], timing: timing))
            #expect(result.refusal?.code == "unreadable_timing_view" && result.refusal?.subject == "timing", "\(result)")
        }
    }
}
