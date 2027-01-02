import CircuiteFoundation
import Foundation
import PDKCore
import PhysicalDesignCLISupport
import PhysicalDesignConstruction
@testable import PhysicalDesignEngine
import PhysicalDesignModel
import PhysicalDesignPublication
import Synchronization
import Testing

@Suite struct OperationTests {
    private struct Injected: Error {}

    @Test func floorplanGridCheckExportAndImport() async throws {
        try await Project.with { project in
            let floorplan = await project.engine().execute(try project.floorplan("fp"))
            #expect(floorplan.status == .completed, "\(floorplan)")
            let base = try #require(floorplan.revision)
            #expect(floorplan.valueOrigins.map(\.field) == ["parameters.tracks"])

            let grid = await project.engine().execute(try project.grid("pg", base: base))
            #expect(grid.status == .completed, "\(grid)")
            let revision = try #require(grid.revision)

            let check = await project.engine().execute(try project.request("check", .check(base: revision, .init(checks: [.supplyConnection, .shorts]))))
            #expect(check.status == .completed)
            #expect(check.publication == .none)
            #expect(check.checks.map(\.name.rawValue).sorted() == ["shorts", "supplyConnection"])
            #expect(check.checks.allSatisfy { $0.outcome == .satisfied })

            var parameters = PlacementParameters(
                density: .init(tile: 2000, maximumPPM: 800_000), objective: .init(wirelength: 1, congestion: 1, timing: 0),
                congestion: .init(tile: 1000, layers: [.init(layer: "m1", capacityPPM: 500_000), .init(layer: "m2", capacityPPM: 500_000)]))
            let placement = await project.engine().execute(try project.request("place", .placement(base: revision, parameters)))
            let placed = try #require(placement.revision, "\(placement)")
            #expect(try project.state(placed).instances.allSatisfy { $0.pose != nil })
            #expect(Set(placement.measurements.map(\.name)) == ["halfPerimeterWirelength", "overflow", "overflowTiles", "maximumUse"])

            // Only one named cell can move. The later check reads the name from the stored request.
            parameters.movable = [try #require(project.state(placed).instances.first { !$0.isFixed }).name]
            let partial = await project.engine().execute(try project.request("place-one", .placement(base: placed, parameters)))
            let improved = try #require(partial.revision, "\(partial)")

            let routing = await project.engine().execute(try project.routing("route", base: improved))
            let routed = try #require(routing.revision, "\(routing)")
            #expect(try project.state(routed).nets.allSatisfy { $0.state == .connected && !$0.wires.isEmpty })
            #expect(Set(routing.measurements.map(\.name)).isSuperset(of: ["wireLength", "singleCutVias", "trackUse", "fullTiles", "protectionCells"]))
            #expect(routing.checks.first { $0.name == .routingLimits }?.outcome == .satisfied)
            // Only the named net changes, and a later placement removes the wires of the nets that it moves.
            let again = await project.engine().execute(try project.routing("route-one", base: routed, nets: ["n1"]))
            let rerouted = try #require(again.revision, "\(again)")
            #expect(try project.state(rerouted).nets.filter { $0.name != "n1" } == project.state(routed).nets.filter { $0.name != "n1" })

            // The rule stays in the revision with the wires and the shield of its net.
            let rule = RoutingRule(name: "wide", nets: ["n1"], layers: [.init(layer: "m2", width: 200, spacing: 200)], taper: 400,
                                   shield: .init(supply: "VGND", layers: [.init(layer: "m2", width: 100, spacing: 150)], coveragePPM: 0))
            let shielding = await project.engine().execute(try project.routing("route-rule", base: routed, nets: ["n1"], rules: [rule]))
            let ruled = try #require(shielding.revision, "\(shielding)"), ruledState = try project.state(ruled)
            #expect(ruledState.wireRules == [rule.wireRule] && ruledState.nets.first { $0.name == "n1" }?.rule == "wide")
            #expect(shielding.measurements.contains { $0.name == "shieldCoverage" && $0.subject == "n1" })
            #expect(shielding.checks.first { $0.name == .wireRules }?.outcome == .satisfied)

            // A check repeats every outcome of the publication, also the comparison with the base.
            for published in [base, revision, placed, improved, routed, rerouted, ruled] {
                let all = await project.engine().execute(try project.request("all-\(published)", .check(base: published, .init(checks: CheckName.allCases))))
                let record = try JSONDecoder().decode(PhysicalRevision.self, from: project.store.object(published))
                let stored = try JSONDecoder().decode([CheckOutcome].self, from: project.store.object(record.checks))
                #expect(all.checks == stored && stored.count == CheckName.allCases.count)
            }

            let export = await project.engine().execute(try project.request("def", .export(base: routed, .def)))
            let output = try #require(export.output, "\(export)")
            let source = try project.write("import.def", project.store.object(output.object))
            let domain = PhysicalState.Domain(name: "core", region: Project.core, pinNets: Project.pinNets)
            let restored = await project.engine().execute(try project.request("import", .importDEF(.init(
                source: source, core: Project.core, tapRule: .init(master: "TAP", distance: 1200), domains: [domain]))))
            #expect(restored.status == .completed, "\(restored)")
            #expect(try project.state(restored.revision).supplyNets == project.state(routed).supplyNets)
            #expect(try project.state(restored.revision).nets == project.state(routed).nets)
        }
    }

    @Test func repeatedRunReturnsTheRecordedOutcomeAndRevisionsDoNotDependOnTheRun() async throws {
        try await Project.with { project in
            let first = await project.engine().execute(try project.floorplan("a"))
            #expect(await project.engine().execute(try project.floorplan("a")) == first)
            let other = await project.engine().execute(try project.floorplan("b"))
            #expect(other.revision == first.revision)
            let conflict = await project.engine().execute(try project.floorplan("a") { $0.reportLimit = 3 })
            #expect(conflict.refusal?.code == "run_identity_conflict")
        }
    }

    @Test func refusalsStateTheirReasonAndPublishNothing() async throws {
        try await Project.with { project in
            func expect(_ reason: Refusal.Reason, _ code: String, _ request: PhysicalDesignRequest) async {
                let result = await project.engine().execute(request)
                #expect(result.status == .blocked && result.publication == .none && result.revision == nil)
                #expect(result.refusal?.reason == reason && result.refusal?.code == code, "\(result)")
                #expect(result.refusal?.reason == .inputContract || result.refusal?.suggestedActions == [])
            }
            await expect(.unsupportedOperation, "unsupported_operation", try project.request("r1", .unavailable(.clockTree)))
            await expect(.inputContract, "input_identity", try project.floorplan("r2") { $0.design.netlist.byteCount += 1 })
            await expect(.inputContract, "input_path", try project.floorplan("r3") { $0.design.netlist.path = "../x.v" })
            await expect(.inputContract, "unknown_asset", try project.floorplan("r4") { $0.process.technology = "other" })
            await expect(.exhaustedLimit, "exhausted_limit", try project.floorplan("r5") { $0.limits.work = 3 })
            await expect(.inputContract, "unknown_base", try project.request("r6", .check(base: ObjectID(of: Data()), .init(checks: [.shorts]))))
            await expect(.infeasible, "tap_distance", try project.floorplan("r7", tapDistance: 40))
            await expect(.inputContract, "invalid_run_name", try project.floorplan("../r8"))
            await expect(.inputContract, "invalid_limit", try project.floorplan("r10") { $0.limits.seconds = 0 })
            await expect(.violatedCheck, "check_not_evaluated", try project.floorplan("r11") { $0.requiredChecks = [.wellSupply] })
            let base = try #require(await project.engine().execute(try project.floorplan("base")).revision)
            await expect(.inputContract, "repeated_check", try project.request("r12", .check(base: base, .init(checks: []))))
            await expect(.inputContract, "report_limit", try project.request("r13", .export(base: base, .def)) { $0.reportLimit = 1 })
            await expect(.inputContract, "required_checks", try project.request("r14", .export(base: base, .def)) { $0.requiredChecks = [.shorts] })
            // Rails wider than a row touch each other. The checker rejects the constructed state.
            let wide = try project.grid("r9", base: base, railWidth: 1100)
            await expect(.violatedCheck, "violated_check", wide)
            // The blocked result holds the facts of every check.
            let checks = await project.engine().execute(wide).checks
            #expect(Set(checks.map(\.name)) == Set(CheckName.allCases))
            #expect(checks.contains { $0.outcome == .violated && !$0.violations.isEmpty })
        }
    }

    /// The same statement refuses the operation only when it governs a cell of the candidate.
    @Test(arguments: [("MACRO INV\n", true), ("MACRO SPARE\n", false)])
    func unsupportedStatementAboutAUsedCellIsRefused(_ macro: String, _ isRefused: Bool) async throws {
        let spare = "MACRO SPARE\n  CLASS CORE ; SIZE 0.4 BY 1 ; SITE unit ;\nEND SPARE\n"
        try await Project.with(cells: { cells in
            cells.replacing("END LIBRARY", with: spare + "END LIBRARY").replacing(macro, with: macro + "  FIXEDMASK ;\n")
        }) { project in
            let result = await project.engine().execute(try project.floorplan("fp"))
            #expect(result.status == (isRefused ? .blocked : .completed), "\(result)")
            #expect(result.refusal?.reason == (isRefused ? .unsupportedStatement : nil))
            #expect(result.refusal?.subject == (isRefused ? "INV" : nil))
            #expect((result.revision == nil) == isRefused)
        }
    }

    @Test func objectOfAnInterruptedRunIsNoRevision() async throws {
        try await Project.with { project in
            let interrupted = await project.engine { step, path in
                if step == .link, path.contains("/runs/") { throw Injected() }
            }.execute(try project.floorplan("interrupted"))
            #expect(interrupted.publication == .unknown)
            let objects = try FileManager.default.subpathsOfDirectory(atPath: project.root.appending(path: "store/objects").path)
                .compactMap { ObjectID(URL(filePath: $0).lastPathComponent) }
            let revision = try #require(objects.first { identity in
                do {
                    _ = try JSONDecoder().decode(PhysicalRevision.self, from: project.store.object(identity))
                    return true
                } catch { return false }
            })
            let refused = await project.engine().execute(try project.request("early", .check(base: revision, .init(checks: [.shorts]))))
            #expect(refused.refusal?.code == "unknown_base")
            #expect(await project.engine().execute(try project.floorplan("interrupted")).revision == revision)
            let accepted = await project.engine().execute(try project.request("late", .check(base: revision, .init(checks: [.shorts]))))
            #expect(accepted.status == .completed)
        }
    }

    @Test func assetsOfAnotherKindAreRefused() async throws {
        try await Project.with { project in
            var manifest = try PDKManifestCodec.decode(data: Data(contentsOf: project.root.appending(path: "process/manifest.json")))
            for (role, format) in [(PDKAssetRole.lef, ArtifactFormat.liberty), (.liberty, .lef)] {
                manifest.assets[0].role = role
                manifest.assets[0].format = format
                let file = try project.write("process/\(role.rawValue).json", PDKManifestCodec.encode(manifest))
                let result = await project.engine().execute(try project.floorplan(role.rawValue) { $0.process.manifest = file })
                #expect(result.refusal?.code == "asset_kind" && result.refusal?.subject == "process.technology", "\(result)")
            }
        }
    }

    @Test func cancelledRunIsRecorded() async throws {
        try await Project.with { project in
            let request = try project.floorplan("c")
            let task = Task { () -> PhysicalDesignResult in
                while !Task.isCancelled { await Task.yield() }
                return await project.engine().execute(request)
            }
            task.cancel()
            let result = await task.value
            #expect(result.status == .cancelled && result.publication == .none)
            #expect(await project.engine().execute(request) == result)
        }
    }

    @Test func storageFaultIsNeverReportedAsASuccess() async throws {
        try await Project.with { project in
            let count = Mutex(0)
            let complete = await project.engine { _, _ in count.withLock { $0 += 1 } }.execute(try project.floorplan("probe"))
            let total = count.withLock { $0 }
            for fault in stride(from: 0, to: total, by: 3) {
                let position = Mutex(0)
                let request = try project.floorplan("f\(fault)")
                let failed = await project.engine { _, _ in
                    if position.withLock({ value in defer { value += 1 }; return value == fault }) { throw Injected() }
                }.execute(request)
                // Objects exist already, so a later run has fewer steps and can finish before the fault.
                #expect(failed.status == .failed && failed.publication != .committed || failed.revision == complete.revision)
                #expect(await project.engine().execute(request).revision == complete.revision)
            }
        }
    }

    @Test func requestsWithUnknownFieldsAreRefused() async throws {
        try await Project.with { project in
            let data = try JSONEncoder().encode(try project.floorplan("x"))
            #expect(try PhysicalDesignEngine.request(from: data) == project.floorplan("x"))
            func code(_ change: (inout [String: Any]) -> Void) throws -> (String, String)? {
                var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                change(&object)
                do {
                    _ = try PhysicalDesignEngine.request(from: JSONSerialization.data(withJSONObject: object))
                    return nil
                } catch let refusal as Refusal { return (refusal.code, refusal.subject) }
            }
            #expect(try code { $0["priority"] = 1 } ?? ("", "") == ("unknown_field", "priority"))
            #expect(try code { object in
                var parameters = object["parameters"] as? [String: Any] ?? [:]
                parameters["effort"] = NSNull()
                object["parameters"] = parameters
            } ?? ("", "") == ("unknown_field", "parameters.effort"))
            #expect(try code { $0["limits"] = nil } ?? ("", "") == ("invalid_request", "limits"))
            #expect(try code { $0["reportLimit"] = 0 } ?? ("", "") == ("invalid_limit", "reportLimit"))
            #expect(try code { $0["schemaVersion"] = 9 }?.0 == "invalid_request")
            // The parameters of an unavailable operation are not examined.
            var unavailable = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            unavailable["operation"] = "clockTree"
            let decoded = try PhysicalDesignEngine.request(from: JSONSerialization.data(withJSONObject: unavailable))
            #expect(decoded.operation == .unavailable(.clockTree))
        }
    }

    @Test func commandAndEngineReturnTheSameResult() async throws {
        try await Project.with { project in
            let request = try project.floorplan("same")
            let file = project.root.appending(path: "request.json")
            try JSONEncoder().encode(request).write(to: file)
            let command = await PhysicalDesignCommand().run(["--request", file.path, "--project-root", project.root.path])
            #expect(command.exitCode == 0)
            // The engine of the test uses another store, so it executes the request again.
            let result = await project.engine().execute(request)
            #expect(command.output == (try PhysicalDesignEngine.data(of: result)) + Data("\n".utf8))
        }
    }

    @Test(arguments: [
        (["--plan"], "unknown_option"), (["--request"], "option_value"), (["--request", "a", "--request", "b"], "option_value"),
        ([], "missing_option"), (["--request", "/nowhere/request.json", "--project-root", "/nowhere"], "unreadable_request"),
    ])
    func unusableInvocationsRunNothing(_ arguments: [String], _ code: String) async throws {
        let outcome = await PhysicalDesignCommand().run(arguments)
        let object = try #require(try JSONSerialization.jsonObject(with: outcome.output) as? [String: Any])
        #expect(outcome.exitCode == 1)
        #expect((object["refusal"] as? [String: Any])?["code"] as? String == code)
    }

    /// The limit is reported as itself in every phase, and no attempt before the last one publishes anything.
    @Test func everyPhaseEndsAtTheLimit() async throws {
        try await Project.with { project in
            let base = try #require(await project.engine().execute(try project.floorplan("base")).revision)
            let grid = try #require(await project.engine().execute(try project.grid("grid", base: base)).revision)
            let export = await project.engine().execute(try project.request("def", .export(base: grid, .def)))
            let source = try project.write("import.def", project.store.object(try #require(export.output).object))
            let domain = PhysicalState.Domain(name: "core", region: Project.core, pinNets: Project.pinNets)
            let requests: [PhysicalDesignRequest] = [
                try project.floorplan("a"), try project.grid("b", base: base), try project.request("c", .check(base: grid, .init(checks: [.shorts]))),
                try project.request("d", .export(base: grid, .def)),
                try project.placement("p", base: grid, weight: 1, timing: .init(constraints: project.constraints, corners: [
                    .init(name: "typical", libraries: ["timing"], resistance: 1000, capacitance: 200)])),
                try project.routing("r", base: try await project.placed()),
                try project.request("e", .importDEF(.init(source: source, core: Project.core, tapRule: .init(master: "TAP", distance: 1200), domains: [domain]))),
            ]
            for original in requests {
                var limit: Int64 = 1, count = 0
                while true {
                    var request = original
                    request.run += "-\(limit)"
                    request.limits.work = limit
                    let result = await project.engine().execute(request)
                    if result.status == .completed { break }
                    #expect(result.refusal?.code == "exhausted_limit" && result.refusal?.subject == "limits.work", "\(result)")
                    #expect(result.publication == .none && result.revision == nil && result.output == nil)
                    limit = max(limit + 1, limit * 21 / 20)
                    count += 1
                    try #require(count < 1000)
                }
                #expect(count > 100, "\(original.run) ended after \(count) limits")
            }
        }
    }

    @Test func aRefusedRoutingPublishesNothingAndNamesItsNets() async throws {
        try await Project.with { project in
            let placed = try await project.placed()
            func refusal(_ request: PhysicalDesignRequest) async throws -> Refusal {
                let result = await project.engine().execute(request)
                #expect(result.status == .blocked && result.publication == .none && result.revision == nil)
                return try #require(result.refusal)
            }
            let full = try await refusal(project.routing("full", base: placed, capacity: 0))
            #expect(full.reason == .unresolved && full.nets?.isEmpty == false && full.tiles?.isEmpty == false, "\(full)")
            let unknown = try await refusal(project.routing("unknown", base: placed, nets: ["absent"]))
            #expect(unknown.reason == .inputContract && unknown.subject == "parameters.nets[0]")
        }
    }

    /// The missing evaluation of later checks is a consequence of the violation.
    @Test func violationIsReportedBeforeAMissingEvaluation() async throws {
        try await Project.with { project in
            let base = try #require(await project.engine().execute(try project.floorplan("base")).revision)
            var request = try project.grid("wide", base: base, railWidth: 1100)
            request.requiredChecks = [.wellSupply]
            #expect(await project.engine().execute(request).refusal?.code == "violated_check")
        }
    }

    @Test func damagedBasePublishesNothingAndCanBeRepaired() async throws {
        try await Project.with { project in
            let base = try #require(await project.engine().execute(try project.floorplan("base")).revision)
            let file = project.root.appending(path: "store/objects/\(base.hexadecimal.prefix(2))/\(base.hexadecimal)")
            let original = try Data(contentsOf: file)
            var damaged = original
            damaged[10] ^= 1
            try damaged.write(to: file)
            let request = try project.grid("grid", base: base)
            let failed = await project.engine().execute(request)
            #expect(failed.status == .failed && failed.publication == .none && failed.failure?.code == "storage_fault", "\(failed)")
            try original.write(to: file)
            #expect(await project.engine().execute(request).status == .completed)
        }
    }

    /// Two runs keep their own outcomes, or the second one is refused where the file system holds one name.
    @Test func runNamesThatDifferInCaseAreNeverMixed() async throws {
        try await Project.with { project in
            #expect(await project.engine().execute(try project.floorplan("Run")).run == "Run")
            let other = await project.engine().execute(try project.floorplan("run"))
            #expect(other.run == "run")
            #expect(other.status == .completed || other.refusal?.code == "run_identity_conflict")
        }
    }

    @Test func inputsThatAreNoRegularFilesAreRefused() async throws {
        try await Project.with { project in
            #expect(mkfifo(project.root.appending(path: "pipe").path, 0o600) == 0)
            for path in ["pipe", "process", "absent"] {
                let result = await project.engine().execute(try project.floorplan(path) { $0.design.netlist.path = path })
                #expect(result.refusal?.code == "missing_input", "\(result)")
            }
        }
    }

    @Test func numbersOfAnImportOutsideTheRangeAreRefused() async throws {
        try await Project.with { project in
            let source = try project.write("x.def", Data())
            let result = await project.engine().execute(try project.request("i", .importDEF(.init(
                source: source, core: Rect(0, 0, .max, 10)))))
            #expect(result.refusal?.code == "coordinate_range" && result.refusal?.subject == "parameters.core", "\(result)")
        }
    }

    @Test(arguments: [
        (#"{"run":"a","run":"b"}"#, "run"), (#"{"x":[1,{"y":{"z":1,"\u007a":2}}]}"#, "x[1].y.z"), (#"{"a":{"b":1},"c":{"b":"}\",\"b\":"}}"#, nil),
        (#"[{"a":"a"},{"a":["a","a"]}]"#, nil),
    ] as [(String, String?)])
    func repeatedKeysAreFound(_ document: String, _ key: String?) throws {
        _ = try JSONSerialization.jsonObject(with: Data(document.utf8), options: .fragmentsAllowed)
        #expect(JSONKeyScanner.firstRepeatedKey(in: Data(document.utf8)) == key)
    }

    @Test func requestWithARepeatedFieldIsRefused() async throws {
        try await Project.with { project in
            let text = String(decoding: try JSONEncoder().encode(try project.floorplan("x")), as: UTF8.self)
            #expect(throws: Refusal.self) { try PhysicalDesignEngine.request(from: Data(("{\"run\":\"y\"," + text.dropFirst()).utf8)) }
        }
    }

    @Test func timeAndMemoryEndTheRunAsTheirLimit() async throws {
        try await Project.with { project in
            let result = await project.engine().execute(try project.floorplan("memory") { $0.limits.memoryBytes = 1 })
            #expect(result.refusal?.code == "exhausted_limit" && result.refusal?.subject == "limits.memoryBytes", "\(result)")
            #expect(result.publication == .none)
        }
        let budget = ExecutionBudget(.init(seconds: 0, work: 100, memoryBytes: 8_000_000_000))
        do {
            try budget.observe()
            Issue.record("The elapsed time was accepted.")
        } catch let error as ExecutionBudget.Exhausted {
            #expect(error.limit == "seconds")
        }
    }
}
