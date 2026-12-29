import CircuiteFoundation
import Foundation
import PhysicalDesignEngine
import Testing
@testable import PhysicalDesignCore

@Suite("Tool and agent boundary")
struct ToolAgentBoundaryTests {
    private static let removedKeys = ["candidateActions", "repairCandidates", "nextActions", "recommendedActions"]

    @Test("design violations report facts and no proposal", arguments: [
        ("placement", "placement_capacity_exceeded", "U1"),
        ("eco-core", "eco_move_outside_core", "9000,10000"),
        ("eco-overlap", "eco_move_illegal", "U1"),
        ("eco-blockage", "eco_blockage_cell_conflict", "placed cell"),
        ("fill", "fill_area_unavailable", "80000 x 80000"),
        ("redundant-via", "vias_missing", "existing vias")
    ])
    func violationsReportFactsOnly(scenario: String, code: String, fact: String) async throws {
        var configuration = PhysicalDesignFixtureFactory.configuration
        var snapshot = PhysicalDesignFixtureFactory.snapshot(includeRoutes: false, includeVias: false)
        let stage: PhysicalDesignStage
        switch scenario {
        case "placement":
            stage = .placement
            snapshot.blockages = [try #require(snapshot.core)]
        case "eco-core", "eco-overlap":
            stage = .timingECO
            configuration.ecoAction = .moveCell
            configuration.ecoTargetCellID = "U1"
            configuration.ecoDeltaX = scenario == "eco-core" ? -11_000 : 10_000
            configuration.ecoDeltaY = scenario == "eco-core" ? 0 : 1_000
        case "eco-blockage":
            stage = .drcRepair
            configuration.ecoAction = .addBlockage
            configuration.ecoBlockage = .init(x: 20_000, y: 10_000, width: 500, height: 500)
        case "fill":
            stage = .fillInsertion
            configuration.fillWindowSize = 1_000_000
            configuration.fillSpacing = 1_000_000
        default:
            stage = .redundantViaInsertion
        }
        let result = try await PhysicalDesignEngine(artifactStore: InMemoryPhysicalDesignArtifactStore())
            .execute(PhysicalDesignFixtureFactory.request(stage: stage, snapshot: snapshot, configuration: configuration))
        #expect(result.status == .blocked && result.artifactBindings.isEmpty)
        let diagnostic = try #require(result.diagnostics.first { $0.code.rawValue == code }, "\(result.diagnostics)")
        #expect(diagnostic.summary.contains(fact), "\(diagnostic.summary)")
        #expect(result.diagnostics.allSatisfy { $0.suggestedActions.isEmpty }, "\(result.diagnostics)")
        try expectNoRemovedKey(in: result)
    }

    @Test("a completed stage names no follow-up", arguments: [PhysicalDesignStage.floorplan, .powerPlanning, .placement, .clockTreeSynthesis, .globalRouting, .fillInsertion])
    func completedResultHasNoFollowUp(stage: PhysicalDesignStage) async throws {
        let result = try await PhysicalDesignEngine(artifactStore: InMemoryPhysicalDesignArtifactStore())
            .execute(PhysicalDesignFixtureFactory.request(stage: stage, snapshot: PhysicalDesignFixtureFactory.snapshot()))
        #expect(result.status == .completed, "\(result.diagnostics)")
        #expect(result.diagnostics.allSatisfy { $0.suggestedActions.isEmpty }, "\(result.diagnostics)")
        try expectNoRemovedKey(in: result)
    }

    @Test("input-contract errors name exactly their correction", arguments: [
        ("schema", "unsupported_request_schema", "provide_a_supported_request_schema"),
        ("run-id", "run_id_missing", "set_run_id"),
        ("snapshot", "physical_snapshot_missing", "provide_initial_snapshot_or_input_layout"),
        ("eco-target", "eco_target_cell_missing", "set_eco_target_cell_id"),
        ("eco-buffer", "native_cell_source_invalid", "set_eco_buffer_master"),
        ("eco-blockage", "eco_blockage_region_missing", "set_eco_blockage")
    ])
    func inputErrorsNameTheirCorrection(scenario: String, code: String, action: String) async throws {
        var request = PhysicalDesignFixtureFactory.request(stage: scenario.hasPrefix("eco") ? .timingECO : .floorplan,
            snapshot: PhysicalDesignFixtureFactory.snapshot(includeRoutes: false, includeVias: false))
        switch scenario {
        case "schema": request.schemaVersion = 6
        case "run-id": request.runID = ""
        case "snapshot": request.initialSnapshot = nil
        case "eco-target":
            request.configuration.ecoAction = .moveCell
            request.configuration.ecoTargetCellID = "absent"
        case "eco-buffer":
            request.configuration.ecoAction = .bufferInsertion
            request.configuration.ecoTargetNetID = "DATA"
        default: request.configuration.ecoAction = .addBlockage
        }
        let result = try await PhysicalDesignEngine(artifactStore: InMemoryPhysicalDesignArtifactStore()).execute(request)
        #expect(result.status == .blocked && result.artifactBindings.isEmpty)
        let diagnostic = try #require(result.diagnostics.first { $0.code.rawValue == code }, "\(result.diagnostics)")
        #expect(diagnostic.suggestedActions.map(\.code) == [action])
    }

    @Test("a malformed DEF record names its correction")
    func malformedDEFNamesItsCorrection() throws {
        let source = """
        VERSION 5.8 ;
        DESIGN fixture_top ;
        UNITS DISTANCE MICRONS 1000 ;
        DIEAREA ( 0 0 ) ( 1000 1000 ) ;
        COMPONENTS 1 ;
        - U1 BUF + PLACED ( 0 0 ) DIAGONAL ;
        END COMPONENTS
        END DESIGN
        """
        let result = PhysicalDesignDEFParser().parse(Data(source.utf8))
        let actions = result.diagnostics.flatMap(\.suggestedActions)
        #expect(actions.contains("declare_a_standard_orientation"), "\(result.diagnostics)")
    }

    @Test("an add_blockage ECO inserts exactly the requested region")
    func requestedBlockageRegion() async throws {
        var configuration = PhysicalDesignFixtureFactory.configuration
        configuration.ecoAction = .addBlockage
        configuration.ecoBlockage = .init(x: 41_000, y: 42_000, width: 300, height: 700)
        let store = InMemoryPhysicalDesignArtifactStore()
        let input = PhysicalDesignFixtureFactory.snapshot(includeRoutes: false, includeVias: false)
        let result = try await PhysicalDesignEngine(artifactStore: store)
            .execute(PhysicalDesignFixtureFactory.request(stage: .drcRepair, snapshot: input, configuration: configuration))
        #expect(result.status == .completed, "\(result.diagnostics)")
        let layout = try #require(result.payload.physicalDesign?.layoutArtifact)
        let output = try PhysicalDesignJSONCodec().decode(PhysicalDesignSnapshot.self, from: await store.read(layout))
        let region = try #require(configuration.ecoBlockage)
        #expect(output.blockages == input.blockages + [region])
    }

    private func expectNoRemovedKey(in result: PhysicalDesignResult) throws {
        let encoded = String(decoding: try PhysicalDesignJSONCodec().encode(result), as: UTF8.self)
        #expect(encoded.contains("\"payload\""))
        for key in Self.removedKeys { #expect(!encoded.contains("\"\(key)\"")) }
    }
}
