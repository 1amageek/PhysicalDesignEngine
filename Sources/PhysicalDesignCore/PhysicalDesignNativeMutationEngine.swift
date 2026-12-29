import Foundation
import CircuiteFoundation
import DEF
import LayoutIR

public struct PhysicalDesignNativeMutationEngine: Sendable {
    public struct Outcome: Sendable, Hashable {
        public var snapshot: PhysicalDesignSnapshot?
        public var status: PhysicalDesignExecutionStatus
        public var diagnostics: [DesignDiagnostic]
        public var metrics: [PhysicalDesignMetric]
        public var repairMeasurementEvidence: PhysicalDesignRepairMeasurementEvidence?
        public var sourceAntennaMeasurementEvidence: PhysicalDesignSourceAntennaMeasurementEvidence?
        public var claims: PhysicalDesignCapabilityClaims

        public init(
            snapshot: PhysicalDesignSnapshot?,
            status: PhysicalDesignExecutionStatus,
            diagnostics: [DesignDiagnostic] = [],
            metrics: [PhysicalDesignMetric] = [],
            claims: PhysicalDesignCapabilityClaims = .blocked,
            repairMeasurementEvidence: PhysicalDesignRepairMeasurementEvidence? = nil,
            sourceAntennaMeasurementEvidence: PhysicalDesignSourceAntennaMeasurementEvidence? = nil
        ) {
            self.snapshot = snapshot
            self.status = status
            self.diagnostics = diagnostics
            self.metrics = metrics
            self.claims = claims
            self.repairMeasurementEvidence = repairMeasurementEvidence
            self.sourceAntennaMeasurementEvidence = sourceAntennaMeasurementEvidence
        }
    }

    public init() {}

    public func apply(
        _ request: PhysicalDesignRequest,
        to input: PhysicalDesignSnapshot,
        clockTimingModel: PhysicalDesignClockTimingModel? = nil,
        clockTimingModelReference: PhysicalDesignClockTimingModelReference? = nil
    ) async -> Outcome {
        guard request.processAssets.isEmpty, input.processManifest == nil, input.processAssets.isEmpty else {
            return blocked(code: "process_geometry_unresolved", message: "Process-bound mutation requires exact source intake through the native executor.")
        }
        return await applyPrepared(request, to: input, clockTimingModel: clockTimingModel,
            clockTimingModelReference: clockTimingModelReference, processGeometry: nil)
    }

    func applyPrepared(
        _ request: PhysicalDesignRequest,
        to input: PhysicalDesignSnapshot,
        clockTimingModel: PhysicalDesignClockTimingModel? = nil,
        clockTimingModelReference: PhysicalDesignClockTimingModelReference? = nil,
        processGeometry: PhysicalDesignProcessGeometry?,
        clockCharacterization: PhysicalDesignClockCharacterization? = nil,
        repairMeasurement: NativePhysicalDesignRepairMeasurement? = nil,
        sourceAntennaProjection: PhysicalDesignAntennaSourceProjection? = nil,
        placementCharacterization: NativePhysicalDesignPlacementCharacterization? = nil
    ) async -> Outcome {
        if Task.isCancelled {
            return Outcome(
                snapshot: input,
                status: .cancelled,
                diagnostics: [diagnostic(
                    severity: .warning,
                    code: "execution_cancelled",
                    message: "Physical design execution was cancelled before mutation."
                )]
            )
        }

        guard request.supportsExecutionSchema else {
            return blocked(code: "unsupported_request_schema", message: "Request schema does not admit the selected width policy.",
                actions: ["provide_a_supported_request_schema"])
        }
        if request.configuration.implementationConstraints?.sourceRoutingWidthPolicy == .sourceDefault {
            guard processGeometry != nil else {
                return blocked(code: "source_routing_width_policy_unsupported", message: "Source-default width requires actual source geometry.",
                    actions: ["supply_exact_process_sources"])
            }
        }

        let configurationErrors = request.configuration.validationDiagnostics()
        guard configurationErrors.isEmpty else {
            return blocked(
                code: "invalid_configuration",
                message: configurationErrors.joined(separator: "; ")
            )
        }

        let snapshotErrors = input.validationDiagnostics()
        guard snapshotErrors.isEmpty else {
            return blocked(
                code: "invalid_physical_snapshot",
                message: snapshotErrors.joined(separator: "; ")
            )
        }

        if let processGeometry {
            do {
                try processGeometry.validateAreaStage(request, snapshot: input)
                try processGeometry.validate(input, requirePlacementRows: request.stage != .floorplan)
            }
            catch is CancellationError { return cancelled() }
            catch { return blocked(code: "process_geometry_invalid", message: error.localizedDescription) }
        } else if input.processManifest != nil || !input.processAssets.isEmpty {
            return blocked(code: "process_geometry_unresolved", message: "Process-bound mutation requires exact source intake through the native executor.")
        }

        let outcome: Outcome
        switch request.stage {
        case .floorplan:
            outcome = floorplan(input, configuration: request.configuration, processGeometry: processGeometry)
        case .powerPlanning:
            outcome = powerPlanning(input, configuration: request.configuration, processGeometry: processGeometry)
        case .placement:
            outcome = await placement(input, request: request, processGeometry: processGeometry, characterization: placementCharacterization)
        case .clockTreeSynthesis:
            if let processGeometry {
                guard let clockCharacterization else {
                    return blocked(code: "clock_timing_model_required", message: "Source-bound CTS requires strict Liberty, RC, explicit PWL and constraint admission.", actions: ["provide_clock_timing_model"])
                }
                do {
                    let snapshot = try await NativePhysicalDesignClockTreeSynthesizer().synthesize(input,
                        configuration: request.configuration, geometry: processGeometry, characterization: clockCharacterization)
                    outcome = completed(snapshot,
                        metrics: metrics(for: snapshot), claims: .init(geometry: .verified, timing: .blocked, production: .blocked))
                } catch is CancellationError {
                    return Outcome(snapshot: nil, status: .cancelled)
                } catch {
                    if Task.isCancelled { return Outcome(snapshot: nil, status: .cancelled) }
                    return blocked(code: "cts_characterization_failed", message: String(describing: error))
                }
            } else {
                guard clockTimingModel == nil, clockCharacterization == nil else {
                    return blocked(code: "cts_source_geometry_required", message: "Characterized CTS requires exact process geometry.", actions: ["supply_exact_process_sources"])
                }
                outcome = clockTreeSynthesis(input, configuration: request.configuration, timingModel: nil,
                    timingModelReference: nil, processGeometry: nil)
            }
        case .globalRouting:
            outcome = routing(input, configuration: request.configuration, mode: "global", processGeometry: processGeometry)
        case .detailedRouting:
            outcome = routing(input, configuration: request.configuration, mode: "detailed", processGeometry: processGeometry)
        case .timingECO, .drcRepair:
            outcome = eco(input, configuration: request.configuration, stage: request.stage, processGeometry: processGeometry)
        case .antennaRepair, .hotspotRepair:
            guard let repairMeasurement else {
                return blocked(code: "repair_measurement_profile_required", message: "Repair requires an exact source-bound typed measurement profile.", actions: ["provide_repair_measurement_profile"])
            }
            guard let processGeometry else {
                return blocked(code: "repair_measurement_profile_required", message: "Repair requires exact process geometry.", actions: ["supply_exact_process_sources"])
            }
            if request.stage == .antennaRepair, request.configuration.repairConstraints?.antennaStrategy == nil {
                return blocked(code: "antenna_repair_strategy_missing", message: "Antenna repair requires an explicit caller-selected strategy.", actions: ["set_antenna_strategy"])
            }
            do {
                let result = try await repairMeasurement.repair(input, stage: request.stage, configuration: request.configuration, geometry: processGeometry, sourceAntennaProjection: sourceAntennaProjection)
                outcome = Outcome(snapshot: result.snapshot, status: .completed, metrics: metrics(for: result.snapshot),
                    claims: .init(geometry: .verified, timing: .notApplicable, production: .blocked), repairMeasurementEvidence: result.evidence, sourceAntennaMeasurementEvidence: result.sourceAntennaEvidence)
            } catch is CancellationError { return cancelled() }
            catch {
                if Task.isCancelled { return cancelled() }
                return blocked(code: "repair_measurement_failed", message: String(describing: error))
            }
        case .fillInsertion:
            outcome = fillInsertion(input, configuration: request.configuration, processGeometry: processGeometry)
        case .redundantViaInsertion:
            outcome = redundantViaInsertion(input, configuration: request.configuration, processGeometry: processGeometry)
        }
        let validated = validateCompletedOutcome(outcome)
        if validated.status == .completed, let snapshot = validated.snapshot, let processGeometry {
            do {
                try processGeometry.validateAreaStage(request, snapshot: snapshot)
                try processGeometry.validate(snapshot)
            }
            catch is CancellationError { return cancelled() }
            catch { return blocked(code: "process_geometry_invalid", message: error.localizedDescription) }
        }
        return validated
    }

    private func validateCompletedOutcome(_ outcome: Outcome) -> Outcome {
        guard outcome.status == .completed, let snapshot = outcome.snapshot else { return outcome }
        let diagnostics = snapshot.validationDiagnostics()
        guard diagnostics.isEmpty else {
            return blocked(
                code: "invalid_output_snapshot",
                message: diagnostics.joined(separator: "; ")
            )
        }
        return outcome
    }

    private func floorplan(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        var output = input
        let siteName: String?
        do { siteName = output.rows.isEmpty ? try processGeometry?.floorplanSite(for: output, configuration: configuration) : nil }
        catch { return blocked(code: "process_site_invalid", message: error.localizedDescription) }
        if output.die == nil {
            output.die = PhysicalDesignSnapshot.Rect(
                x: 0,
                y: 0,
                width: configuration.dieWidth,
                height: configuration.dieHeight
            )
        }
        if output.core == nil, let die = output.die {
            output.core = PhysicalDesignSnapshot.Rect(
                x: die.x + configuration.coreMargin,
                y: die.y + configuration.coreMargin,
                width: die.width - configuration.coreMargin * 2,
                height: die.height - configuration.coreMargin * 2
            )
        }
        if output.rows.isEmpty, let core = output.core {
            let rowCount = max(1, core.height / configuration.rowHeight)
            output.rows = (0..<rowCount).map { index in
                PhysicalDesignSnapshot.Row(
                    id: "row_\(index)",
                    originX: core.x,
                    originY: core.y + index * configuration.rowHeight,
                    siteWidth: configuration.siteWidth,
                    height: configuration.rowHeight,
                    siteCount: max(1, core.width / configuration.siteWidth),
                    siteName: siteName
                )
            }
        }
        if let core = output.core {
            var implementationState = output.implementationState ?? PhysicalDesignImplementationState()
            let constraints = configuration.implementationConstraints ?? .default
            if implementationState.tracks.isEmpty {
                // FIXME(INCOMPLETE_IMPLEMENTATION): Floorplan API/CLI execution synthesizes smoke tracks without process views. Production requires digest-bound PDK layer directions, pitches and legal origins before these tracks can prove process correctness.
                implementationState.tracks = configuration.preferredRoutingLayers.map { layer in
                    let direction = layer.isMultiple(of: 2) ? "vertical" : "horizontal"
                    let extent = direction == "horizontal" ? core.height : core.width
                    return PhysicalDesignImplementationState.Track(
                        id: "track_M\(layer)",
                        layer: layer,
                        direction: direction,
                        origin: direction == "horizontal" ? core.y : core.x,
                        spacing: constraints.trackPitch,
                        count: max(1, extent / constraints.trackPitch)
                    )
                }
            }
            if implementationState.powerDomains.isEmpty {
                implementationState.powerDomains = [PhysicalDesignImplementationState.PowerDomain(
                    id: "power_domain_default",
                    netIDs: configuration.powerNetNames,
                    geometry: core
                )]
            }
            if implementationState.pads.isEmpty, let die = output.die {
                implementationState.pads = output.pins.filter { $0.cellID == nil }.map { pin in
                    let side = padSide(for: pin, die: die)
                    let geometry = padGeometry(for: pin, side: side, die: die, configuration: configuration)
                    return PhysicalDesignImplementationState.Pad(
                        id: "pad_\(pin.id)",
                        pinID: pin.id,
                        side: side,
                        geometry: geometry,
                        placed: true
                    )
                }.sorted { $0.id < $1.id }
            }
            output.implementationState = implementationState
        }
        output.metadata["floorplanStatus"] = "generated"
        return completed(
            output,
            metrics: metrics(for: output)
        )
    }

