import Foundation
import CircuiteFoundation
import CircuiteFoundationCrypto
import CoreSpice
import CoreSpiceIO
import PEXParsers
import PhysicalDesignCore
import Testing
@testable import PhysicalDesignLogicHandoff

@Suite("Declared SPEF ideal connections", .timeLimit(.minutes(2)))
struct WholeCandidateIdealConnectionTests {
    private struct NoDependencies: SPICEExactSourceProviding {
        func source(for binding: SPICEExactSourceBinding, work: any SPICESourceWorkAccounting,
            maximumPageByteCount: UInt64) async throws -> SPICECheckedSource {
            throw SPICEExactSourceError.undeclaredSource(binding.key)
        }
    }
    private let text = """
    Declared ideal connection RC
    VIN p 0 0
    Rdrive p a 2
    Cstate d 0 2
    XPEX_whole a d whole_pex
    .subckt whole_pex A D
    Rcontact A D 0
    .ends whole_pex
    .tran 1p 1
    .end
    """
    private func source(_ text: String, resources: WholeCandidateFlowResources) async throws -> PreparedSPICESimulation {
        let bytes = Array(text.utf8)
        let digest = try SHA256ContentDigester().digest(using: .sha256,
            limits: .init(maximumChunkByteCount: UInt64(bytes.count), maximumTotalByteCount: UInt64(bytes.count), maximumUpdateCount: 1)) {
                (lease: borrowing ContentDigestUpdateLease) throws(ContentDigestError) in try lease.update(bytes)
        }
        let binding = SPICEExactSourceBinding(key: "ideal-connection-source", reference: try .init(digest: digest.digest,
            byteCount: UInt64(bytes.count), descriptor: .init(role: .input, kind: .netlist, format: .spice)))
        let root = try SPICECheckedSource.admit(binding: binding, bytes: bytes.span, resources: resources, maximumPageByteCount: 65_536)
        let parser = ParserConfiguration(resolveIncludes: true)
        let environment = try SPICEPreprocessingEnvironment.empty(policyIdentity: "ideal-connection-test-v1",
            configuration: parser, resources: resources, maximumPageByteCount: 65_536)
        let request = try SPICESimulationPreparationRequest(root: root, environment: environment, catalog: [binding], routes: [],
            provider: NoDependencies(), configuration: parser, operatingPolicy: .recordActual,
            limits: .init(maximumElements: 4096, maximumTransformBytes: 16_777_216, maximumSweepPoints: 10,
                maximumPageByteCount: 65_536, numerical: WholeCandidateFlowFixture.numerical),
            profile: .pinnedNgspiceNormalV1, seed: 42, resolutionLimits: WholeCandidateFlowFixture.resolutionLimits())
        return try await SPICESimulationPreparer().prepare(request, resources: resources)
    }
    private func proposal(_ source: PreparedSPICESimulation) throws -> NativePrescribedVoltageFlowRequest {
        let ir = source.circuit
        let topology = MatrixTopology(ir: ir)
        let n = topology.dimension
        let selected = try #require(ir.instances.firstIndex { $0.name.lowercased() == "vin" })
        let zero = try CompensatedValue(high: 0)
        let input = ir.instances[selected]
        let excluded = [try #require(topology.nodeIndex(input.nodes[0])),
            try #require(topology.variableIndex(for: .branchCurrent(input.ownedBranches[0])))]
        let free = (0..<n).filter { !excluded.contains($0) }
        // Only the valid RC fixture consumes these proposals.
        func reduced(_ name: String) throws -> Int {
            let node = try #require(ir.nodeNames.first { $0.value.lowercased() == name }?.key)
            let row = try #require(topology.nodeIndex(node))
            return try #require(free.firstIndex(of: row))
        }
        let a = try reduced("a"), d = try reduced("d")
        let i = try #require(free.indices.first { $0 != a && $0 != d })
        let algebraic = free.indices.filter { $0 != d }
        let fa = try #require(algebraic.firstIndex(of: a)) + 1
        let fi = try #require(algebraic.firstIndex(of: i)) + 1
        func root(_ scale: Double, width: Double) throws -> NativePrescribedVoltageFlowRootProposal {
            // H = (scale^-1 D - q, (A-1)/2 + i, A-D) in actual algebraic order.
            var rows = [[(Int,Double)]](repeating: [], count: 3)
            rows[d] = [(0,scale)]
            rows[a] = [(0,scale),(fi,1)]
            rows[i] = [(0,-scale/2),(fa,1),(fi,-0.5)]
            var offsets = [0], columns = [Int](), values = [Double]()
            for row in rows {
                for (index,value) in row.sorted(by: { $0.0 < $1.0 }) {
                    columns.append(index)
                    values.append(value)
                }
                offsets.append(columns.count)
            }
            let center = try free.indices.map { try CompensatedValue(high: $0 == i ? 0.25 : 0.5) }
            return try .init(coordinates: center.map { try WholeCandidateFlowFixture.ce($0.high-width,$0.high+width) },
                center: center, inverse: .init(dimension: 3, rowPointers: offsets, columnIndices: columns), inverseValues: values)
        }
        return try .init(originalLower: [CompensatedValue](repeating: .init(high: -10), count: n),
            originalUpper: [CompensatedValue](repeating: .init(high: 10), count: n), startTime: zero,
            duration: .init(high: 0.125), sources: [.init(deviceIndex: selected, zeroVoltage: 0, oneVoltage: 1,
                timeOrigin: 0, timeScale: 1, initialNormalized: 1...1, normalized: 1...1, normalizedDerivativePerSecond: 0...0)],
            algebraicRows: algebraic, dynamicInitialCoordinates: [WholeCandidateFlowFixture.ce(0.499,0.501)],
            initial: root(1, width: 0.02), chargeBox: [WholeCandidateFlowFixture.ce(0.9,1.15)],
            window: root(0.5, width: 0.1))
    }
    private func tightProposal(_ source: PreparedSPICESimulation) throws -> NativePrescribedVoltageFlowRequest {
        let request = try proposal(source), topology = MatrixTopology(ir: source.circuit)
        var lower = request.originalLower, upper = request.originalUpper
        for (node,name) in source.circuit.nodeNames where node != .ground {
            let row = try #require(topology.nodeIndex(node))
            lower[row] = try .init(high: name.lowercased() == "p" ? 0.95 : 0.35)
            upper[row] = try .init(high: name.lowercased() == "p" ? 1.05 : 0.65)
        }
        // KCL gives (1-A)/2 in [0.175, 0.325] on the complete terminal domain.
        let contact = try #require(source.circuit.instances.first { $0.typeName == "resistor" && !$0.ownedBranches.isEmpty })
        let branch = try #require(contact.ownedBranches.first)
        let current = try #require(topology.variableIndex(for: .branchCurrent(branch)))
        lower[current] = try .init(high: 0.14)
        upper[current] = try .init(high: 0.36)
        return .init(originalLower: lower, originalUpper: upper, startTime: request.startTime, duration: request.duration,
            sources: request.sources, algebraicRows: request.algebraicRows, dynamicInitialCoordinates: request.dynamicInitialCoordinates,
            initial: request.initial, chargeBox: request.chargeBox, window: request.window)
    }
    @Test func actualPreparedPrimitiveRetainsBothNodesAndNonzeroCurrentChargeLaw() async throws {
        let resources = try WholeCandidateFlowResources()
        do {
            let source = try await source(text, resources: resources)
            let control = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: .init(), limits: WholeCandidateFlowFixture.limits())
            let requested = try tightProposal(source)
            let preparedConnection = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, flow: requested, control: control)
            let connection = try #require(preparedConnection)
            #expect(connection.rows.count == 1 && connection.circuit.nodes == source.circuit.nodes)
            let row = connection.rows[0], old = source.circuit.instances[row.instanceIndex], transformed = connection.circuit.instances[row.instanceIndex]
            #expect(old.typeName == "resistor" && transformed.typeName == "resistor" && old.nodes == transformed.nodes)
            #expect(old.nodes[0] != old.nodes[1] && transformed.ownedBranches == [row.branch])
            let conditions = try source.configuration.options.operatingConditions()
            let circuit = try NativeCircuitPreparer().prepareNativeConstitutive(ir: connection.circuit, registry: .standard(),
                operatingConditions: conditions, limits: WholeCandidateFlowFixture.limits().native,
                numericalLimits: source.configuration.numericalLimits, resources: control, cancellation: control.cancellation)
            try circuit.withIndependentVoltageSources(cancellation: .init()) { view in
                try connection.validate(view.preparation, control: control)
                for fact in view.sources { try connection.rejectSource(fact, control: control) }
                let count = view.sources.count
                #expect(count == 1 && view.preparation.plan.topology.variableMap[.branchCurrent(row.branch)] != nil)
            }
            let flow = try await circuit.certifyPrescribedVoltageFlow(request: connection.request, capture: nil, range: nil,
                limits: WholeCandidateFlowFixture.flowLimits, cancellation: .init())
            let axis = try #require(MatrixTopology(ir: source.circuit).variableIndex(for: .branchCurrent(row.branch)))
            let current = try flow.coordinate(at: axis)
            WholeCandidateFlowFixture.contains(current, 0.25)
            #expect(current.center.bounds.lower - current.radius > 0)
            WholeCandidateFlowFixture.contains(try flow.chargeRateAlmostEverywhere(at: 0), 0.25)
            let pairs = [NativePrescribedVoltageFlowVoltagePair(positive: old.nodes[0], reference: .ground),
                .init(positive: old.nodes[1], reference: .ground)]
            let observations = try flow.observeVoltages(pairs: pairs.span, limits: WholeCandidateFlowFixture.limits().observations, cancellation: .init())
            let first = try observations.observation(at: 0), second = try observations.observation(at: 1)
            // The ideal law equates physical values, not independently rounded CE representations.
            // R=2,C=2: d'=a'=(1-.5)/4=.125 and a(h)=d(h)=1-.5*exp(-h/4).
            let endpoint = 1 - 0.5 * exp(-connection.request.duration.high / 4)
            for observation in [first, second] {
                WholeCandidateFlowFixture.contains(observation.initialVoltage, 0.5)
                WholeCandidateFlowFixture.contains(observation.windowVoltage, 0.5)
                WholeCandidateFlowFixture.contains(observation.windowVoltage, endpoint)
                WholeCandidateFlowFixture.contains(observation.almostEverywhereRate, 0.125)
                #expect(observation.almostEverywhereRate.absoluteUpperBound < 0.2)
            }
            try flow.withScope { scope in
                try connection.validate(scope.preparation, control: control)
                #expect(scope.sources.count == 1 && scope.sources[0].fact.branch != row.branch)
            }
            try circuit.close()
        }
        resources.expectRefund()
    }
    @Test func exactPositiveZeroAndDistinctEndpointsAreRequiredWithoutChangingPositiveResistors() async throws {
        let resources = try WholeCandidateFlowResources()
        do {
            let positive = try await source(text.replacingOccurrences(of: "Rcontact A D 0", with: "Rcontact A D 1"), resources: resources)
            let control = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: .init(), limits: WholeCandidateFlowFixture.limits())
            let valid = try await source(text, resources: resources)
            let positiveProposal = try proposal(valid)
            let unchanged = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: positive, flow: positiveProposal, control: control)
            #expect(unchanged == nil)
            for changed in [text.replacingOccurrences(of: "Rcontact A D 0", with: "Rcontact A D -0"),
                text.replacingOccurrences(of: "Rcontact A D 0", with: "Rcontact A A 0")] {
                let prepared = try await source(changed, resources: resources)
                do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: prepared, flow: positiveProposal, control: control)
                    Issue.record("Unsupported zero-resistance form was silently interpreted") }
                catch PhysicalLogicWholeCandidateFlowFailure.parasitics {}
            }
        }
        resources.expectRefund()
    }
    @Test func passiveContactRejectsSubstitutedSourceAndReversedPreparedTerminals() async throws {
        let resources = try WholeCandidateFlowResources()
        do {
            let prepared = try await source(text, resources: resources)
            let control = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: .init(),
                limits: WholeCandidateFlowFixture.limits())
            let original = try proposal(prepared)
            let mapping = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: prepared, control: control)
            let connection = try #require(mapping)
            let index = try #require(connection.rows.first?.instanceIndex)
            let substituted = NativePrescribedVoltageFlowRequest(
                originalLower: original.originalLower, originalUpper: original.originalUpper,
                startTime: original.startTime, duration: original.duration,
                sources: [.init(deviceIndex: index, zeroVoltage: 0, oneVoltage: 0, timeOrigin: 0, timeScale: 1,
                    initialNormalized: 0...0, normalized: 0...0, normalizedDerivativePerSecond: 0...0)],
                algebraicRows: original.algebraicRows, dynamicInitialCoordinates: original.dynamicInitialCoordinates,
                initial: original.initial, chargeBox: original.chargeBox, window: original.window)
            do {
                _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: prepared, flow: substituted, control: control)
                Issue.record("Accepted caller control of a passive branch")
            } catch PhysicalLogicWholeCandidateFlowFailure.parasitics {}
            let reversed = try await source(text.replacingOccurrences(of: "Rcontact A D 0", with: "Rcontact D A 0"),
                resources: resources)
            let conditions = try reversed.configuration.options.operatingConditions()
            let circuit = try NativeCircuitPreparer().prepare(ir: reversed.circuit, registry: .standard(),
                operatingConditions: conditions, limits: WholeCandidateFlowFixture.limits().native,
                numericalLimits: reversed.configuration.numericalLimits, resources: control)
            do {
                try connection.validate(circuit.record, control: control)
                Issue.record("Accepted reversed prepared contact terminals")
            } catch PhysicalLogicWholeCandidateFlowFailure.parasitics {}
            try circuit.close()
        }
        resources.expectRefund()
    }

    @Test func sameControlRefusalCancellationAndLastMappingCopyRelease() async throws {
        let resources = try WholeCandidateFlowResources()
        do {
            let source = try await source(text, resources: resources), proposal = try proposal(source)
            let token = CancellationToken()
            let control = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: token, limits: WholeCandidateFlowFixture.limits())
            let baseline = resources.counts
            resources.refuseNextReservation()
            do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, flow: proposal, control: control); Issue.record("Storage refusal ignored") }
            catch PhysicalLogicWholeCandidateFlowFailure.resource {}
            resources.refuseNextCharge()
            do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, flow: proposal, control: control); Issue.record("Work refusal ignored") }
            catch PhysicalLogicWholeCandidateFlowFailure.resource {}
            resources.cancelAfterNextCharge(token)
            do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, flow: proposal, control: control); Issue.record("Cancellation ignored") }
            catch PhysicalLogicWholeCandidateFlowFailure.cancelled {}
            #expect(resources.counts.live == baseline.live && resources.counts.temporary == baseline.temporary)
            let fresh = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: .init(), limits: WholeCandidateFlowFixture.limits())
            var original = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, flow: proposal, control: fresh)
            let retained = resources.counts.live
            var copy = original; original = nil
            #expect(copy?.rows.count == 1 && resources.counts.live == retained)
            copy = nil
            #expect(resources.counts.live < retained)
        }
        resources.expectRefund()
    }
    @Test func preparationOnlyRetainsTheSamePassiveBranchWithoutAFlowProposal() async throws {
        let resources = try WholeCandidateFlowResources()
        do {
            let source = try await source(text, resources: resources)
            let control = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: .init(), limits: WholeCandidateFlowFixture.limits())
            let prepared = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, control: control)
            let connection = try #require(prepared)
            #expect(connection.rows.count == 1 && connection.circuit.nodes == source.circuit.nodes)
            #expect(connection.circuit.nodeNames == source.circuit.nodeNames)
            let row = connection.rows[0], original = source.circuit.instances[row.instanceIndex]
            #expect(original.typeName == "resistor" && original.nodes[0] != original.nodes[1])
            #expect(connection.circuit.branches == source.circuit.branches)
            let conditions = try source.configuration.options.operatingConditions()
            let circuit = try NativeCircuitPreparer().prepare(ir: connection.circuit, registry: .standard(),
                operatingConditions: conditions, limits: WholeCandidateFlowFixture.limits().native,
                numericalLimits: source.configuration.numericalLimits, resources: control)
            do {
                try circuit.withIndependentVoltageSources(cancellation: .init()) { view in
                    try connection.validate(view.preparation, control: control)
                    #expect(view.sources.count == 1 && view.sources[0].branch != row.branch)
                    #expect(view.preparation.plan.topology.variableMap[.nodeVoltage(original.nodes[0])] != nil)
                    #expect(view.preparation.plan.topology.variableMap[.nodeVoltage(original.nodes[1])] != nil)
                    #expect(view.preparation.plan.topology.variableMap[.branchCurrent(row.branch)] != nil)
                }
            } catch {
                let primary = error
                do { try circuit.close() }
                catch { throw WholeCandidateFlowFixture.Failure.cleanup(primary: primary, secondary: error) }
                throw primary
            }
            try circuit.close()
            // Parity is checked separately; preparing above never required this numerical proposal.
            let existing = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, flow: proposal(source), control: control)
            let flow = try #require(existing)
            #expect(flow.circuit.nodes == connection.circuit.nodes && flow.circuit.branches == connection.circuit.branches)
            #expect(flow.circuit.instances.count == connection.circuit.instances.count)
            for index in flow.circuit.instances.indices {
                let first = flow.circuit.instances[index], second = connection.circuit.instances[index]
                #expect(first.name == second.name && first.typeName == second.typeName && first.nodes == second.nodes)
                #expect(first.ownedBranches == second.ownedBranches)
            }
            #expect(flow.rows[0].sourceOrdinal == row.sourceOrdinal && flow.rows[0].instanceIndex == row.instanceIndex && flow.rows[0].branch == row.branch)
        }
        resources.expectRefund()
    }
    @Test func preparationOnlyPreservesControlRefusalsAndLastCopyReservation() async throws {
        let resources = try WholeCandidateFlowResources()
        do {
            let source = try await source(text, resources: resources)
            let token = CancellationToken()
            let control = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: token, limits: WholeCandidateFlowFixture.limits())
            let baseline = resources.counts
            resources.refuseNextReservation()
            do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, control: control); Issue.record("Storage refusal ignored") }
            catch PhysicalLogicWholeCandidateFlowFailure.resource {}
            resources.refuseNextCharge()
            do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, control: control); Issue.record("Work refusal ignored") }
            catch PhysicalLogicWholeCandidateFlowFailure.resource {}
            resources.cancelAfterNextCharge(token)
            do { _ = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, control: control); Issue.record("Cancellation ignored") }
            catch PhysicalLogicWholeCandidateFlowFailure.cancelled {}
            #expect(resources.counts.live == baseline.live && resources.counts.temporary == baseline.temporary)
            let fresh = try PhysicalLogicWholeCandidateControl.make(resources: resources, cancellation: .init(), limits: WholeCandidateFlowFixture.limits())
            let freshBaseline = resources.counts
            #expect(freshBaseline.live > baseline.live)
            #expect(freshBaseline.temporary == baseline.temporary)
            var original = try PhysicalLogicWholeCandidateIdealConnections.prepare(source: source, control: fresh)
            let retained = resources.counts.live
            #expect(retained > freshBaseline.live)
            var copy = original; original = nil
            #expect(copy?.rows.count == 1 && resources.counts.live == retained)
            withExtendedLifetime(copy) {}
            copy = nil
            let released = resources.counts
            #expect(released.live == freshBaseline.live)
            #expect(released.temporary == freshBaseline.temporary)
            // Both baseline owners and the new control remain live until these comparisons finish.
            withExtendedLifetime((source, control, fresh)) {}
        }
        resources.expectRefund()
    }
    @Test func actualWholeCandidateKeepsRawPinsAndColdZeroWhilePreparingPassiveEquation() async throws {
        let root = try PhysicalLogicHandoffTests().temporary()
        do {
            let f = try await WholeCandidateFlowFixture.make(root: root, zeroInputContact: true)
            let sdk = try WholeCandidateFlowSDKFixture.make(root: root)
            do {
                // Persist/reload this SAME R0 candidate and reread its exact captured SPEF.
                // A decoded live Flow owner is deliberately not constructed.
                let store = FileSystemPhysicalDesignArtifactStore(projectRoot: f.root)
                let persistence = NativePhysicalLogicCheckedCandidatePersistence()
                let savedLayout = try await store.write(PhysicalDesignJSONCodec().encode(f.assessment.candidate),
                    logicalID: "contact-candidate", relativePath: "contact-candidate.json", kind: .layout, format: .json, runID: "contact-flow")
                var write = try WholeCandidateFlowFixture.context()
                let artifacts = try await persistence.persist(f.assessment,
                    candidateReference: .init(layoutArtifact: savedLayout, topCell: "top",
                        layoutDigest: savedLayout.reference.digest.hexadecimalValue), store: store,
                    runID: "contact-flow", relativeDirectory: "contact-saved", limits: WholeCandidateFlowFixture.handoffLimits(),
                    maximumArtifactBytes: 8_388_608, context: &write)
                let record = try JSONDecoder().decode(PhysicalLogicCheckedCandidateArtifacts.self, from: JSONEncoder().encode(artifacts))
                var read = try WholeCandidateFlowFixture.context()
                let reloaded = try await persistence.reload(record, baseline: f.baseline,
                    store: FileSystemPhysicalDesignArtifactStore(projectRoot: f.root), limits: WholeCandidateFlowFixture.handoffLimits(),
                    maximumArtifactBytes: 8_388_608, context: &read)
                try reloaded.requireBinding(to: f.assessment.candidate)
                let rereadSPEF = try Data(contentsOf: f.root.appendingPathComponent("candidate.spef"))
                #expect(rereadSPEF == f.spef)
                #expect(f.ir.elements.contains { $0.kind == .resistor && $0.value.bitPattern == 0 && $0.nodeB != $0.nodeA })
                let resources = try WholeCandidateFlowResources()
                do {
                    let proposal = try await f.flow(sdk: sdk)
                    let request = try await f.request(sdk: sdk, resources: resources, flow: proposal, spefBytes: rereadSPEF)
                    var context = try WholeCandidateFlowFixture.context()
                    var original: PhysicalLogicWholeCandidateFlow? = try await reloaded.certifyWholeCandidateFlow(preparedSTA: f.prepared,
                        request: request, limits: WholeCandidateFlowFixture.limits(), context: &context, resources: resources, cancellation: .init())
                    var copy = original; original = nil
                    do {
                        let result = try #require(copy)
                        let zero = try #require(result.sourcePreparation.circuit.instances.first {
                            guard $0.typeName == "resistor", case .real(let resistance) = $0.parameters["r"] else { return false }
                            return resistance.bitPattern == 0
                        })
                        #expect(zero.nodes.count == 2 && zero.nodes[0] != zero.nodes[1])
                        try result.observations.flow.withScope { scope in
                            let branch = try #require(zero.ownedBranches.first)
                            let row = try #require(scope.preparation.plan.topology.variableMap[.branchCurrent(branch)])
                            #expect(scope.sources.count == 1 && scope.sources[0].fact.branch != branch)
                            #expect(scope.models.count == 1)
                            let current = try result.observations.flow.coordinate(at: row)
                            WholeCandidateFlowFixture.contains(current, -0.25)
                            WholeCandidateFlowFixture.contains(current, 0.25)
                            #expect(scope.preparation.plan.topology.dimension == proposal.originalLower.count)
                        }
                        // R=2, total C=3: full AC family includes constant U=0/1 and Y' = +/-1/12 at Y=.5.
                        let output = try #require(result.timingContext.record.sources.firstIndex { $0.origin == .prescribedCellOutput })
                        let observation = try result.observations.observation(at: output)
                        WholeCandidateFlowFixture.contains(observation.almostEverywhereRate, -1.0/12)
                        WholeCandidateFlowFixture.contains(observation.almostEverywhereRate, 1.0/12)
                        #expect(result.jointSlices.contains { $0.windowValue == 0...1 && $0.almostEverywhereSlope.contains(0) })
                        #expect(resources.counts.live > 0)
                    }
                    copy = nil
                    // A missing original branch domain cannot be synthesized.
                    let oldProposal = NativePrescribedVoltageFlowRequest(
                        originalLower: Array(proposal.originalLower.dropLast()), originalUpper: Array(proposal.originalUpper.dropLast()),
                        startTime: proposal.startTime, duration: proposal.duration, sources: proposal.sources,
                        algebraicRows: proposal.algebraicRows, dynamicInitialCoordinates: proposal.dynamicInitialCoordinates,
                        initial: proposal.initial, chargeBox: proposal.chargeBox, window: proposal.window)
                    let oldRequest = try await f.request(sdk: sdk, resources: resources, flow: oldProposal)
                    var other = try WholeCandidateFlowFixture.context()
                    do {
                        _ = try await reloaded.certifyWholeCandidateFlow(preparedSTA: f.prepared, request: oldRequest,
                            limits: WholeCandidateFlowFixture.limits(), context: &other, resources: resources, cancellation: .init())
                        Issue.record("A missing final branch domain was invented")
                    } catch PhysicalLogicWholeCandidateFlowFailure.native(let cause) {
                        guard case NativePrescribedVoltageFlowFailure.invalidInput = cause else { throw cause }
                    }
                }
                resources.expectRefund()
            } catch {
                let primary = error
                do { try await sdk.capability.close().wait() }
                catch { throw WholeCandidateFlowFixture.Failure.cleanup(primary: primary, secondary: error) }
                throw primary
            }
            try await sdk.capability.close().wait()
            try FileManager.default.removeItem(at: root)
        } catch {
            let primary = error
            do { try FileManager.default.removeItem(at: root) }
            catch { throw WholeCandidateFlowFixture.Failure.cleanup(primary: primary, secondary: error) }
            throw primary
        }
    }

}
