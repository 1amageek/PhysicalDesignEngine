import CircuiteFoundation
import Foundation
import LogicEngineCore
import LogicEngineRuntime
import LogicIR
import LogicKernelCore
import LogicProof
import PhysicalDesignModel
import PhysicalDesignPublication
import PhysicalDesignLogicHandoff
import Synchronization
import Testing

@Suite("Checked physical candidate artifact persistence", .serialized, .timeLimit(.minutes(2)))
struct CheckedCandidatePersistenceTests {
    private struct Control: LogicRunControlling {
        let cancelled: Bool
        func checkpoint() throws(LogicKernelError) { if cancelled { throw .cancelled } }
    }
    private func context(cancelled: Bool = false) throws -> LogicKernelContext {
        .init(limits: try .init(maximums: Dictionary(uniqueKeysWithValues:
            LogicResource.allCases.map { ($0, UInt64(1_000_000_000)) })), control: Control(cancelled: cancelled))
    }
    private func limits() throws -> PhysicalLogicHandoffLimits {
        try .init(maximumInstances: 100, maximumPins: 1000, maximumNets: 1000)
    }
    private struct Fixture {
        let root: URL
        let baseline: LogicVerifiedSynthesis
        let assessment: PhysicalLogicECOAssessment
        var store: RevisionStore { RevisionStore(root: root.appending(path: "store")) }
    }
    private func fixture(alternateLibrary: Bool = false) async throws -> Fixture {
        let helper = PhysicalLogicHandoffTests(), root = try helper.temporary()
        let source = try helper.input(Data("module top(input a,b,output y);assign y=a&b;endmodule".utf8), name: "top.sv", format: .systemVerilog, root: root)
        let library = try helper.input(Data((PhysicalLogicHandoffTests.liberty + (alternateLibrary ? "\n " : "")).utf8), name: "cells.lib", format: .liberty, root: root)
        let engine = NativeLogicSynthesisEngine(artifactStore: FileSystemLogicArtifactStore(rootDirectory: root))
        let result = try await engine.execute(.init(runID: "export-source", sources: [.init(logicalName: "top.sv", artifact: source)],
            roots: ["top.sv"], top: "top", library: library, limits: helper.limits(), realizationPolicy: .physicalCells))
        let baseline = try await engine.load(result.receipt, limits: helper.limits())
        var cells: [PhysicalConnectivity.Cell] = [], pins: [PhysicalConnectivity.Pin] = [], nets: [PhysicalConnectivity.Net] = []
        var instanceIDs: [DesignEntityID: String] = [:], netIDs: [DesignEntityID: String] = [:], portIDs: [DesignEntityID: [String]] = [:]
        try baseline.mapped.withTables { logicalNets, instances, connections, ports, bits, _ in
            var members = [[String]](repeating: [], count: logicalNets.count)
            for index in instances.indices {
                let instance = instances[index], id = "physical/and-\(index)"
                let cell = try baseline.mapped.library.cell(at: instance.cell)
                instanceIDs[instance.id] = id; cells.append(.init(id: id, master: cell.name))
                for offset in 0..<cell.pinCount {
                    let pin = try cell.pin(at: .init(offset)), n = connections[instance.pins.lowerBound + offset].rawValue
                    let pinID = id + "/" + pin.name; members[n].append(pinID)
                    pins.append(.init(id: pinID, cellID: id, name: pin.name, netID: "physical-net-\(n)", direction: pin.direction == .input ? .input : .output))
                }
            }
            for index in ports.indices {
                var ids: [String] = []
                for bit in 0..<ports[index].bits.count {
                    let id = "terminal-\(index)-\(bit)", n = bits[ports[index].bits.lowerBound + bit].rawValue
                    members[n].append(id); ids.append(id)
                    pins.append(.init(id: id, name: id, netID: "physical-net-\(n)", direction: ports[index].direction == .input ? .input : .output))
                }
                portIDs[ports[index].id] = ids
            }
            for index in logicalNets.indices {
                let id = "physical-net-\(index)"; netIDs[logicalNets[index].id] = id
                nets.append(.init(id: id, pinIDs: members[index]))
            }
        }
        let snapshot = PhysicalConnectivity(topCell: "top", cells: cells, pins: pins, nets: nets)
        var run = try context()
        let assessment = try NativePhysicalLogicECOChecker().check(baseline, candidate: snapshot,
            correspondence: .init(instanceIDs: instanceIDs, netIDs: netIDs, portPinIDs: portIDs, stateInstanceIDs: [:]), limits: limits(), context: &run)
        return .init(root: root, baseline: baseline, assessment: assessment)
    }
    private func cleanup(_ root: URL) { do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) } }
    private func persist(_ fixture: Fixture, to store: RevisionStore? = nil, maximumArtifactBytes: UInt64 = 1_000_000,
                         cancelled: Bool = false) throws -> ObjectID {
        var run = try context(cancelled: cancelled)
        return try NativePhysicalLogicCheckedCandidatePersistence().persist(fixture.assessment, store: store ?? fixture.store,
            limits: limits(), maximumArtifactBytes: maximumArtifactBytes, context: &run)
    }
    private func reload(_ manifest: ObjectID, baseline: LogicVerifiedSynthesis, store: RevisionStore,
                        maximumArtifactBytes: UInt64 = 1_000_000) throws -> PhysicalLogicECOAssessment {
        var run = try context()
        return try NativePhysicalLogicCheckedCandidatePersistence().reload(manifest, baseline: baseline, store: store,
            limits: limits(), maximumArtifactBytes: maximumArtifactBytes, context: &run)
    }
    private func manifest(_ identity: ObjectID, _ store: RevisionStore) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: store.object(identity)) as? [String: Any])
    }

    @Test("Saved physical-name netlist and proof reload checked; replaced objects and a stale library fail")
    func checkedReloadAndTampering() async throws {
        let fixture = try await fixture(); defer { cleanup(fixture.root) }
        let identity = try persist(fixture), store = fixture.store
        #expect(try persist(fixture) == identity)
        let reloaded = try reload(identity, baseline: fixture.baseline, store: store)
        try reloaded.requireBinding(to: fixture.assessment.candidate)
        guard case .equivalent(let checked) = reloaded.verdict else { Issue.record("Reload did not check the saved certificate"); return }
        try checked.requireBinding(to: reloaded.problem)
        let saved = try manifest(identity, store)
        let netlist = try #require((saved["netlist"] as? String).flatMap { ObjectID($0) })
        #expect(String(decoding: try store.object(netlist), as: UTF8.self).contains("\\physical/and-0 "))

        var otherCandidate = fixture.assessment.candidate
        otherCandidate.cells[0].master = "INV"
        #expect(throws: PhysicalLogicHandoffError.self) { try reloaded.requireBinding(to: otherCandidate) }
        for (key, data) in [("certificate", Data("{}".utf8)), ("netlist", Data("module wrong();endmodule".utf8)),
                            ("candidate", try JSONEncoder().encode(otherCandidate)), ("proofKind", nil)] {
            var forged = saved
            forged[key] = try data.map { try store.stage($0).hexadecimal } ?? "statePreservingInduction"
            let forgedIdentity = try store.stage(JSONSerialization.data(withJSONObject: forged))
            #expect(throws: PhysicalLogicCandidateArtifactError.self, "\(key)") {
                try reload(forgedIdentity, baseline: fixture.baseline, store: store)
            }
        }
        let foreign = try await self.fixture(alternateLibrary: true); defer { cleanup(foreign.root) }
        #expect(foreign.baseline.request.library.reference != fixture.baseline.request.library.reference)
        #expect(throws: PhysicalLogicCandidateArtifactError.self) { try reload(identity, baseline: foreign.baseline, store: store) }
    }

    @Test("Byte limits, cancellation and storage faults return no identity")
    func refusals() async throws {
        struct Injected: Error {}
        let fixture = try await fixture(); defer { cleanup(fixture.root) }
        #expect(throws: PhysicalLogicCandidateArtifactError.self) { try persist(fixture, maximumArtifactBytes: 1) }
        #expect(throws: PhysicalLogicCandidateArtifactError.self) { try persist(fixture, cancelled: true) }
        #expect(!FileManager.default.fileExists(atPath: fixture.store.root.path))
        let steps = Mutex(0)
        let identity = try persist(fixture, to: RevisionStore(root: fixture.store.root) { _, _ in steps.withLock { $0 += 1 } })
        #expect(throws: PhysicalLogicCandidateArtifactError.self) {
            try reload(identity, baseline: fixture.baseline, store: fixture.store, maximumArtifactBytes: 64)
        }
        for fault in 0..<steps.withLock({ $0 }) {
            let root = fixture.root.appending(path: "fault-\(fault)"), position = Mutex(0)
            #expect(throws: PhysicalLogicCandidateArtifactError.self) {
                try persist(fixture, to: RevisionStore(root: root) { _, _ in
                    if position.withLock({ value in defer { value += 1 }; return value == fault }) { throw Injected() }
                })
            }
            #expect(try persist(fixture, to: RevisionStore(root: root)) == identity)
        }
    }

    @Test("Task cancellation during a read refuses the reload")
    func taskCancellationDuringRead() async throws {
        let fixture = try await fixture(); defer { cleanup(fixture.root) }
        let identity = try persist(fixture)
        let task = Task {
            try reload(identity, baseline: fixture.baseline, store: RevisionStore(root: fixture.store.root) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
            })
        }
        await #expect {
            _ = try await task.value
        } throws: { error in
            if case .cancelled? = error as? PhysicalLogicCandidateArtifactError { true } else { false }
        }
    }
}