    private func powerPlanning(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        guard let core = input.core else {
            return blocked(
                code: "core_geometry_missing",
                message: "Power planning requires a core rectangle.",
                actions: ["provide_core_geometry"]
            )
        }
        if let processGeometry {
            let powerIDs = Set(configuration.powerNetNames)
            guard !powerIDs.isEmpty, input.powerStructures.isEmpty,
                  powerIDs.allSatisfy({ id in input.nets.contains { $0.id == id && $0.routingClass == .special && $0.pinIDs.count >= 2 } }) else {
                // FIXME(INCOMPLETE_IMPLEMENTATION): Native power-grid synthesis has no source-bound
                // ring/strap owner. Exact finite SPECIALNETS are routed; missing physical power
                // terminals cannot be replaced by synthetic pins or parity-selected layers.
                return blocked(code: "power_source_connectivity_required", message: "Power planning requires existing exact finite SPECIALNETS power terminals.")
            }
            do {
                var output = input
                for netID in powerIDs.sorted() {
                    output = try PhysicalDesignSourceRouter().route(output, configuration: configuration,
                        mode: "power", onlyNetID: netID, geometry: processGeometry).snapshot
                }
                if output.routes != input.routes || output.vias != input.vias { invalidateRoutingMeasurements(in: &output) }
                output.metadata["powerPlanningStatus"] = "finite_source_nets_routed"
                return completed(output, metrics: metrics(for: output))
            } catch is CancellationError { return cancelled() }
            catch let error as PhysicalDesignSourceRouter.Failure {
                return blocked(code: error.code, message: error.message, actions: error.refusingControl.map { [$0] } ?? [])
            } catch { return blocked(code: "power_source_geometry_invalid", message: error.localizedDescription) }
        }
        var output = input
        guard configuration.siteWidth < min(core.width, core.height) else {
            return blocked(
                code: "power_geometry_invalid",
                message: "Power ring and rail width \(configuration.siteWidth) must be smaller than both core dimensions \(core.width) x \(core.height)."
            )
        }
        let startingCount = output.powerStructures.count
        var existingIDs = Set(output.powerStructures.map(\.id))
        let existingViaIDs = Set(output.vias.map(\.id))
        var powerViasAdded = 0
        for (netIndex, netID) in configuration.powerNetNames.enumerated() {
            let sourcePinID = "power_\(netID)_source"
            let sinkPinID = "power_\(netID)_sink"
            if !output.pins.contains(where: { $0.id == sourcePinID }) {
                output.pins.append(PhysicalDesignSnapshot.Pin(
                    id: sourcePinID,
                    name: "\(netID)_SOURCE",
                    x: core.x,
                    y: core.y + core.height / 2,
                    netID: netID,
                    direction: "inout"
                ))
            }
            if !output.pins.contains(where: { $0.id == sinkPinID }) {
                output.pins.append(PhysicalDesignSnapshot.Pin(
                    id: sinkPinID,
                    name: "\(netID)_SINK",
                    x: core.maxX,
                    y: core.y + core.height / 2,
                    netID: netID,
                    direction: "inout"
                ))
            }
            if let netIndexInSnapshot = output.nets.firstIndex(where: { $0.id == netID }) {
                for pinID in [sourcePinID, sinkPinID] where !output.nets[netIndexInSnapshot].pinIDs.contains(pinID) {
                    output.nets[netIndexInSnapshot].pinIDs.append(pinID)
                }
            } else {
                output.nets.append(PhysicalDesignSnapshot.Net(
                    id: netID,
                    pinIDs: [sourcePinID, sinkPinID]
                ))
            }
            let ringGeometries = [
                PhysicalDesignSnapshot.Rect(x: core.x, y: core.y, width: core.width, height: configuration.siteWidth),
                PhysicalDesignSnapshot.Rect(x: core.x, y: core.maxY - configuration.siteWidth, width: core.width, height: configuration.siteWidth),
                PhysicalDesignSnapshot.Rect(x: core.x, y: core.y, width: configuration.siteWidth, height: core.height),
                PhysicalDesignSnapshot.Rect(x: core.maxX - configuration.siteWidth, y: core.y, width: configuration.siteWidth, height: core.height)
            ]
            for (side, geometry) in ringGeometries.enumerated() {
                let id = "power_\(netID)_ring_\(side)"
                guard !existingIDs.contains(id) else { continue }
                output.powerStructures.append(
                    PhysicalDesignSnapshot.PowerStructure(
                        id: id,
                        netID: netID,
                        kind: "ring",
                        layer: 1 + netIndex,
                        geometry: geometry
                    )
                )
                existingIDs.insert(id)
            }
            let strapCount = max(1, core.width / max(configuration.fillWindowSize, configuration.siteWidth * 10))
            let strapDenominator = strapCount + 1 + Int64(configuration.powerNetNames.count)
            for index in 0..<strapCount {
                let strapNumerator = (index + 1 + Int64(netIndex)) * core.width
                let x = core.x + strapNumerator / strapDenominator
                let id = "power_\(netID)_strap_\(index)"
                guard !existingIDs.contains(id) else { continue }
                output.powerStructures.append(
                    PhysicalDesignSnapshot.PowerStructure(
                        id: id,
                        netID: netID,
                        kind: "strap",
                        layer: 2 + netIndex,
                        geometry: PhysicalDesignSnapshot.Rect(
                            x: x,
                            y: core.y,
                            width: configuration.siteWidth,
                            height: core.height
                        )
                    )
                )
                existingIDs.insert(id)
            }
            let railCount = max(1, core.height / max(configuration.fillWindowSize, configuration.siteWidth * 10))
            let railDenominator = railCount + 1 + Int64(configuration.powerNetNames.count)
            for index in 0..<railCount {
                let railNumerator = (index + 1 + Int64(netIndex)) * core.height
                let y = core.y + railNumerator / railDenominator
                let id = "power_\(netID)_rail_\(index)"
                guard !existingIDs.contains(id) else { continue }
                output.powerStructures.append(
                    PhysicalDesignSnapshot.PowerStructure(
                        id: id,
                        netID: netID,
                        kind: "rail",
                        layer: 1 + netIndex,
                        geometry: PhysicalDesignSnapshot.Rect(
                            x: core.x,
                            y: y,
                            width: core.width,
                            height: configuration.siteWidth
                        )
                    )
                )
                existingIDs.insert(id)
                for strapIndex in 0..<strapCount {
                    let strapNumerator = (strapIndex + 1 + Int64(netIndex)) * core.width
                    let x = core.x + strapNumerator / strapDenominator
                    let viaID = "power_\(netID)_via_\(strapIndex)_\(index)"
                    guard !existingViaIDs.contains(viaID) else { continue }
                    var via = PhysicalDesignSnapshot.Via(
                        id: viaID,
                        netID: netID,
                        x: x,
                        y: y,
                        lowerLayer: 1 + netIndex,
                        upperLayer: 2 + netIndex
                    )
                    do { via = try resolveVia(via, processGeometry: processGeometry, within: core) }
                    catch { return blocked(code: "native_via_source_invalid", message: error.localizedDescription) }
                    guard !output.vias.contains(where: {
                        manhattan($0.x, $0.y, via.x, via.y) < (configuration.repairConstraints ?? .default).minimumViaSpacing
                    }) else { continue }
                    output.vias.append(via)
                    powerViasAdded += 1
                }
            }
        }
        output.metadata["powerPlanningStatus"] = "generated"
        let added = output.powerStructures.count - startingCount
        return completed(
            output,
            metrics: metrics(for: output) + [
                PhysicalDesignMetric(name: "powerStructuresAdded", value: Double(added), unit: "structures"),
                PhysicalDesignMetric(name: "powerViasAdded", value: Double(powerViasAdded), unit: "vias"),
                PhysicalDesignMetric(name: "powerConnectivityNets", value: Double(configuration.powerNetNames.count), unit: "nets")
            ]
        )
    }

