import CircuiteFoundation
import Foundation
import LogicDesignSerialization
import LogicEngineRuntime
import LogicIR
import LogicKernelCore
import LogicProof
import PhysicalDesignPublication

public struct NativePhysicalLogicCheckedCandidatePersistence: PhysicalLogicCheckedCandidatePersisting {
    public init() {}

    private struct Manifest: Codable {
        let schemaVersion: Int
        let baseline: LogicSynthesisReceipt
        let candidate: ObjectID
        let netlist: ObjectID
        let certificate: ObjectID
        let correspondence: PhysicalLogicECOCorrespondence
        let proofKind: String
    }

    public func persist(_ assessment: PhysicalLogicECOAssessment, store: RevisionStore, limits: PhysicalLogicHandoffLimits,
                        maximumArtifactBytes: UInt64, context: inout LogicKernelContext)
        throws(PhysicalLogicCandidateArtifactError) -> ObjectID {
        do {
            let reservation = try admit(maximumArtifactBytes, context: &context)
            let manifest: ObjectID
            do {
                manifest = try export(assessment, store: store, limits: limits, maximumBytes: maximumArtifactBytes, context: &context)
            } catch {
                try context.releaseStorage(reservation)
                throw error
            }
            try context.releaseStorage(reservation)
            return manifest
        } catch { throw mapped(error) }
    }

    private func export(_ assessment: PhysicalLogicECOAssessment, store: RevisionStore, limits: PhysicalLogicHandoffLimits,
                        maximumBytes: UInt64, context: inout LogicKernelContext) throws -> ObjectID {
        guard case .equivalent(let proof) = assessment.verdict else {
            throw PhysicalLogicCandidateArtifactError.invalidBinding("Only an equivalent assessed candidate can be exported")
        }
        try proof.requireBinding(to: assessment.problem)
        let checked = try NativeLogicEquivalenceChecker().recheck(assessment.problem,
            certificate: proof.proof.certificate, context: &context)
        try checked.requireBinding(to: assessment.problem)
        let names = try naming(assessment.mapped, candidate: assessment.candidate,
            correspondence: assessment.correspondence, limits: limits, context: &context)
        let candidate = try encoder.encode(assessment.candidate)
        try checkSize(candidate, maximumBytes: maximumBytes, context: &context)
        let netlist = try MappedGateVerilogCodec().encode(assessment.mapped, top: assessment.candidate.topCell,
            naming: names, context: &context)
        try checkSize(netlist, maximumBytes: maximumBytes, context: &context)
        try admitProof(checked.proof.certificate, maximumBytes: maximumBytes, context: &context)
        let certificate = try LogicRUPCertificateCodec().encode(checked.proof.certificate)
        try checkSize(certificate, maximumBytes: maximumBytes, context: &context)
        let manifest = try encoder.encode(Manifest(schemaVersion: 2, baseline: assessment.baseline.receipt,
            candidate: ObjectID(of: candidate), netlist: ObjectID(of: netlist), certificate: ObjectID(of: certificate),
            correspondence: assessment.correspondence, proofKind: Self.name(of: checked.kind)))
        try checkSize(manifest, maximumBytes: maximumBytes, context: &context)
        // The manifest names the other objects, so it is stored after them.
        for data in [candidate, netlist, certificate] {
            try checkpoint(&context)
            try store.stage(data)
        }
        try checkpoint(&context)
        return try store.stage(manifest)
    }

    public func reload(_ manifest: ObjectID, baseline: LogicVerifiedSynthesis, store: RevisionStore,
                       limits: PhysicalLogicHandoffLimits, maximumArtifactBytes: UInt64, context: inout LogicKernelContext)
        throws(PhysicalLogicCandidateArtifactError) -> PhysicalLogicECOAssessment {
        do {
            let reservation = try admit(maximumArtifactBytes, context: &context)
            let assessment: PhysicalLogicECOAssessment
            do {
                assessment = try reconstruct(manifest, baseline: baseline, store: store, limits: limits,
                    maximumBytes: maximumArtifactBytes, context: &context)
            } catch {
                try context.releaseStorage(reservation)
                throw error
            }
            try context.releaseStorage(reservation)
            try Task.checkCancellation()
            return assessment
        } catch { throw mapped(error) }
    }

    private func reconstruct(_ identity: ObjectID, baseline: LogicVerifiedSynthesis, store: RevisionStore,
                             limits: PhysicalLogicHandoffLimits, maximumBytes: UInt64,
                             context: inout LogicKernelContext) throws -> PhysicalLogicECOAssessment {
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(Manifest.self, from: read(identity, store, maximumBytes, &context))
        guard manifest.schemaVersion == 2, manifest.baseline == baseline.receipt else {
            throw PhysicalLogicCandidateArtifactError.invalidBinding("Saved candidate export belongs to a different synthesis")
        }
        guard baseline.request.realizationPolicy == .physicalCells else {
            throw PhysicalLogicCandidateArtifactError.invalidBinding("Candidate reload requires checked physical-cell synthesis")
        }
        let candidate = try decoder.decode(PhysicalConnectivity.self, from: read(manifest.candidate, store, maximumBytes, &context))
        try baseline.equivalence.requireBinding(to: baseline.problem)
        let graph = try PhysicalLogicECOProjection.build(baseline, candidate: candidate,
            correspondence: manifest.correspondence, limits: limits, context: &context)
        try NativeMappedGateRealizationValidator().validate(graph, policy: .physicalCells, context: &context)
        let problem = try PhysicalLogicECOProjection.problem(baseline.original, mapped: graph, context: &context)
        let names = try naming(graph, candidate: candidate, correspondence: manifest.correspondence, limits: limits, context: &context)
        let netlist = try read(manifest.netlist, store, maximumBytes, &context)
        let expected = try MappedGateVerilogCodec().encode(graph, top: candidate.topCell, naming: names, context: &context)
        try checkSize(expected, maximumBytes: maximumBytes, context: &context)
        guard netlist == expected else {
            throw PhysicalLogicCandidateArtifactError.invalidBinding("Saved netlist does not describe the exact physical candidate")
        }
        _ = try MappedGateVerilogCodec().decode(netlist, identities: graph, top: candidate.topCell, naming: names, context: &context)
        let certificate = try LogicRUPCertificateCodec().decode(read(manifest.certificate, store, maximumBytes, &context), context: &context)
        let checked = try NativeLogicEquivalenceChecker().recheck(problem, certificate: certificate, context: &context)
        try checked.requireBinding(to: problem)
        guard manifest.proofKind == Self.name(of: checked.kind) else {
            throw PhysicalLogicCandidateArtifactError.invalidBinding("Saved proof kind differs from the checked problem")
        }
        return .init(baseline: baseline, candidate: candidate, correspondence: manifest.correspondence,
            mapped: graph, problem: problem, verdict: .equivalent(checked))
    }