    private func placement(
        _ input: PhysicalDesignSnapshot,
        request: PhysicalDesignRequest,
        processGeometry: PhysicalDesignProcessGeometry?,
        characterization: NativePhysicalDesignPlacementCharacterization?
    ) async -> Outcome {
        let configuration = request.configuration
        if request.executionIntent == .characterizedTiming && characterization == nil {
            return blocked(code: "placement_timing_profile_required", message: "Timing placement requires independently loaded characterization.", actions: ["provide_placement_timing_profile"])
        }
        guard !input.cells.isEmpty else {
            return blocked(
                code: "mapped_cells_missing",
                message: "Placement requires mapped cells in the physical implementation state.",
                actions: ["provide_mapped_cells"]
            )
        }
        guard !input.rows.isEmpty else {
            return blocked(
                code: "placement_rows_missing",
                message: "Placement requires floorplan rows.",
                actions: ["provide_placement_rows"]
            )
        }

        let allocation: PhysicalDesignPlacementAllocation
        var timingEvidence: PhysicalDesignPlacementTimingEvidence?
        let allocator: any PhysicalDesignPlacementAllocating = NativePhysicalDesignPlacementAllocator()
        do {
            let checkpoint: (@Sendable () throws -> Void)?
            if let budget = characterization?.budget { checkpoint = { try budget.chargeWork(1) } }
            else { checkpoint = nil }
            let baseline = try allocator.allocate(input, configuration: configuration, processGeometry: processGeometry,
                checkpoint: checkpoint)
            if let characterization, let processGeometry {
                (allocation, timingEvidence) = try await NativePhysicalDesignTimingPlacer().optimize(baseline,
                    request: request, geometry: processGeometry, characterization: characterization)
            } else { allocation = baseline }
        } catch is CancellationError {
            return Outcome(snapshot: nil, status: .cancelled,
                diagnostics: [diagnostic(severity: .warning, code: "execution_cancelled",
                    message: "Native placement was cancelled before publication.")])
        } catch let error as PhysicalDesignPlacementTimingError {
            return blocked(code: error.code, message: error.localizedDescription)
        } catch let error as PhysicalDesignPlacementError {
            if case .candidateBudget(_, callerApplied: true) = error {
                return blocked(code: error.code, message: error.localizedDescription, actions: ["maximumPlacementCandidateChecks"])
            }
            return blocked(code: error.code, message: error.localizedDescription)
        } catch {
            return blocked(code: "placement_source_geometry_invalid", message: error.localizedDescription)
        }
        var output = allocation.snapshot
        let blockageConflictCount = allocation.blockageConflictCount
        let core = output.core
        let placedRects = output.cells.map { cell in
            PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
        }
        var overlapCount = 0
        for firstIndex in placedRects.indices {
            for secondIndex in placedRects.indices where secondIndex > firstIndex {
                if placedRects[firstIndex].intersects(placedRects[secondIndex]) {
                    overlapCount += 1
                }
            }
        }
        let outsideCoreCount = output.cells.filter { cell in
            guard let core else { return false }
            return !core.contains(PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height))
        }.count
        let blockedCellCount = output.cells.filter { cell in
            let geometry = PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
            return output.blockages.contains(where: { $0.intersects(geometry) })
        }.count
        let utilization: Double
        if let core, core.width > 0, core.height > 0 {
            let cellArea = output.cells.reduce(0.0) { partial, cell in
                partial + Double(cell.width) * Double(cell.height)
            }
            utilization = cellArea / (Double(core.width) * Double(core.height))
        } else {
            utilization = 0
        }
        let wirelengthObjectiveDBU = estimatedWirelength(output)
        let congestionObjective = maximumRowUtilization(output)
        let legalCellCount = max(0, output.cells.count - overlapCount - outsideCoreCount)
        if output.cells != input.cells {
            if let failure = specialCellMutationFailure(input, configuration: configuration, processGeometry: processGeometry) { return failure }
            invalidateCellGeometryDependents(in: &output)
        }
        var implementationState = output.implementationState ?? PhysicalDesignImplementationState()
        implementationState.placementProof = PhysicalDesignImplementationState.PlacementProof(
            cellCount: output.cells.count,
            legalCellCount: legalCellCount,
            overlapCount: overlapCount,
            outsideCoreCount: outsideCoreCount,
            blockageConflictCount: blockageConflictCount,
            blockedCellCount: blockedCellCount,
            utilization: utilization,
            wirelengthObjectiveDBU: wirelengthObjectiveDBU,
            congestionObjective: congestionObjective
        )
        implementationState.placementProof?.timingEvidence = timingEvidence
        output.implementationState = implementationState
        if overlapCount > 0 || outsideCoreCount > 0 || blockedCellCount > 0 {
            return blocked(
                code: "placement_legality_failed",
                message: "Placement produced \(overlapCount) overlap, \(outsideCoreCount) core-boundary and \(blockedCellCount) blockage conflict(s)."
            )
        }
        var placementDiagnostics: [DesignDiagnostic] = []
        if utilization > configuration.targetUtilization {
            placementDiagnostics.append(diagnostic(
                severity: .warning,
                code: "placement_target_utilization_exceeded",
                message: "Placement utilization \(utilization) exceeds the target \(configuration.targetUtilization)."
            ))
        }
        output.metadata["placementStatus"] = "legalized"
        var timingMetrics: [PhysicalDesignMetric] = []
        if let timingEvidence {
            output.metadata["placementTimingScope"] = timingEvidence.scope
            if timingEvidence.schemaVersion == 2,
               timingEvidence.selectionDisposition == .baselinePreservedNoApplicableSetup {
                guard timingEvidence.candidates.count == 1, timingEvidence.selectedCandidateIndex == 0,
                      timingEvidence.profileContent?.minimumSetupSlackSeconds == nil,
                      timingEvidence.candidates[0].result.payload.setupApplicability == .sourceNotApplicable,
                      timingEvidence.candidates[0].result.payload.worstSetupSlack == nil else {
                    return blocked(code: "placement_timing_unavailable", message: "Nonapplicable setup evidence does not bind the baseline.")
                }
                output.metadata["placementTimingSelectionDisposition"] = "baselinePreservedNoApplicableSetup"
            } else {
                guard let initialSlack = timingEvidence.candidates.first?.result.payload.worstSetupSlack, initialSlack.isFinite,
                      timingEvidence.candidates.indices.contains(timingEvidence.selectedCandidateIndex),
                      let selectedSlack = timingEvidence.candidates[timingEvidence.selectedCandidateIndex].result.payload.worstSetupSlack, selectedSlack.isFinite else {
                    return blocked(code: "placement_timing_unavailable", message: "Selected timing evidence lacks finite setup observations.")
                }
                timingMetrics = [
                    .init(name: "placementInitialSetupSlack", value: initialSlack, unit: "seconds"),
                    .init(name: "placementSelectedSetupSlack", value: selectedSlack, unit: "seconds")]
            }
        }
        return completed(
            output,
            diagnostics: placementDiagnostics,
            metrics: metrics(for: output) + timingMetrics + [
                PhysicalDesignMetric(name: "placementCandidateChecks", value: Double(allocation.candidateChecks), unit: "count"),
                PhysicalDesignMetric(name: "placementCandidateCeiling", value: Double(allocation.candidateCeiling), unit: "count"),
                PhysicalDesignMetric(name: "placementStructuralCeiling", value: Double(allocation.structuralCeiling), unit: "count"),
                PhysicalDesignMetric(
                    name: "placedCellRatio",
                    value: Double(output.cells.filter(\.placed).count) / Double(output.cells.count),
                    unit: "ratio"
                ),
                PhysicalDesignMetric(
                    name: "placementWirelengthObjective",
                    value: wirelengthObjectiveDBU,
                    unit: "database-units"
                ),
                PhysicalDesignMetric(
                    name: "placementCongestionObjective",
                    value: congestionObjective,
                    unit: "ratio"
                )
            ],
            claims: .init(geometry: .verified, timing: timingEvidence == nil ? .notApplicable : .blocked, production: .blocked)
        )
    }

    private func relocatePins(from previous: PhysicalDesignSnapshot.Cell, to cell: PhysicalDesignSnapshot.Cell,
        indices: [Int], in snapshot: inout PhysicalDesignSnapshot) -> DesignDiagnostic? {
        for index in indices {
            let (offsetX, offsetXOverflow) = snapshot.pins[index].x.subtractingReportingOverflow(previous.x)
            let (offsetY, offsetYOverflow) = snapshot.pins[index].y.subtractingReportingOverflow(previous.y)
            let (x, xOverflow) = cell.x.addingReportingOverflow(offsetX)
            let (y, yOverflow) = cell.y.addingReportingOverflow(offsetY)
            guard !offsetXOverflow, !offsetYOverflow, !xOverflow, !yOverflow else {
                return diagnostic(severity: .error, code: "cell_pin_coordinate_overflow",
                    message: "Cell \(cell.id) pin relocation exceeds the coordinate range.", entity: cell.id)
            }
            snapshot.pins[index].x = x
            snapshot.pins[index].y = y
        }
        return nil
    }

    private func invalidateCellGeometryDependents(in snapshot: inout PhysicalDesignSnapshot) {
        snapshot.routes.removeAll()
        snapshot.vias.removeAll()
        snapshot.clockTrees.removeAll()
        snapshot.implementationState?.clockRouteConstraints.removeAll()
        if var state = snapshot.implementationState {
            invalidateCellGeometryProofs(in: &state)
            snapshot.implementationState = state
        }
        snapshot.metadata["routingStatus"] = "requires_routing"
        snapshot.metadata["clockTreeStatus"] = "requires_clock_tree_synthesis"
        snapshot.metadata["clockTimingStatus"] = "invalidated_by_cell_geometry"
    }

    private func invalidateRoutingMeasurements(in snapshot: inout PhysicalDesignSnapshot) {
        snapshot.implementationState?.repairProofs.removeAll()
        for index in snapshot.clockTrees.indices {
            snapshot.clockTrees[index].timingEstimate = nil
            snapshot.clockTrees[index].shortestPathLengthDBU = nil
            snapshot.clockTrees[index].longestPathLengthDBU = nil
        }
        snapshot.metadata["clockTimingStatus"] = "invalidated_by_routing_constraints_or_geometry"
    }

    private func invalidateCellGeometryProofs(in state: inout PhysicalDesignImplementationState) {
        state.routingEvidence = nil
        state.placementProof = nil
        state.repairProofs.removeAll()
    }

    private func insertedCell(id: String, master name: String, near point: (x: Int64, y: Int64),
        snapshot: PhysicalDesignSnapshot, geometry: PhysicalDesignProcessGeometry, isClockBuffer: Bool = false) throws -> PhysicalDesignSnapshot.Cell {
        let master = try geometry.requireMaster(name)
        guard master.definition.macroClass == .core, let core = snapshot.core else {
            throw PhysicalDesignTechnologyError.unsupported("Inserted master \(name) requires source CORE placement geometry.")
        }
        let rows = snapshot.rows.sorted {
            let lhs = absoluteDifference($0.originY, point.y), rhs = absoluteDifference($1.originY, point.y)
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        for row in rows {
            for orientation in DEFOrientation.allCases {
                let size = try geometry.dimensions(master: name, orientation: orientation)
                var cell = PhysicalDesignSnapshot.Cell(id: id, master: name, x: row.originX, y: row.originY,
                    width: size.width, height: size.height, placed: true, isClockBuffer: isClockBuffer, orientation: orientation)
                guard cell.height == row.height, cell.width.isMultiple(of: row.siteWidth), geometry.canPlace(cell, on: row),
                      let location = legalBufferPlacement(near: point, core: core, rows: [row], cells: snapshot.cells,
                        blockages: snapshot.blockages, width: cell.width, height: cell.height) else { continue }
                cell.x = location.x
                cell.y = location.y
                return cell
            }
        }
        throw PhysicalDesignTechnologyError.invalid("Inserted master \(name) has no compatible unblocked source site location.")
    }

    private func resolveVia(_ via: PhysicalDesignSnapshot.Via, processGeometry: PhysicalDesignProcessGeometry?,
        within bounds: PhysicalDesignSnapshot.Rect) throws -> PhysicalDesignSnapshot.Via {
        if let processGeometry { return try processGeometry.resolveVia(via, within: bounds) }
        // FIXME(INCOMPLETE_IMPLEMENTATION): Source-free geometry-smoke power/clock/routing/repair paths retain unnamed point transitions. They cannot qualify fixed-via geometry or process closure without exact source admission.
        return via
    }

    private func pathVias(id: String, netID: String, segments: [PhysicalDesignSnapshot.RouteSegment],
        sourceLayer: Int?, targetLayer: Int?, processGeometry: PhysicalDesignProcessGeometry?,
        within bounds: PhysicalDesignSnapshot.Rect) throws -> [PhysicalDesignSnapshot.Via] {
        guard let first = segments.first, let last = segments.last else { return [] }
        if processGeometry != nil, sourceLayer == nil || targetLayer == nil {
            throw PhysicalDesignTechnologyError.invalid("Process-bound route endpoints require declared pin access layers.")
        }
        var vias: [PhysicalDesignSnapshot.Via] = []
        func append(_ suffix: String, x: Int64, y: Int64, from: Int, to: Int) throws {
            guard from != to else { return }
            let candidate = PhysicalDesignSnapshot.Via(id: "\(id)_\(suffix)", netID: netID, x: x, y: y,
                lowerLayer: min(from, to), upperLayer: max(from, to))
            vias.append(try resolveVia(candidate, processGeometry: processGeometry, within: bounds))
        }
        if let sourceLayer { try append("source_via", x: first.x1, y: first.y1, from: sourceLayer, to: first.layer) }
        for (index, pair) in zip(segments, segments.dropFirst()).enumerated() {
            try append("bend_via_\(index)", x: pair.0.x2, y: pair.0.y2, from: pair.0.layer, to: pair.1.layer)
        }
        if let targetLayer { try append("target_via", x: last.x2, y: last.y2, from: last.layer, to: targetLayer) }
        return vias
    }

    private func appendUniqueVias(_ candidates: [PhysicalDesignSnapshot.Via], to vias: inout [PhysicalDesignSnapshot.Via]) {
        for candidate in candidates where !vias.contains(where: {
            $0.netID == candidate.netID && $0.x == candidate.x && $0.y == candidate.y
                && $0.lowerLayer == candidate.lowerLayer && $0.upperLayer == candidate.upperLayer
        }) { vias.append(candidate) }
    }

    private func clockTreeSynthesis(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        timingModel: PhysicalDesignClockTimingModel?,
        timingModelReference: PhysicalDesignClockTimingModelReference?,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        // FIXME(INCOMPLETE_IMPLEMENTATION): Characterized CTS API/CLI re-execution does not yet recompute retained sink paths and buffer delays. Existing trees must fail until the supplied model is evaluated against every retained sink; an old estimate is not evidence for a new execution.
        if timingModel != nil, !input.clockTrees.isEmpty {
            return blocked(
                code: "cts_existing_tree_recharacterization_unsupported",
                message: "Characterized CTS re-execution requires native re-characterization of the retained clock tree."
            )
        }
        let existingBufferIDs = Set(input.clockTrees.flatMap(\.bufferCellIDs))
        let existingBranchNetIDs = Set(input.pins.filter {
            existingBufferIDs.contains($0.cellID ?? "") && $0.direction.lowercased() == "output"
        }.compactMap(\.netID))
        let clockNets = input.nets.filter { $0.isClock && !existingBranchNetIDs.contains($0.id) }.sorted { $0.id < $1.id }
        guard !clockNets.isEmpty else {
            return blocked(
                code: "clock_net_missing",
                message: "Clock-tree synthesis requires at least one net marked as a clock.",
                actions: ["declare_clock_nets_in_the_snapshot"]
            )
        }
        var output = input
        let pinByID = Dictionary(uniqueKeysWithValues: output.pins.map { ($0.id, $0) })
        let existingIDs = Set(output.clockTrees.map(\.id))
        let implementationConstraints = configuration.implementationConstraints ?? .default
        guard let core = input.core else {
            return blocked(
                code: "core_geometry_missing",
                message: "Clock-tree synthesis requires a core rectangle to bound generated clock routes.",
                actions: ["provide_core_geometry"]
            )
        }
        let tracks = input.implementationState?.tracks ?? []
        let horizontalLayers = routingLayers(direction: "horizontal", configuration: configuration, tracks: tracks).sorted()
        let verticalLayers = routingLayers(direction: "vertical", configuration: configuration, tracks: tracks).sorted()
        guard let horizontalLayer = horizontalLayers.first(where: { $0 == implementationConstraints.clockRouteLayer }) ?? horizontalLayers.first,
              let verticalLayer = verticalLayers.last else {
            return blocked(
                code: "routing_layer_direction_missing",
                message: "Clock-tree synthesis requires configured horizontal and vertical layers from the declared tracks.",
                actions: ["declare_directional_routing_tracks"]
            )
        }
        var implementationState = output.implementationState ?? PhysicalDesignImplementationState()
        var timingDiagnostics: [DesignDiagnostic] = []
        for net in clockNets {
            guard net.pinIDs.count >= 2 else {
                return blocked(
                    code: "clock_net_has_insufficient_sinks",
                    message: "Clock net \(net.id) must connect a source and at least one sink.",
                    entity: net.id,
                    actions: ["declare_clock_source_and_sink_pins"]
                )
            }
            let pins = net.pinIDs.compactMap { pinByID[$0] }
            guard pins.count == net.pinIDs.count else {
                return blocked(
                    code: "clock_pin_missing",
                    message: "Clock net \(net.id) refers to a missing pin.",
                    entity: net.id,
                    actions: ["declare_the_referenced_clock_pin"]
                )
            }
            let source = pins.first(where: { $0.direction.lowercased() == "output" }) ?? pins[0]
            let sinks = pins.filter { $0.id != source.id }.sorted { $0.id < $1.id }
            let distances = sinks.map { manhattan(source.x, source.y, $0.x, $0.y) }
            let id = "clock_tree_\(net.id)"
            guard !existingIDs.contains(id) else { continue }
            var parentPinIDs: [String] = [source.id]
            var bufferCellIDs: [String] = []
            var sinkPathLengths: [Int64] = []
            var sinkBufferMasters: [[String]] = []
            var bufferIndex = 0
            for (sinkIndex, sink) in sinks.enumerated() {
                let distance = distances[sinkIndex]
                guard distance > implementationConstraints.clockBufferDistanceThresholdDBU else {
                    parentPinIDs.append(sink.id)
                    sinkPathLengths.append(distance)
                    sinkBufferMasters.append([])
                    continue
                }
                guard let processGeometry else {
                    return blocked(code: "native_cell_source_invalid", message: "Clock buffer insertion requires exact selected process sources.",
                        entity: net.id, actions: ["supply_exact_process_sources"])
                }
                let bufferID = "cts_buf_\(net.id)_\(bufferIndex)"
                let branchNetID = "\(net.id)_branch_\(bufferIndex)"
                let buffer: PhysicalDesignSnapshot.Cell
                let inputPin: PhysicalDesignSnapshot.Pin
                let outputPin: PhysicalDesignSnapshot.Pin
                do {
                    let ports = try processGeometry.bufferPorts(master: implementationConstraints.clockBufferMaster)
                    buffer = try insertedCell(id: bufferID, master: implementationConstraints.clockBufferMaster,
                        near: (midpoint(source.x, sink.x), midpoint(source.y, sink.y)), snapshot: output,
                        geometry: processGeometry, isClockBuffer: true)
                    inputPin = try processGeometry.referencePin(.init(id: "pin_\(bufferID)_\(ports.input)", cellID: bufferID,
                        name: ports.input, netID: net.id), for: buffer)
                    outputPin = try processGeometry.referencePin(.init(id: "pin_\(bufferID)_\(ports.output)", cellID: bufferID,
                        name: ports.output, netID: branchNetID), for: buffer)
                } catch {
                    return blocked(code: "native_cell_source_invalid", message: error.localizedDescription,
                        entity: net.id)
                }
                output.cells.append(buffer)
                output.pins.append(contentsOf: [inputPin, outputPin])
                let inputPinID = inputPin.id, outputPinID = outputPin.id
                if let sinkPinIndex = output.pins.firstIndex(where: { $0.id == sink.id }) {
                    output.pins[sinkPinIndex].netID = branchNetID
                }
                output.nets.append(PhysicalDesignSnapshot.Net(
                    id: branchNetID,
                    pinIDs: [outputPinID, sink.id],
                    isClock: true, routingClass: .regular, defUse: .clock
                ))
                parentPinIDs.append(inputPinID)
                bufferCellIDs.append(bufferID)
                sinkPathLengths.append(
                    manhattan(source.x, source.y, inputPin.x, inputPin.y)
                        + manhattan(outputPin.x, outputPin.y, sink.x, sink.y)
                )
                sinkBufferMasters.append([buffer.master])
                implementationState.clockRouteConstraints.append(PhysicalDesignImplementationState.ClockRouteConstraint(
                    id: "clock_route_\(branchNetID)",
                    netID: branchNetID,
                    layer: horizontalLayer,
                    width: implementationConstraints.routeWidth,
                    spacing: implementationConstraints.routeSpacing,
                    maximumLength: implementationConstraints.clockRouteMaximumLengthDBU
                ))
                bufferIndex += 1
            }
            if let netIndex = output.nets.firstIndex(where: { $0.id == net.id }) {
                output.nets[netIndex].pinIDs = parentPinIDs.sorted()
            }
            let timingEstimate: PhysicalDesignClockTimingEstimate? = nil
            output.clockTrees.append(
                PhysicalDesignSnapshot.ClockTree(
                    id: id,
                    netID: net.id,
                    sourcePinID: source.id,
                    sinkPinIDs: sinks.map(\.id),
                    bufferCellIDs: bufferCellIDs,
                    shortestPathLengthDBU: sinkPathLengths.min() ?? 0,
                    longestPathLengthDBU: sinkPathLengths.max() ?? 0,
                    timingEstimate: timingEstimate
                )
            )
            implementationState.clockRouteConstraints.append(PhysicalDesignImplementationState.ClockRouteConstraint(
                id: "clock_route_\(net.id)",
                netID: net.id,
                layer: horizontalLayer,
                width: implementationConstraints.routeWidth,
                spacing: implementationConstraints.routeSpacing,
                maximumLength: implementationConstraints.clockRouteMaximumLengthDBU
            ))
        }
        let clockBufferIDs = Set(output.clockTrees.flatMap(\.bufferCellIDs))
        let clockBranchNetIDs = Set(output.pins.filter {
            clockBufferIDs.contains($0.cellID ?? "") && $0.direction.lowercased() == "output"
        }.compactMap(\.netID))
        let clockTreeIDs = Set(output.clockTrees.map(\.netID)).union(clockBranchNetIDs)
        for index in implementationState.clockRouteConstraints.indices
            where clockTreeIDs.contains(implementationState.clockRouteConstraints[index].netID) {
            implementationState.clockRouteConstraints[index].layer = horizontalLayer
            implementationState.clockRouteConstraints[index].width = implementationConstraints.routeWidth
            implementationState.clockRouteConstraints[index].spacing = implementationConstraints.routeSpacing
            implementationState.clockRouteConstraints[index].maximumLength = implementationConstraints.clockRouteMaximumLengthDBU
        }
        var clockRouteGeometries = output.routes
            .filter { !clockTreeIDs.contains($0.netID) }
            .flatMap { route in
                route.segments.map {
                    (netID: route.netID, layer: $0.layer, geometry: segmentGeometry($0, width: implementationConstraints.routeWidth))
                }
            }
        var materializedClockRoutes: [PhysicalDesignSnapshot.Route] = []
        var materializedClockVias: [PhysicalDesignSnapshot.Via] = []
        let insertedCells = output.cells != input.cells
        if insertedCells {
            invalidateCellGeometryProofs(in: &implementationState)
            clockRouteGeometries.removeAll()
            output.metadata["routingStatus"] = "requires_routing"
        }
        for tree in output.clockTrees {
            let materialization: ClockRouteMaterialization
            do {
                guard let value = try materializeClockTree(
                    tree, snapshot: output, core: core, configuration: configuration,
                    horizontalLayer: horizontalLayer, verticalLayer: verticalLayer,
                    existingGeometries: &clockRouteGeometries, processGeometry: processGeometry
                ) else {
                    return blocked(
                        code: "cts_route_materialization_failed",
                        message: "Clock tree \(tree.id) could not be materialized within the core, blockages and route spacing constraints.",
                        entity: tree.id
                    )
                }
                materialization = value
            } catch {
                if case .processVia(let message) = error {
                    return blocked(code: "native_via_source_invalid", message: message)
                }
                return blocked(
                    code: "cts_route_track_grid_conflict",
                    message: "Clock tree \(tree.id) requires off-grid access that is not implemented by native CTS.",
                    entity: tree.id
                )
            }
            materializedClockRoutes.append(contentsOf: materialization.routes)
            materializedClockVias.append(contentsOf: materialization.vias)
        }
        output.routes = (insertedCells ? [] : output.routes.filter { !clockTreeIDs.contains($0.netID) }) + materializedClockRoutes
        output.vias = (insertedCells ? [] : output.vias.filter { !clockTreeIDs.contains($0.netID) }) + materializedClockVias
        if timingModel == nil {
            for index in output.clockTrees.indices {
                output.clockTrees[index].timingEstimate = nil
            }
        }
        output.implementationState = implementationState
        output.metadata["clockTreeStatus"] = "constructed"
        let timingClaim: PhysicalDesignClaimStatus = .blocked
        output.metadata["clockTimingStatus"] = "blocked_missing_characterization"
        timingDiagnostics.append(diagnostic(severity: .warning, code: "cts_timing_characterization_missing",
            message: "Geometry smoke CTS carries no characterized timing or production qualification."))
        return completed(
            output,
            diagnostics: timingDiagnostics,
            metrics: metrics(for: output) + [
                PhysicalDesignMetric(name: "clockTreeCount", value: Double(output.clockTrees.count), unit: "trees")
            ],
            claims: PhysicalDesignCapabilityClaims(
                geometry: .verified,
                timing: timingClaim,
                production: .blocked
            )
        )
    }

    private struct ClockRouteMaterialization: Sendable {
        var routes: [PhysicalDesignSnapshot.Route]
        var vias: [PhysicalDesignSnapshot.Via]
    }

    private enum ClockRouteGridError: Error {
        case offGrid
        case processVia(String)
    }

    // FIXME(INCOMPLETE_IMPLEMENTATION): Native CTS API/CLI routes enforce grids and exact fixed source transitions but lack width-aware pin access, obstruction/cut/enclosure DRC and complete corner/load/slew closure. Those contracts must be established before production completion.
    private func materializeClockTree(
        _ tree: PhysicalDesignSnapshot.ClockTree,
        snapshot: PhysicalDesignSnapshot,
        core: PhysicalDesignSnapshot.Rect,
        configuration: PhysicalDesignConfiguration,
        horizontalLayer: Int,
        verticalLayer: Int,
        existingGeometries: inout [(netID: String, layer: Int, geometry: PhysicalDesignSnapshot.Rect)],
        processGeometry: PhysicalDesignProcessGeometry?
    ) throws(ClockRouteGridError) -> ClockRouteMaterialization? {
        let pinByID = Dictionary(uniqueKeysWithValues: snapshot.pins.map { ($0.id, $0) })
        guard pinByID[tree.sourcePinID] != nil else { return nil }
        var endpoints: [(netID: String, sourcePinID: String, sinkPinID: String)] = []
        if let net = snapshot.nets.first(where: { $0.id == tree.netID }) {
            endpoints.append(contentsOf: net.pinIDs.filter { $0 != tree.sourcePinID }.map { (netID: tree.netID, sourcePinID: tree.sourcePinID, sinkPinID: $0) })
        }
        for bufferCellID in tree.bufferCellIDs {
            let outputs = snapshot.pins.filter { $0.cellID == bufferCellID && $0.direction.lowercased() == "output" }
            guard outputs.count == 1, let outputPinID = outputs.first?.id else { return nil }
            guard let branchNet = snapshot.nets.first(where: { $0.pinIDs.contains(outputPinID) }) else { return nil }
            endpoints.append(contentsOf: branchNet.pinIDs.filter { $0 != outputPinID }.map { (netID: branchNet.id, sourcePinID: outputPinID, sinkPinID: $0) })
        }
        guard !endpoints.isEmpty else { return nil }

        var routes: [PhysicalDesignSnapshot.Route] = []
        var vias: [PhysicalDesignSnapshot.Via] = []
        let cellByID = Dictionary(uniqueKeysWithValues: snapshot.cells.map { ($0.id, $0) })
        for (ordinal, endpoint) in endpoints.enumerated() {
            guard let endpointSourcePin = pinByID[endpoint.sourcePinID] else { return nil }
            guard let sinkPin = pinByID[endpoint.sinkPinID] else { return nil }
            let endpointSource = pinLocation(endpointSourcePin, cells: cellByID)
            let target = pinLocation(sinkPin, cells: cellByID)
            guard endpointSource != target else { return nil }
            guard let path = try clockPath(
                from: endpointSource,
                to: target,
                netID: endpoint.netID,
                routeID: "clock_route_\(endpoint.netID)_\(ordinal)",
                horizontalLayer: horizontalLayer,
                verticalLayer: verticalLayer,
                core: core,
                blockages: snapshot.blockages,
                configuration: configuration,
                tracks: snapshot.implementationState?.tracks ?? [],
                clockFamilyID: tree.netID,
                existingGeometries: &existingGeometries, processGeometry: processGeometry,
                sourceLayer: endpointSourcePin.accessLayer, targetLayer: sinkPin.accessLayer
            ) else {
                return nil
            }
            routes.append(path.route)
            appendUniqueVias(path.vias, to: &vias)
        }
        return ClockRouteMaterialization(routes: routes, vias: vias)
    }

    private struct ClockPath {
        var route: PhysicalDesignSnapshot.Route
        var vias: [PhysicalDesignSnapshot.Via]
    }

    private func clockPath(
        from source: (x: Int64, y: Int64),
        to target: (x: Int64, y: Int64),
        netID: String,
        routeID: String,
        horizontalLayer: Int,
        verticalLayer: Int,
        core: PhysicalDesignSnapshot.Rect,
        blockages: [PhysicalDesignSnapshot.Rect],
        configuration: PhysicalDesignConfiguration,
        tracks: [PhysicalDesignImplementationState.Track],
        clockFamilyID: String,
        existingGeometries: inout [(netID: String, layer: Int, geometry: PhysicalDesignSnapshot.Rect)],
        processGeometry: PhysicalDesignProcessGeometry?,
        sourceLayer: Int?,
        targetLayer: Int?
    ) throws(ClockRouteGridError) -> ClockPath? {
        let implementationConstraints = configuration.implementationConstraints ?? .default
        var segments: [PhysicalDesignSnapshot.RouteSegment] = []
        var geometries: [(layer: Int, geometry: PhysicalDesignSnapshot.Rect)] = []
        if source.x != target.x {
            let segment = PhysicalDesignSnapshot.RouteSegment(
                id: "\(routeID)_h",
                layer: horizontalLayer,
                x1: source.x,
                y1: source.y,
                x2: target.x,
                y2: source.y
            )
            geometries.append((horizontalLayer, segmentGeometry(segment, width: implementationConstraints.routeWidth)))
            segments.append(segment)
        }
        if source.y != target.y {
            let segment = PhysicalDesignSnapshot.RouteSegment(
                id: "\(routeID)_v",
                layer: verticalLayer,
                x1: target.x,
                y1: source.y,
                x2: target.x,
                y2: target.y
            )
            geometries.append((verticalLayer, segmentGeometry(segment, width: implementationConstraints.routeWidth)))
            segments.append(segment)
        }
        guard !segments.isEmpty else { return nil }
        guard conformsToTracks(segments, tracks: tracks) else { throw .offGrid }
        guard geometries.allSatisfy({ layer, geometry in
            core.contains(geometry)
                && !blockages.contains(where: { $0.intersects(geometry) })
                && !existingGeometries.contains {
                    !isClockFamilyNet($0.netID, familyID: clockFamilyID)
                        && $0.layer == layer
                        && $0.geometry.expanded(by: implementationConstraints.routeSpacing).intersects(geometry)
                }
        }) else { return nil }
        existingGeometries.append(contentsOf: geometries.map { (netID: netID, layer: $0.layer, geometry: $0.geometry) })
        let vias: [PhysicalDesignSnapshot.Via]
        do { vias = try pathVias(id: routeID, netID: netID, segments: segments, sourceLayer: sourceLayer,
            targetLayer: targetLayer, processGeometry: processGeometry, within: core) }
        catch { throw .processVia(error.localizedDescription) }
        return ClockPath(route: PhysicalDesignSnapshot.Route(id: routeID, netID: netID, segments: segments), vias: vias)
    }

    private func isClockFamilyNet(_ netID: String, familyID: String) -> Bool {
        netID == familyID || netID.hasPrefix("\(familyID)_branch_")
    }

    private func routing(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        mode: String,
        onlyNetID: String? = nil,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        guard !input.cells.isEmpty, input.cells.allSatisfy(\.placed) else {
            return blocked(
                code: "placed_cells_missing",
                message: "Routing requires all cells to be legally placed."
            )
        }
        guard let core = input.core else {
            return blocked(
                code: "core_geometry_missing",
                message: "Routing requires a core rectangle to bound generated route geometry.",
                actions: ["provide_core_geometry"]
            )
        }
        guard !input.nets.isEmpty else {
            return blocked(
                code: "routable_nets_missing",
                message: "Routing requires at least one net.",
                actions: ["provide_net_connectivity"]
            )
        }

        if let processGeometry {
            do {
                let router: any PhysicalDesignSourceRouting = PhysicalDesignSourceRouter()
                let result = try router.route(input, configuration: configuration, mode: mode, onlyNetID: onlyNetID, geometry: processGeometry)
                var routed = result.snapshot
                if routed.routes != input.routes || routed.vias != input.vias { invalidateRoutingMeasurements(in: &routed) }
                return completed(routed, metrics: metrics(for: routed) + [
                    .init(name: "routingCandidateChecks", value: Double(result.checks), unit: "checks"),
                    .init(name: "routingStructuralCandidateCeiling", value: Double(result.structuralCeiling), unit: "checks")
                ], note: "Source-bound native routing materialized full-width conductors and exact fixed contacts.")
            } catch is CancellationError {
                return cancelled()
            } catch let error as PhysicalDesignRoutingSourceError {
                return blocked(code: error.code, message: error.message)
            } catch let error as PhysicalDesignSourceRouter.Failure {
                return blocked(code: error.code, message: error.message, actions: error.refusingControl.map { [$0] } ?? [])
            } catch {
                return blocked(code: "routing_source_geometry_invalid", message: error.localizedDescription)
            }
        }
        // FIXME(INCOMPLETE_IMPLEMENTATION): Source-free signal/ECO routing uses single-bend geometry smoke. It does not establish source PORT, obstacle-search or fixed-contact correctness and cannot qualify process or production routing.
        var output = input
        let pinByID = Dictionary(uniqueKeysWithValues: output.pins.map { ($0.id, $0) })
        let cellByID = Dictionary(uniqueKeysWithValues: output.cells.map { ($0.id, $0) })
        let implementationConstraints = configuration.implementationConstraints ?? .default
        let tracks = output.implementationState?.tracks ?? []
        let horizontalLayers = routingLayers(direction: "horizontal", configuration: configuration, tracks: tracks)
        let verticalLayers = routingLayers(direction: "vertical", configuration: configuration, tracks: tracks)
        let powerNetIDs = Set(configuration.powerNetNames)
        let powerNetsWithoutStructures = output.nets
            .filter { powerNetIDs.contains($0.id) }
            .filter { net in
                !output.powerStructures.contains(where: { $0.netID == net.id })
            }
        guard powerNetsWithoutStructures.isEmpty else {
            return blocked(
                code: "power_connectivity_missing",
                message: "Power net(s) must be materialized by power structures before native signal routing can proceed: \(powerNetsWithoutStructures.map(\.id).sorted().joined(separator: ", "))."
            )
        }
        let routableNets = output.nets
            .sorted(by: { $0.id < $1.id })
            .filter { !powerNetIDs.contains($0.id) }
            .filter { onlyNetID == nil || $0.id == onlyNetID }
        let reroutedNetIDs = Set(routableNets.map(\.id))
        var routes: [PhysicalDesignSnapshot.Route] = []
        var warnings: [DesignDiagnostic] = []
        var routeFailures: [DesignDiagnostic] = []
        var skippedNetIDs: [String] = []
        var blockageConflictCount = 0
        var layerDirectionViolations = 0
        var spacingConflicts = 0
        var antennaRiskNetIDs: [String] = []
        var routeGeometries: [(netID: String, layer: Int, geometry: PhysicalDesignSnapshot.Rect)] = []
        routeGeometries = output.routes
            .filter { !reroutedNetIDs.contains($0.netID) }
            .flatMap { route in
                route.segments.map {
                    (
                        netID: route.netID,
                        layer: $0.layer,
                        geometry: segmentGeometry($0, width: implementationConstraints.routeWidth)
                    )
                }
            }
        var generatedVias: [PhysicalDesignSnapshot.Via] = []
        for (netOrdinal, net) in routableNets.enumerated() {
            if Task.isCancelled {
                return cancelled()
            }
            let pins = net.pinIDs.compactMap { pinByID[$0] }
            let locations = pins.map { pinLocation($0, cells: cellByID) }
            guard locations.count == net.pinIDs.count, locations.count >= 2 else {
                warnings.append(diagnostic(
                    severity: .warning,
                    code: "net_not_routable",
                    message: "Net \(net.id) has fewer than two resolvable pins and was not routed.",
                    entity: net.id
                ))
                skippedNetIDs.append(net.id)
                continue
            }
            let source = locations[0]
            var segments: [PhysicalDesignSnapshot.RouteSegment] = []
            var segmentGeometries: [PhysicalDesignSnapshot.Rect] = []
            var netFailed = false
            for (index, location) in locations.dropFirst().enumerated() {
                guard source != location else {
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "net_pins_collocated",
                        message: "Net \(net.id) contains distinct pins at the same physical location and cannot be represented by a native route segment.",
                        entity: net.id
                    ))
                    netFailed = true
                    break
                }
                guard !horizontalLayers.isEmpty, !verticalLayers.isEmpty else {
                    layerDirectionViolations += 1
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "routing_layer_direction_missing",
                        message: "Net \(net.id) cannot be assigned both horizontal and vertical routing layers.",
                        entity: net.id,
                        actions: ["declare_directional_routing_tracks"]
                    ))
                    netFailed = true
                    break
                }
                let horizontalLayer = horizontalLayers[netOrdinal % horizontalLayers.count]
                let verticalLayer = verticalLayers[netOrdinal % verticalLayers.count]
                var pathSegments: [PhysicalDesignSnapshot.RouteSegment] = []
                if source.x != location.x {
                    pathSegments.append(PhysicalDesignSnapshot.RouteSegment(
                        id: "route_\(net.id)_\(index)_h",
                        layer: horizontalLayer,
                        x1: source.x,
                        y1: source.y,
                        x2: location.x,
                        y2: source.y
                    ))
                }
                if source.y != location.y {
                    pathSegments.append(PhysicalDesignSnapshot.RouteSegment(
                        id: "route_\(net.id)_\(index)_v",
                        layer: verticalLayer,
                        x1: location.x,
                        y1: source.y,
                        x2: location.x,
                        y2: location.y
                    ))
                }
                guard !pathSegments.isEmpty else {
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "net_pins_collocated",
                        message: "Net \(net.id) contains distinct pins at the same physical location and cannot be represented by a native route segment.",
                        entity: net.id
                    ))
                    netFailed = true
                    break
                }
                guard conformsToTracks(pathSegments, tracks: tracks) else {
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "routing_track_grid_conflict",
                        message: "Net \(net.id) requires off-grid access that is not implemented by native routing.",
                        entity: net.id
                    ))
                    netFailed = true
                    break
                }
                let geometries = pathSegments.map { segmentGeometry($0, width: implementationConstraints.routeWidth) }
                if geometries.contains(where: { !core.contains($0) }) {
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "routing_core_boundary_conflict",
                        message: "Net \(net.id) would leave the core boundary during native routing.",
                        entity: net.id
                    ))
                    netFailed = true
                    break
                }
                if geometries.contains(where: { geometry in
                    output.blockages.contains { $0.intersects(geometry) }
                }) {
                    blockageConflictCount += 1
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "routing_blockage_conflict",
                        message: "Net \(net.id) intersects a placement or routing blockage.",
                        entity: net.id
                    ))
                    netFailed = true
                    break
                }
                if zip(pathSegments, geometries).contains(where: { segment, geometry in
                    routeGeometries.contains { existing in
                        existing.netID != net.id && existing.layer == segment.layer && existing.geometry.expanded(by: implementationConstraints.routeSpacing).intersects(geometry)
                    }
                }) {
                    spacingConflicts += 1
                    routeFailures.append(diagnostic(
                        severity: .error,
                        code: "routing_spacing_conflict",
                        message: "Net \(net.id) violates the configured route spacing \(implementationConstraints.routeSpacing) against an existing route.",
                        entity: net.id
                    ))
                    netFailed = true
                    break
                }
                segments.append(contentsOf: pathSegments)
                segmentGeometries.append(contentsOf: geometries)
                do {
                    let vias = try pathVias(id: "via_\(net.id)_\(index)", netID: net.id, segments: pathSegments,
                        sourceLayer: pins[0].accessLayer, targetLayer: pins[index + 1].accessLayer,
                        processGeometry: processGeometry, within: core)
                    appendUniqueVias(vias, to: &generatedVias)
                } catch { return blocked(code: "native_via_source_invalid", message: error.localizedDescription) }
            }
            if netFailed {
                skippedNetIDs.append(net.id)
                continue
            }
            routes.append(PhysicalDesignSnapshot.Route(id: "route_\(net.id)", netID: net.id, segments: segments))
            routeGeometries.append(contentsOf: zip(segments, segmentGeometries).map { (netID: net.id, layer: $0.0.layer, geometry: $0.1) })
            if let ratio = net.antennaRatio, ratio > (net.maximumAntennaRatio ?? configuration.maximumAntennaRatio) {
                antennaRiskNetIDs.append(net.id)
                warnings.append(diagnostic(
                    severity: .warning,
                    code: "routing_antenna_risk",
                    message: "Net \(net.id) antenna ratio \(ratio) exceeds its limit \(net.maximumAntennaRatio ?? configuration.maximumAntennaRatio) after routing.",
                    entity: net.id
                ))
            }
        }
        if !routeFailures.isEmpty {
            return Outcome(
                snapshot: nil,
                status: .blocked,
                diagnostics: routeFailures + warnings
            )
        }
        guard skippedNetIDs.isEmpty else {
            let skipped = skippedNetIDs.sorted().joined(separator: ", ")
            return Outcome(
                snapshot: nil,
                status: .blocked,
                diagnostics: warnings + [diagnostic(
                    severity: .error,
                    code: "routing_incomplete",
                    message: "Routing could not establish connectivity for net(s): \(skipped).",
                    entity: skipped
                )]
            )
        }
        guard !routes.isEmpty else {
            if routableNets.isEmpty {
                var implementationState = output.implementationState ?? PhysicalDesignImplementationState()
                implementationState.routingEvidence = PhysicalDesignImplementationState.RoutingEvidence(
                    mode: mode,
                    routedNetCount: 0,
                    skippedNetIDs: [],
                    viaCount: 0
                )
                output.implementationState = implementationState
                output.metadata["routingStatus"] = mode
                return completed(
                    output,
                    metrics: metrics(for: output),
                    note: "Native \(mode) routing found no signal nets; declared power nets are represented by verified power structures."
                )
            }
            return blocked(
                code: "no_net_could_be_routed",
                message: "No net had sufficient connectivity for native routing."
            )
        }
        let remainingVias = output.vias.filter { !reroutedNetIDs.contains($0.netID) }
        let minimumViaSpacing = (configuration.repairConstraints ?? .default).minimumViaSpacing
        let allVias = remainingVias + generatedVias
        if allVias.indices.contains(where: { leftIndex in
            allVias.indices.contains(where: { rightIndex in
                rightIndex > leftIndex
                    && manhattan(allVias[leftIndex].x, allVias[leftIndex].y, allVias[rightIndex].x, allVias[rightIndex].y) < minimumViaSpacing
            })
        }) {
            return blocked(
                code: "routing_via_spacing_conflict",
                message: "Native routing generated vias that violate the configured minimum via spacing \(minimumViaSpacing)."
            )
        }
        output.vias = allVias
        output.routes = output.routes.filter { !reroutedNetIDs.contains($0.netID) } + routes
        if output.routes != input.routes || output.vias != input.vias { invalidateRoutingMeasurements(in: &output) }
        var implementationState = output.implementationState ?? PhysicalDesignImplementationState()
        implementationState.routingEvidence = PhysicalDesignImplementationState.RoutingEvidence(
            mode: mode,
            routedNetCount: routes.count,
            skippedNetIDs: skippedNetIDs.sorted(),
            blockageConflictCount: blockageConflictCount,
            layerDirectionViolations: layerDirectionViolations,
            spacingConflicts: spacingConflicts,
            antennaRiskNetIDs: antennaRiskNetIDs.sorted(),
            viaCount: generatedVias.count
        )
        output.implementationState = implementationState
        output.metadata["routingStatus"] = mode
        let warningsMessage = warnings.isEmpty ? "" : " Some nets were skipped with warnings."
        return completed(
            output,
            diagnostics: warnings,
            metrics: metrics(for: output) + [
                PhysicalDesignMetric(name: "routedNetCount", value: Double(routes.count), unit: "nets"),
                PhysicalDesignMetric(name: "routingWarnings", value: Double(warnings.count), unit: "findings")
            ],
            note: "Native \(mode) routing completed.\(warningsMessage)"
        )
    }

    private func conformsToTracks(
        _ segments: [PhysicalDesignSnapshot.RouteSegment],
        tracks: [PhysicalDesignImplementationState.Track]
    ) -> Bool {
        // FIXME(INCOMPLETE_IMPLEMENTATION): Signal/ECO routing and CTS with no tracks use geometry smoke without grid evidence. Production grid correctness requires retained process tracks and must remain blocked on this path.
        if tracks.isEmpty { return true }
        return segments.allSatisfy { segment in
            let horizontal = segment.y1 == segment.y2
            let coordinate = horizontal ? segment.y1 : segment.x1
            return tracks.contains { track in
                guard track.layer == segment.layer, track.direction.lowercased() == (horizontal ? "horizontal" : "vertical") else { return false }
                let (offset, overflow) = coordinate.subtractingReportingOverflow(track.origin)
                return !overflow && offset >= 0 && offset % track.spacing == 0 && offset / track.spacing < track.count
            }
        }
    }

    private func routingLayers(
        direction: String,
        configuration: PhysicalDesignConfiguration,
        tracks: [PhysicalDesignImplementationState.Track]
    ) -> [Int] {
        if !tracks.isEmpty {
            return Set(tracks.filter {
                $0.direction.lowercased() == direction
                    && configuration.preferredRoutingLayers.contains($0.layer)
                    && $0.layer <= configuration.maximumRoutingLayer
            }.map(\.layer)).sorted()
        }
        // FIXME(INCOMPLETE_IMPLEMENTATION): Signal/ECO routing and CTS without explicit tracks use synthetic odd/even directions for geometry smoke only. Production requires retained process tracks; this branch must never qualify a process routing claim.
        return configuration.preferredRoutingLayers.filter { layer in
            direction == "horizontal" ? !layer.isMultiple(of: 2) : layer.isMultiple(of: 2)
        }
    }

    private func segmentGeometry(
        _ segment: PhysicalDesignSnapshot.RouteSegment,
        width: Int64
    ) -> PhysicalDesignSnapshot.Rect {
        let halfWidth = max(1, width / 2)
        if segment.y1 == segment.y2 {
            let minimumX = min(segment.x1, segment.x2)
            return PhysicalDesignSnapshot.Rect(
                x: minimumX,
                y: saturatedSubtract(segment.y1, halfWidth),
                width: max(1, absoluteDifference(segment.x2, segment.x1)),
                height: max(1, width)
            )
        }
        let minimumY = min(segment.y1, segment.y2)
        return PhysicalDesignSnapshot.Rect(
            x: saturatedSubtract(segment.x1, halfWidth),
            y: minimumY,
            width: max(1, width),
            height: max(1, absoluteDifference(segment.y2, segment.y1))
        )
    }

    private func eco(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        stage: PhysicalDesignStage,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        var output = input
        switch configuration.ecoAction {
        // FIXME(INCOMPLETE_IMPLEMENTATION): Native timingECO/drcRepair master replacement verifies physical ports and placement only. Logical equivalence and characterized timing must be established before production ECO completion.
        case .resizeCell:
            guard let target = configuration.ecoTargetCellID,
                  let index = output.cells.firstIndex(where: { $0.id == target }) else {
                return blocked(
                    code: "eco_target_cell_missing",
                    message: "ECO resize requires an existing target cell.",
                    actions: ["set_eco_target_cell_id"]
                )
            }
            guard !output.cells[index].locked else {
                return blocked(
                    code: "eco_locked_cell",
                    message: "ECO resize cannot mutate locked cell \(target).",
                    entity: target
                )
            }
            guard let processGeometry else {
                return blocked(code: "eco_replacement_sources_missing", message: "Master replacement requires exact selected process sources.",
                    entity: target, actions: ["supply_exact_process_sources"])
            }
            guard let name = configuration.ecoReplacementMaster else {
                return blocked(code: "eco_replacement_master_missing", message: "Master replacement requires an explicit replacement master.",
                    entity: target, actions: ["set_eco_replacement_master"])
            }
            let previous = output.cells[index]
            do {
                let original = try processGeometry.requireMaster(previous.master)
                let replacement = try processGeometry.requireMaster(name)
                guard Set(original.pins.keys) == Set(replacement.pins.keys), original.pins.allSatisfy({ name, pin in
                    pin.definition.direction == replacement.pins[name]?.definition.direction
                        && pin.definition.use == replacement.pins[name]?.definition.use
                }) else {
                    throw PhysicalDesignTechnologyError.invalid("Replacement master \(name) must retain the complete physical port names, directions and uses of \(previous.master).")
                }
                if name != previous.master {
                    let size = try processGeometry.dimensions(master: name, orientation: previous.orientation)
                    output.cells[index].master = name
                    output.cells[index].width = size.width
                    output.cells[index].height = size.height
                    for pinIndex in output.pins.indices where output.pins[pinIndex].cellID == target {
                        output.pins[pinIndex] = try processGeometry.referencePin(output.pins[pinIndex], for: output.cells[index])
                    }
                }
            } catch {
                return blocked(code: "eco_replacement_invalid", message: error.localizedDescription,
                    entity: target)
            }
            if let violation = placedCellViolation(output.cells[index], in: output, excluding: target) {
                return blocked(
                    code: "eco_resize_illegal",
                    message: violation,
                    entity: target
                )
            }
            if previous != output.cells[index] {
                if let failure = specialCellMutationFailure(input, configuration: configuration, processGeometry: processGeometry) { return failure }
                invalidateCellGeometryDependents(in: &output)
            }
        case .moveCell:
            guard let target = configuration.ecoTargetCellID,
                  let index = output.cells.firstIndex(where: { $0.id == target }) else {
                return blocked(
                    code: "eco_target_cell_missing",
                    message: "ECO move requires an existing target cell.",
                    actions: ["set_eco_target_cell_id"]
                )
            }
            guard let core = output.core else {
                return blocked(code: "core_geometry_missing", message: "ECO move requires a core rectangle.", actions: ["provide_core_geometry"])
            }
            guard !output.cells[index].locked else {
                return blocked(
                    code: "eco_locked_cell",
                    message: "ECO move cannot mutate locked cell \(target).",
                    entity: target
                )
            }
            let cell = output.cells[index]
            let (movedX, xOverflow) = cell.x.addingReportingOverflow(configuration.ecoDeltaX)
            let (movedY, yOverflow) = cell.y.addingReportingOverflow(configuration.ecoDeltaY)
            guard !xOverflow, !yOverflow else {
                return blocked(
                    code: "eco_move_overflow",
                    message: "ECO move would overflow the target cell coordinates.",
                    entity: target
                )
            }
            let moved = PhysicalDesignSnapshot.Rect(
                x: movedX,
                y: movedY,
                width: cell.width,
                height: cell.height
            )
            guard core.contains(moved) else {
                return blocked(
                    code: "eco_move_outside_core",
                    message: "ECO move would place \(target) at \(movedX),\(movedY), outside the core \(core.x),\(core.y) to \(core.maxX),\(core.maxY).",
                    entity: target
                )
            }
            output.cells[index].x = moved.x
            output.cells[index].y = moved.y
            output.cells[index].placed = true
            if let violation = placedCellViolation(output.cells[index], in: output, excluding: target) {
                return blocked(
                    code: "eco_move_illegal",
                    message: violation,
                    entity: target
                )
            }
            let indices = output.pins.indices.filter { output.pins[$0].cellID == cell.id }
            if let failure = relocatePins(from: cell, to: output.cells[index], indices: indices, in: &output) {
                return Outcome(snapshot: nil, status: .blocked, diagnostics: [failure])
            }
            if cell != output.cells[index] {
                if let failure = specialCellMutationFailure(input, configuration: configuration, processGeometry: processGeometry) { return failure }
                invalidateCellGeometryDependents(in: &output)
            }
        // FIXME(INCOMPLETE_IMPLEMENTATION): Native ECO buffer insertion creates an exact physical connectivity candidate only. Functional equivalence and characterized timing must be established before production ECO completion.
        case .bufferInsertion:
            guard let netID = configuration.ecoTargetNetID,
                  let netIndex = output.nets.firstIndex(where: { $0.id == netID }) else {
                return blocked(code: "eco_target_net_missing", message: "Buffer insertion requires an existing target net.", actions: ["set_eco_target_net_id"])
            }
            // FIXME(INCOMPLETE_IMPLEMENTATION): Native buffer insertion has no special-net split ownership contract. API/CLI must reject it until original container, optional USE and source role semantics are preserved across both resulting nets.
            guard output.nets[netIndex].routingClass != .special else {
                return blocked(code: "eco_special_topology_unsupported", message: "Finite special repair retains original net identity and does not split its topology.",
                    entity: netID)
            }
            guard let master = configuration.ecoBufferMaster else {
                return blocked(code: "native_cell_source_invalid", message: "ECO buffer insertion requires an explicit buffer master.",
                    entity: netID, actions: ["set_eco_buffer_master"])
            }
            guard let processGeometry else {
                return blocked(code: "native_cell_source_invalid", message: "ECO buffer insertion requires exact process sources.",
                    entity: netID, actions: ["supply_exact_process_sources"])
            }
            let ports: (input: String, output: String)
            do { ports = try processGeometry.bufferPorts(master: master) }
            catch { return blocked(code: "native_cell_source_invalid", message: error.localizedDescription) }
            let bufferID = "eco_buf_\(netID)"
            let branchNetID = "\(netID)_eco_branch"
            let inputPinID = "pin_\(bufferID)_\(ports.input)"
            let outputPinID = "pin_\(bufferID)_\(ports.output)"
            let originalNet = output.nets[netIndex]
            let pinByID = Dictionary(uniqueKeysWithValues: output.pins.map { ($0.id, $0) })
            let drivers = originalNet.pinIDs.filter { pinByID[$0]?.direction.lowercased() == "output" }
            guard !originalNet.isClock, drivers.count == 1, let sourcePinID = drivers.first,
                  let source = pinByID[sourcePinID] else {
                return blocked(code: "eco_buffer_source_unsupported", message: "ECO buffering requires one declared output driver on a non-clock net.",
                    entity: netID)
            }
            if let existing = output.cells.first(where: { $0.id == bufferID }) {
                guard existing.master == master, let branch = output.nets.first(where: { $0.id == branchNetID }),
                      originalNet.pinIDs == [sourcePinID, inputPinID], branch.pinIDs.first == outputPinID, branch.pinIDs.count >= 2,
                      pinByID[inputPinID]?.cellID == bufferID && pinByID[outputPinID]?.cellID == bufferID,
                      pinByID[inputPinID]?.name == ports.input && pinByID[inputPinID]?.direction.lowercased() == "input" && pinByID[inputPinID]?.netID == netID,
                      pinByID[outputPinID]?.name == ports.output && pinByID[outputPinID]?.direction.lowercased() == "output" && pinByID[outputPinID]?.netID == branchNetID,
                      branch.pinIDs.dropFirst().allSatisfy({ pinByID[$0]?.cellID != bufferID && pinByID[$0]?.direction.lowercased() == "input" }) else {
                    return blocked(code: "eco_buffer_existing_incomplete", message: "Existing ECO buffer identity or split-net connectivity is incomplete.",
                        entity: netID)
                }
                return completed(output, metrics: metrics(for: output),
                    note: "The exact selected ECO buffer and split-net geometry already exist; routing and closure are separate stages.")
            }
            let sinkPinIDs = originalNet.pinIDs.filter { $0 != sourcePinID }
            guard !sinkPinIDs.isEmpty, sinkPinIDs.allSatisfy({ pinByID[$0]?.direction.lowercased() == "input" }),
                  !output.nets.contains(where: { $0.id == branchNetID }) else {
                return blocked(code: "eco_buffer_connectivity_unsupported", message: "ECO buffer insertion requires input sinks and an unused branch identity.",
                    entity: netID)
            }
            do {
                let buffer = try insertedCell(id: bufferID, master: master, near: (source.x, source.y), snapshot: output, geometry: processGeometry)
                let inputPin = try processGeometry.referencePin(.init(id: inputPinID, cellID: bufferID, name: ports.input, netID: netID), for: buffer)
                let outputPin = try processGeometry.referencePin(.init(id: outputPinID, cellID: bufferID, name: ports.output, netID: branchNetID), for: buffer)
                if let failure = specialCellMutationFailure(input, configuration: configuration, processGeometry: processGeometry) { return failure }
                invalidateCellGeometryDependents(in: &output)
                output.cells.append(buffer)
                output.pins.append(contentsOf: [inputPin, outputPin])
            } catch {
                return blocked(code: "native_cell_source_invalid", message: error.localizedDescription,
                    entity: netID)
            }
            let sinks = Set(sinkPinIDs)
            for index in output.pins.indices where sinks.contains(output.pins[index].id) { output.pins[index].netID = branchNetID }
            output.nets[netIndex].pinIDs = [sourcePinID, inputPinID]
            output.nets.append(.init(id: branchNetID, pinIDs: [outputPinID] + sinkPinIDs, isClock: false,
                antennaRatio: originalNet.antennaRatio, maximumAntennaRatio: originalNet.maximumAntennaRatio))
        case .rerouteNet:
            guard let netID = configuration.ecoTargetNetID,
                  output.nets.contains(where: { $0.id == netID }) else {
                return blocked(code: "eco_target_net_missing", message: "Reroute requires an existing target net.", actions: ["set_eco_target_net_id"])
            }
            let routingOutcome = routing(output, configuration: configuration, mode: "eco", onlyNetID: netID, processGeometry: processGeometry)
            guard let routed = routingOutcome.snapshot else { return routingOutcome }
            output = routed
        case .addBlockage:
            guard let core = output.core else {
                return blocked(code: "core_geometry_missing", message: "ECO blockage insertion requires a core rectangle.", actions: ["provide_core_geometry"])
            }
            guard let geometry = configuration.ecoBlockage else {
                return blocked(code: "eco_blockage_region_missing", message: "ECO blockage insertion requires an explicit region.", actions: ["set_eco_blockage"])
            }
            guard core.contains(geometry) else {
                return blocked(code: "eco_blockage_core_conflict", message: "The complete ECO blockage must fit inside its core.")
            }
            guard !output.cells.contains(where: { cell in
                cell.placed && PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height).intersects(geometry)
            }) else {
                return blocked(
                    code: "eco_blockage_cell_conflict",
                    message: "The requested ECO blockage intersects a placed cell."
                )
            }
            output.blockages.append(geometry)
        }
        do {
            try PhysicalDesignSourceRouter.validateRetainedBlockages(output, configuration: configuration, geometry: processGeometry)
        } catch is CancellationError {
            return cancelled()
        } catch let error as PhysicalDesignSourceRouter.Failure {
            return blocked(code: error.code, message: error.message, actions: error.refusingControl.map { [$0] } ?? [])
        } catch {
            return blocked(code: "eco_blockage_geometry_invalid", message: error.localizedDescription)
        }
        if output.blockages != input.blockages {
            invalidateRoutingMeasurements(in: &output)
            output.implementationState?.routingEvidence = nil
            output.implementationState?.placementProof = nil
            output.metadata["routingStatus"] = "invalidated_by_blockage_constraints"
        }
        if let verificationDiagnostic = verifyAndRecordRepair(
            input: input,
            output: &output,
            configuration: configuration,
            stage: stage.rawValue,
            strategy: configuration.ecoAction.rawValue,
            targetIDs: [configuration.ecoTargetCellID, configuration.ecoTargetNetID].compactMap { $0 },
            details: ["rechecked_native_geometry_and_connectivity"]
        ) {
            return Outcome(
                snapshot: nil,
                status: .blocked,
                diagnostics: [verificationDiagnostic]
            )
        }
        output.metadata[stage == .drcRepair ? "drcRepairStatus" : "timingECOStatus"] = "applied"
        return completed(
            output,
            metrics: metrics(for: output)
        )
    }

    private func fillInsertion(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        do { return try fillInsertionPrepared(input, configuration: configuration, processGeometry: processGeometry) }
        catch is CancellationError { return cancelled() }
        catch { return blocked(code: "fill_geometry_admission_failed", message: error.localizedDescription) }
    }

    private func fillInsertionPrepared(_ input: PhysicalDesignSnapshot, configuration: PhysicalDesignConfiguration,
        processGeometry: PhysicalDesignProcessGeometry?) throws -> Outcome {
        guard let core = input.core else {
            return blocked(code: "core_geometry_missing", message: "Fill insertion requires a core rectangle.", actions: ["provide_core_geometry"])
        }
        var output = input
        let repairConstraints = configuration.repairConstraints ?? .default
        var admission = try PhysicalDesignFillAdmission(snapshot: input, configuration: configuration, geometry: processGeometry)
        guard output.fills.isEmpty else {
            var valid = true
            for index in output.fills.indices {
                if try !admission.accepts(output.fills[index], existing: output.fills.enumerated().filter { $0.offset != index }.map(\.element)) { valid = false; break }
            }
            guard valid else {
                return blocked(
                    code: "existing_fill_invalid",
                    message: "Existing fill geometry violates native density, spacing or exclusion checks."
                )
            }
            return completed(
                output,
                metrics: metrics(for: output),
                note: "Existing fill geometry already satisfies native checks; no new fill was inserted."
            )
        }
        let stepSum = configuration.fillWindowSize.addingReportingOverflow(max(configuration.fillSpacing, repairConstraints.minimumFillSpacing))
        let step = stepSum.partialValue
        guard !stepSum.overflow, step > 0 else {
            return blocked(code: "invalid_fill_grid", message: "Fill grid step must be positive.")
        }
        let fillWidth = max(configuration.siteWidth, configuration.fillWindowSize / 4)
        let fillHeight = max(configuration.rowHeight, configuration.fillWindowSize / 4)
        var id = 0
        let fillOffset = max(configuration.fillSpacing, repairConstraints.minimumFillSpacing)
        let (initialY, initialYOverflow) = core.y.addingReportingOverflow(fillOffset)
        guard !initialYOverflow else {
            return blocked(code: "fill_geometry_overflow", message: "Fill insertion cannot establish a safe starting coordinate within the core.")
        }
        var y = initialY
        while true {
            if Task.isCancelled {
                return cancelled()
            }
            let (yEnd, yEndOverflow) = y.addingReportingOverflow(fillHeight)
            guard !yEndOverflow, yEnd <= core.maxY else { break }
            let (initialX, initialXOverflow) = core.x.addingReportingOverflow(fillOffset)
            guard !initialXOverflow else {
                return blocked(code: "fill_geometry_overflow", message: "Fill insertion cannot establish a safe starting coordinate within the core.")
            }
            var x = initialX
            while true {
                if Task.isCancelled {
                    return cancelled()
                }
                let (xEnd, xEndOverflow) = x.addingReportingOverflow(fillWidth)
                guard !xEndOverflow, xEnd <= core.maxX else { break }
                let geometry = PhysicalDesignSnapshot.Rect(x: x, y: y, width: fillWidth, height: fillHeight)
                let fill = PhysicalDesignSnapshot.Fill(id: "fill_\(id)", layer: configuration.preferredRoutingLayers[0], geometry: geometry)
                if try admission.accepts(fill, existing: output.fills) {
                output.fills.append(
                    PhysicalDesignSnapshot.Fill(
                        id: "fill_\(id)",
                        layer: configuration.preferredRoutingLayers[0],
                        geometry: geometry
                    )
                )
                id += 1
                }
                let (nextX, nextXOverflow) = x.addingReportingOverflow(step)
                guard !nextXOverflow else { break }
                x = nextX
            }
            let (nextY, nextYOverflow) = y.addingReportingOverflow(step)
            guard !nextYOverflow else { break }
            y = nextY
        }
        guard !output.fills.isEmpty else {
            return blocked(code: "fill_area_unavailable", message: "Core \(core.width) x \(core.height) admits no fill of \(fillWidth) x \(fillHeight) at offset \(fillOffset).")
        }
        invalidateRoutingMeasurements(in: &output)
        if let verificationDiagnostic = verifyAndRecordRepair(
            input: input,
            output: &output,
            configuration: configuration,
            stage: PhysicalDesignStage.fillInsertion.rawValue,
            strategy: "windowed_fill",
            targetIDs: output.fills.map(\.id),
            details: ["rechecked_fill_density_spacing_and_blockages"]
        ) {
            return Outcome(snapshot: nil, status: .blocked, diagnostics: [verificationDiagnostic])
        }
        output.metadata["fillStatus"] = "inserted"
        return completed(output, metrics: metrics(for: output) + [.init(name: "fillGeometryChecks", value: Double(admission.checks), unit: "checks")])
    }

    private func redundantViaInsertion(
        _ input: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        processGeometry: PhysicalDesignProcessGeometry?
    ) -> Outcome {
        guard !input.vias.isEmpty else {
            return blocked(code: "vias_missing", message: "Redundant-via insertion requires existing vias.")
        }
        guard let processGeometry else {
            // FIXME(INCOMPLETE_IMPLEMENTATION): Unresolved smoke contact origins do not own metal
            // footprints. Redundancy cannot succeed until both source metal connections are proven.
            return blocked(code: "redundant_via_sources_required", message: "Redundant contacts require exact fixed process geometry.", actions: ["supply_exact_process_sources"])
        }
        var output = input
        var checks = 0
        guard let core = output.core else {
            return blocked(code: "core_geometry_missing", message: "Redundant-via insertion requires a core rectangle.", actions: ["provide_core_geometry"])
        }
        let repairConstraints = configuration.repairConstraints ?? .default
        guard viaViolationCount(output, minimumSpacing: repairConstraints.minimumViaSpacing) == 0 else {
            return blocked(
                code: "existing_via_spacing_invalid",
                message: "Existing via geometry already violates the native minimum spacing \(repairConstraints.minimumViaSpacing)."
            )
        }
        let existingIDs = Set(output.vias.map(\.id))
        let candidates = output.vias.filter {
            !$0.isRedundant
                && core.containsPoint(x: $0.x, y: $0.y)
                && $0.lowerLayer <= configuration.maximumRoutingLayer
                && $0.upperLayer <= configuration.maximumRoutingLayer
                && viaHasRouteConnection($0, snapshot: output)
        }
        var inserted = 0
        for via in candidates {
            let id = "\(via.id)_redundant"
            guard !existingIDs.contains(id) else { continue }
            let offsets: [(Int64, Int64)] = [
                (repairConstraints.minimumViaSpacing, repairConstraints.minimumViaSpacing),
                (repairConstraints.minimumViaSpacing, -repairConstraints.minimumViaSpacing),
                (-repairConstraints.minimumViaSpacing, repairConstraints.minimumViaSpacing),
                (-repairConstraints.minimumViaSpacing, -repairConstraints.minimumViaSpacing)
            ]
            var selectedOffset: (Int64, Int64)?
            do {
            for (deltaX, deltaY) in offsets {
                try Task.checkCancellation()
                let (x, xOverflow) = via.x.addingReportingOverflow(deltaX)
                let (y, yOverflow) = via.y.addingReportingOverflow(deltaY)
                guard !xOverflow, !yOverflow, core.containsPoint(x: x, y: y) else { continue }
                var candidate = via; candidate.x = x; candidate.y = y
                guard try processGeometry.viaFits(candidate, within: core),
                      output.vias.allSatisfy({ manhattan(x, y, $0.x, $0.y) >= repairConstraints.minimumViaSpacing }),
                      try processGeometry.redundantContactConnected(candidate, snapshot: output,
                        checks: &checks, maximumChecks: repairConstraints.maximumGeometryChecks, minimumSpacing: configuration.implementationConstraints?.routeSpacing ?? 0) else { continue }
                var sourceCuts: [LayoutIR.IRBoundary] = []
                for cell in output.cells {
                    for name in try processGeometry.requireMaster(cell.master).pins.keys.sorted() {
                        sourceCuts += try processGeometry.pinShapes(master: cell.master, pin: name, orientation: cell.orientation, x: cell.x, y: cell.y).filter { processGeometry.sourceLayers[$0.layer]?.type == .cut }
                    }
                }
                guard try processGeometry.routingCutsFit(candidate, against: output.vias, sourceCuts: sourceCuts) else { continue }
                selectedOffset = (deltaX, deltaY); break
            }
            } catch is CancellationError { return cancelled() }
            catch { return blocked(code: "redundant_via_geometry_invalid", message: error.localizedDescription) }
            guard let offset = selectedOffset else { continue }
            var candidate = PhysicalDesignSnapshot.Via(
                    id: id,
                    netID: via.netID,
                    x: via.x + offset.0,
                    y: via.y + offset.1,
                    lowerLayer: via.lowerLayer,
                    upperLayer: via.upperLayer,
                    isRedundant: true,
                    master: via.master
                )
            do { candidate = try resolveVia(candidate, processGeometry: processGeometry, within: core) }
            catch { return blocked(code: "native_via_source_invalid", message: error.localizedDescription) }
            output.vias.append(candidate)
            inserted += 1
        }
        guard inserted > 0 else {
            return blocked(
                code: "redundant_via_location_unavailable",
                message: "No legal redundant-via location satisfies the core and minimum via spacing \(repairConstraints.minimumViaSpacing) constraints."
            )
        }
        invalidateRoutingMeasurements(in: &output)
        if let verificationDiagnostic = verifyAndRecordRepair(
            input: input,
            output: &output,
            configuration: configuration,
            stage: PhysicalDesignStage.redundantViaInsertion.rawValue,
            strategy: "spaced_redundant_via",
            targetIDs: output.vias.suffix(inserted).map(\.id),
            details: ["rechecked_via_spacing_and_layer_pairs"]
        ) {
            return Outcome(snapshot: nil, status: .blocked, diagnostics: [verificationDiagnostic])
        }
        output.metadata["redundantViaStatus"] = "inserted"
        return completed(output, metrics: metrics(for: output))
    }

    private func specialCellMutationFailure(_ input: PhysicalDesignSnapshot, configuration: PhysicalDesignConfiguration,
        processGeometry: PhysicalDesignProcessGeometry?) -> Outcome? {
        guard input.nets.contains(where: { $0.routingClass == .special }) else { return nil }
        guard let processGeometry else {
            return blocked(code: "routing_special_sources_required", message: "Special-net cell mutation requires exact selected process sources.", actions: ["supply_exact_process_sources"])
        }
        do {
            try PhysicalDesignSourceRouter.validateSpecialNetMutation(input, selectedNetIDs: Set(input.nets.map(\.id)),
                configuration: configuration, geometry: processGeometry)
            return nil
        } catch is CancellationError {
            return cancelled()
        } catch let error as PhysicalDesignSourceRouter.Failure {
            return blocked(code: error.code, message: error.message, actions: error.refusingControl.map { [$0] } ?? [])
        } catch {
            return blocked(code: "routing_special_geometry_invalid", message: error.localizedDescription)
        }
    }

    private func verifyAndRecordRepair(
        input: PhysicalDesignSnapshot,
        output: inout PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        stage: String,
        strategy: String,
        targetIDs: [String],
        details: [String]
    ) -> DesignDiagnostic? {
        let before = repairViolationCount(
            input,
            configuration: configuration,
            stage: stage
        )
        let after = repairViolationCount(
            output,
            configuration: configuration,
            stage: stage
        )
        let requiresRouting = output.metadata["routingStatus"] == "requires_routing"
        var implementationState = output.implementationState ?? PhysicalDesignImplementationState()
        implementationState.repairProofs.append(
            PhysicalDesignImplementationState.RepairProof(
                stage: stage,
                strategy: strategy,
                targetIDs: uniqueStrings(targetIDs),
                violationsBefore: before,
                violationsAfter: after,
                verified: after == 0 && !requiresRouting,
                details: requiresRouting ? ["rechecked_native_placement_geometry", "candidate_requires_source_routing_reverification"] : details
            )
        )
        output.implementationState = implementationState

        guard configuration.repairConstraints?.requireRepairVerification ?? true else {
            return nil
        }
        guard after == 0 else {
            return diagnostic(
                severity: .error,
                code: "native_repair_verification_failed",
                message: "Native post-repair verification found \(after) remaining violation(s) after \(stage)."
            )
        }
        return nil
    }

    private func repairViolationCount(
        _ snapshot: PhysicalDesignSnapshot,
        configuration: PhysicalDesignConfiguration,
        stage: String
    ) -> Int {
        var count = snapshot.validationDiagnostics().count
        count += commonPhysicalViolationCount(snapshot)
        let repairConstraints = configuration.repairConstraints ?? .default
        switch stage {
        case PhysicalDesignStage.antennaRepair.rawValue:
            count += snapshot.nets.reduce(into: 0) { result, net in
                if let ratio = net.antennaRatio,
                   ratio > (net.maximumAntennaRatio ?? configuration.maximumAntennaRatio) {
                    result += 1
                }
            }
        case PhysicalDesignStage.fillInsertion.rawValue:
            count += fillViolationCount(snapshot, repairConstraints: repairConstraints)
        case PhysicalDesignStage.redundantViaInsertion.rawValue:
            count += viaViolationCount(snapshot, minimumSpacing: repairConstraints.minimumViaSpacing)
        case PhysicalDesignStage.hotspotRepair.rawValue:
            count += snapshot.hotspots.filter { !$0.resolved }.count
        default:
            break
        }
        return count
    }

    private func commonPhysicalViolationCount(_ snapshot: PhysicalDesignSnapshot) -> Int {
        var count = 0
        let placedCells = snapshot.cells.filter(\.placed)
        let geometries = placedCells.map {
            PhysicalDesignSnapshot.Rect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        for leftIndex in geometries.indices {
            for rightIndex in geometries.indices where rightIndex > leftIndex {
                if geometries[leftIndex].intersects(geometries[rightIndex]) {
                    count += 1
                }
            }
        }
        if let core = snapshot.core {
            count += placedCells.reduce(into: 0) { result, cell in
                let geometry = PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
                if !core.contains(geometry) {
                    result += 1
                }
            }
        }
        count += placedCells.reduce(into: 0) { result, cell in
            let geometry = PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
            if snapshot.blockages.contains(where: { $0.intersects(geometry) }) {
                result += 1
            }
        }
        return count
    }

    private func fillViolationCount(
        _ snapshot: PhysicalDesignSnapshot,
        repairConstraints: PhysicalDesignRepairConstraints
    ) -> Int {
        guard let core = snapshot.core else {
            return snapshot.fills.isEmpty ? 0 : 1
        }
        var count = 0
        let fillArea = snapshot.fills.reduce(0.0) { partial, fill in
            partial + Double(fill.geometry.width) * Double(fill.geometry.height)
        }
        let coreArea = Double(core.width) * Double(core.height)
        if coreArea <= 0 || fillArea > coreArea * repairConstraints.maximumFillDensity {
            count += 1
        }
        for fill in snapshot.fills {
            if !core.contains(fill.geometry) {
                count += 1
            }
            if snapshot.cells.contains(where: { cell in
                cell.placed && PhysicalDesignSnapshot.Rect(
                    x: cell.x,
                    y: cell.y,
                    width: cell.width,
                    height: cell.height
                ).intersects(fill.geometry)
            }) {
                count += 1
            }
            if snapshot.blockages.contains(where: { $0.intersects(fill.geometry) }) {
                count += 1
            }
            if snapshot.powerStructures.contains(where: {
                $0.geometry.expanded(by: repairConstraints.minimumFillSpacing).intersects(fill.geometry)
            }) {
                count += 1
            }
        }
        return count
    }

    private func viaViolationCount(
        _ snapshot: PhysicalDesignSnapshot,
        minimumSpacing: Int64
    ) -> Int {
        guard snapshot.vias.count > 1 else {
            return 0
        }
        var count = 0
        for leftIndex in snapshot.vias.indices {
            for rightIndex in snapshot.vias.indices where rightIndex > leftIndex {
                let left = snapshot.vias[leftIndex]
                let right = snapshot.vias[rightIndex]
                if manhattan(left.x, left.y, right.x, right.y) < minimumSpacing {
                    count += 1
                }
            }
        }
        return count
    }

    private func viaHasRouteConnection(
        _ via: PhysicalDesignSnapshot.Via,
        snapshot: PhysicalDesignSnapshot
    ) -> Bool {
        snapshot.routes
            .filter { $0.netID == via.netID }
            .flatMap(\.segments)
            .contains { segment in
                guard segment.layer == via.lowerLayer || segment.layer == via.upperLayer else { return false }
                if segment.y1 == segment.y2 {
                    return via.y == segment.y1 && via.x >= min(segment.x1, segment.x2) && via.x <= max(segment.x1, segment.x2)
                }
                return via.x == segment.x1 && via.y >= min(segment.y1, segment.y2) && via.y <= max(segment.y1, segment.y2)
            }
    }

    private func uniqueStrings(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    private func legalBufferPlacement(
        near point: (x: Int64, y: Int64),
        core: PhysicalDesignSnapshot.Rect,
        rows: [PhysicalDesignSnapshot.Row],
        cells: [PhysicalDesignSnapshot.Cell],
        blockages: [PhysicalDesignSnapshot.Rect],
        width: Int64,
        height: Int64
    ) -> (x: Int64, y: Int64)? {
        guard width > 0, height > 0 else { return nil }
        for row in rows where height == row.height {
            let rowEnd = min(row.originX + row.siteCount * row.siteWidth, core.maxX)
            let maximumX = rowEnd - width
            guard maximumX >= row.originX else { continue }
            let count = (maximumX - row.originX) / row.siteWidth + 1
            let start = (max(row.originX, min(maximumX, point.x)) - row.originX) / row.siteWidth
            // ponytail: bounded linear site scan without a candidate array; add an obstacle index only when measured row budgets require it.
            for offset in 0..<count {
                let x = row.originX + ((start + offset) % count) * row.siteWidth
                let geometry = PhysicalDesignSnapshot.Rect(x: x, y: row.originY, width: width, height: height)
                guard core.contains(geometry), !blockages.contains(where: { $0.intersects(geometry) }),
                      !cells.contains(where: { cell in
                          cell.placed && PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height).intersects(geometry)
                      }) else { continue }
                return (x, row.originY)
            }
        }
        return nil
    }

    private func placedCellViolation(
        _ cell: PhysicalDesignSnapshot.Cell,
        in snapshot: PhysicalDesignSnapshot,
        excluding excludedCellID: String
    ) -> String? {
        guard cell.placed else { return nil }
        let geometry = PhysicalDesignSnapshot.Rect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
        if let core = snapshot.core, !core.contains(geometry) {
            return "Cell \(cell.id) is outside the core rectangle."
        }
        if snapshot.blockages.contains(where: { $0.intersects(geometry) }) {
            return "Cell \(cell.id) intersects a placement blockage."
        }
        if snapshot.cells.contains(where: { other in
            other.id != excludedCellID
                && other.id != cell.id
                && other.placed
                && PhysicalDesignSnapshot.Rect(x: other.x, y: other.y, width: other.width, height: other.height).intersects(geometry)
        }) {
            return "Cell \(cell.id) overlaps another placed cell."
        }
        return nil
    }

    private func padSide(for pin: PhysicalDesignSnapshot.Pin, die: PhysicalDesignSnapshot.Rect) -> String {
        let distances: [(String, Int64)] = [
            ("left", absoluteDifference(pin.x, die.x)),
            ("right", absoluteDifference(die.maxX, pin.x)),
            ("bottom", absoluteDifference(pin.y, die.y)),
            ("top", absoluteDifference(die.maxY, pin.y))
        ]
        return distances.min { lhs, rhs in lhs.1 == rhs.1 ? lhs.0 < rhs.0 : lhs.1 < rhs.1 }?.0 ?? "left"
    }

    private func padGeometry(
        for pin: PhysicalDesignSnapshot.Pin,
        side: String,
        die: PhysicalDesignSnapshot.Rect,
        configuration: PhysicalDesignConfiguration
    ) -> PhysicalDesignSnapshot.Rect {
        let width = min(max(configuration.siteWidth, configuration.rowHeight / 2), die.width)
        let height = min(max(configuration.siteWidth, configuration.rowHeight / 2), die.height)
        let boundedX = max(die.x, min(pin.x, die.maxX - width))
        let boundedY = max(die.y, min(pin.y, die.maxY - height))
        switch side {
        case "right":
            return PhysicalDesignSnapshot.Rect(x: die.maxX - width, y: boundedY, width: width, height: height)
        case "bottom":
            return PhysicalDesignSnapshot.Rect(x: boundedX, y: die.y, width: width, height: height)
        case "top":
            return PhysicalDesignSnapshot.Rect(x: boundedX, y: die.maxY - height, width: width, height: height)
        default:
            return PhysicalDesignSnapshot.Rect(x: die.x, y: boundedY, width: width, height: height)
        }
    }

    private func estimatedWirelength(_ snapshot: PhysicalDesignSnapshot) -> Double {
        let pinByID = Dictionary(uniqueKeysWithValues: snapshot.pins.map { ($0.id, $0) })
        let cellByID = Dictionary(uniqueKeysWithValues: snapshot.cells.map { ($0.id, $0) })
        return snapshot.nets.reduce(0.0) { partial, net in
            let locations = net.pinIDs.compactMap { pinByID[$0] }.map { pinLocation($0, cells: cellByID) }
            guard let source = locations.first else { return partial }
            return partial + locations.dropFirst().reduce(0.0) { distance, location in
                distance + Double(manhattan(source.x, source.y, location.x, location.y))
            }
        }
    }

    private func maximumRowUtilization(_ snapshot: PhysicalDesignSnapshot) -> Double {
        snapshot.rows.reduce(0.0) { maximum, row in
            let usedWidth = snapshot.cells
                .filter { $0.placed && $0.y == row.originY }
                .reduce(0.0) { $0 + Double($1.width) }
            let capacity = max(1.0, Double(row.siteCount) * Double(row.siteWidth))
            return max(maximum, usedWidth / capacity)
        }
    }

    private func completed(
        _ snapshot: PhysicalDesignSnapshot,
        diagnostics: [DesignDiagnostic] = [],
        metrics: [PhysicalDesignMetric],
        note: String? = nil,
        claims: PhysicalDesignCapabilityClaims = PhysicalDesignCapabilityClaims(
            geometry: .verified,
            timing: .notApplicable,
            production: .blocked
        )
    ) -> Outcome {
        var allDiagnostics = diagnostics
        if let note {
            allDiagnostics.append(diagnostic(severity: .information, code: "execution_note", message: note))
        }
        return Outcome(
            snapshot: snapshot,
            status: .completed,
            diagnostics: allDiagnostics,
            metrics: metrics,
            claims: claims
        )
    }

    private func cancelled() -> Outcome {
        Outcome(
            snapshot: nil,
            status: .cancelled,
            diagnostics: [diagnostic(
                severity: .warning,
                code: "execution_cancelled",
                message: "Physical design mutation was cancelled before an immutable revision was committed."
            )]
        )
    }

    private func blocked(
        code: String,
        message: String,
        entity: String? = nil,
        actions: [String] = []
    ) -> Outcome {
        Outcome(
            snapshot: nil,
            status: .blocked,
            diagnostics: [diagnostic(severity: .error, code: code, message: message, entity: entity, actions: actions)]
        )
    }

    private func diagnostic(
        severity: DiagnosticSeverity,
        code: String,
        message: String,
        entity: String? = nil,
        actions: [String] = []
    ) -> DesignDiagnostic {
        DesignDiagnostic(severity: severity, code: code, message: message, entity: entity, suggestedActions: actions)
    }

    private func metrics(for snapshot: PhysicalDesignSnapshot) -> [PhysicalDesignMetric] {
        let placedCount = snapshot.cells.filter(\.placed).count
        let fillArea = snapshot.fills.reduce(0.0) {
            $0 + Double($1.geometry.width) * Double($1.geometry.height)
        }
        let coreArea = snapshot.core.map {
            Double($0.width) * Double($0.height)
        } ?? 0
        let fillDensity = coreArea > 0 ? fillArea / coreArea : 0
        return [
            PhysicalDesignMetric(name: "cellCount", value: Double(snapshot.cells.count), unit: "cells"),
            PhysicalDesignMetric(name: "placedCellCount", value: Double(placedCount), unit: "cells"),
            PhysicalDesignMetric(name: "netCount", value: Double(snapshot.nets.count), unit: "nets"),
            PhysicalDesignMetric(name: "routeCount", value: Double(snapshot.routes.count), unit: "routes"),
            PhysicalDesignMetric(name: "viaCount", value: Double(snapshot.vias.count), unit: "vias"),
            PhysicalDesignMetric(name: "fillCount", value: Double(snapshot.fills.count), unit: "fills"),
            PhysicalDesignMetric(name: "fillDensity", value: fillDensity, unit: "ratio"),
            PhysicalDesignMetric(
                name: "unresolvedHotspotCount",
                value: Double(snapshot.hotspots.filter { !$0.resolved }.count),
                unit: "hotspots"
            )
        ]
    }

    private func pinLocation(
        _ pin: PhysicalDesignSnapshot.Pin,
        cells _: [String: PhysicalDesignSnapshot.Cell]
    ) -> (x: Int64, y: Int64) {
        return (pin.x, pin.y)
    }

    private func absoluteDifference(_ left: Int64, _ right: Int64) -> Int64 {
        let (difference, overflow) = left.subtractingReportingOverflow(right)
        guard !overflow else { return .max }
        return difference == .min ? .max : abs(difference)
    }

    private func saturatedSubtract(_ value: Int64, _ amount: Int64) -> Int64 {
        let (result, overflow) = value.subtractingReportingOverflow(amount)
        return overflow ? .min : result
    }

    private func manhattan(_ x1: Int64, _ y1: Int64, _ x2: Int64, _ y2: Int64) -> Int64 {
        let xDistance = absoluteDifference(x1, x2)
        let yDistance = absoluteDifference(y1, y2)
        let (distance, overflow) = xDistance.addingReportingOverflow(yDistance)
        return overflow ? .max : distance
    }

    private func midpoint(_ left: Int64, _ right: Int64) -> Int64 {
        let (difference, overflow) = right.subtractingReportingOverflow(left)
        guard !overflow else {
            return left >= 0 && right >= 0 ? Int64.max / 2 : Int64.min / 2
        }
        return left + difference / 2
    }
}