    private func naming(_ graph: MappedGateDesign, candidate: PhysicalConnectivity,
                        correspondence: PhysicalLogicECOCorrespondence, limits: PhysicalLogicHandoffLimits,
                        context: inout LogicKernelContext) throws -> MappedGateVerilogNaming {
        guard candidate.cells.count <= limits.maximumInstances, candidate.pins.count <= limits.maximumPins,
              candidate.nets.count <= limits.maximumNets else { throw PhysicalLogicCandidateArtifactError.capacity }
        var ports: [DesignEntityID: [String]] = [:]
        try graph.withTables { _, _, _, originalPorts, _, _ in
            for index in originalPorts.indices {
                let port = originalPorts[index]
                try context.charge(.workUnits)
                guard let ids = correspondence.portPinIDs[port.id], ids.count == port.bits.count else {
                    throw PhysicalLogicHandoffError.invalidMapping("Missing exported port-bit correspondence")
                }
                var names: [String] = []
                for id in ids {
                    var name: String?
                    for pin in candidate.pins {
                        try context.charge(.workUnits)
                        if pin.id == id { name = pin.name; break }
                    }
                    guard let name else { throw PhysicalLogicHandoffError.invalidMapping("Missing exported physical port name") }
                    names.append(name)
                }
                ports[port.id] = names
            }
        }
        return .init(instanceNames: correspondence.instanceIDs, netNames: correspondence.netIDs, portBitNames: ports)
    }

    private func admit(_ maximum: UInt64, context: inout LogicKernelContext) throws -> LogicStorageReservation {
        try Task.checkCancellation()
        // Reload retains four encoded inputs plus one canonical re-encoding; publication retains four.
        // This covers explicit Data payloads, not opaque JSON decoder allocation or allocator overhead.
        let count = maximum.multipliedReportingOverflow(by: 5)
        guard maximum > 0, !count.overflow else { throw PhysicalLogicCandidateArtifactError.capacity }
        try context.checkpoint()
        return try context.reserveStorage(byteCount: count.partialValue)
    }
    private func checkSize(_ bytes: Data, maximumBytes: UInt64, context: inout LogicKernelContext) throws {
        guard !bytes.isEmpty, UInt64(bytes.count) <= maximumBytes else { throw PhysicalLogicCandidateArtifactError.capacity }
        try context.charge(.expansion, amount: UInt64(bytes.count))
        try context.charge(.workUnits, amount: UInt64(bytes.count))
    }
    /// Returns the bytes of an object. The store verifies their digest.
    private func read(_ identity: ObjectID, _ store: RevisionStore, _ maximumBytes: UInt64,
                      _ context: inout LogicKernelContext) throws -> Data {
        try checkpoint(&context)
        let bytes = try store.object(identity, maximumByteCount: Int64(clamping: maximumBytes))
        try Task.checkCancellation()
        try context.charge(.expansion, amount: UInt64(bytes.count))
        try context.charge(.workUnits, amount: UInt64(bytes.count))
        return bytes
    }
    private static func name(of kind: CheckedLogicEquivalence.Kind) -> String {
        kind == .combinational ? "combinational" : "statePreservingInduction"
    }
    private func checkpoint(_ context: inout LogicKernelContext) throws {
        try Task.checkCancellation()
        try context.checkpoint()
    }
    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
    private func admitProof(_ certificate: LogicRUPCertificate, maximumBytes: UInt64,
                            context: inout LogicKernelContext) throws {
        let counts = [certificate.formula.clauseCount, certificate.formula.literalCount,
            certificate.additionCount, certificate.literalCount]
        var bound: UInt64 = 256
        for count in counts {
            let payload = UInt64(count).multipliedReportingOverflow(by: 24)
            let next = bound.addingReportingOverflow(payload.partialValue)
            guard !payload.overflow, !next.overflow else { throw PhysicalLogicCandidateArtifactError.capacity }
            bound = next.partialValue
        }
        guard bound <= maximumBytes else { throw PhysicalLogicCandidateArtifactError.capacity }
        try context.charge(.workUnits, amount: bound)
    }
    private func mapped(_ error: any Error) -> PhysicalLogicCandidateArtifactError {
        if let error = error as? PhysicalLogicCandidateArtifactError { return error }
        if let error = error as? PhysicalLogicHandoffError { return .handoff(error) }
        if let error = error as? LogicKernelError { return .kernel(error) }
        if case .oversizedObject? = error as? PublicationError { return .capacity }
        if error is CancellationError { return .cancelled }
        return .underlying(error)
    }
}
