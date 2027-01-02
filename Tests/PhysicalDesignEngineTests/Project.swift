import CircuiteFoundation
import Foundation
import PDKCore
import PhysicalDesignConstruction
@testable import PhysicalDesignEngine
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignPublication
import PhysicalDesignTestSupport
import Testing

/// A project directory with the retained sources of `Fixtures/pair`.
struct Project {
    static let pinNets = ["VP": "VPWR", "VN": "VGND", "VB": "VPWR"]
    static let core = Rect(500, 500, 5500, 4500)

    let root: URL
    let design: PhysicalDesignRequest.Design
    let process: PhysicalDesignRequest.Process
    let constraints: FileReference

    /// - Parameters:
    ///   - cells: Changes the text of the cell view before the manifest identifies it.
    ///   - library: Changes the text of the timing view before the manifest identifies it.
    static func with(cells: (String) -> String = { $0 }, library: (String) -> String = { $0 }, _ body: (Project) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try await body(Project(root: root, cells: cells, library: library))
            try FileManager.default.removeItem(at: root)
        } catch {
            try FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private init(root: URL, cells: (String) -> String, library: (String) -> String) throws {
        self.root = root
        func write(_ path: String, _ data: Data) throws -> FileReference {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            return FileReference(path: path, sha256: ObjectID(of: data), byteCount: Int64(data.count))
        }
        var assets = try ["technology", "cells"].map { name in
            let source = try Self.fixture("process/\(name).lef")
            let text = name == "cells" ? Data(cells(String(decoding: source, as: UTF8.self)).utf8) : source
            let file = try write("process/\(name).lef", text)
            return PDKAssetReference(assetID: name, role: .lef, path: "\(name).lef", kind: .technology, format: .lef,
                                     sha256: file.sha256.hexadecimal, byteCount: file.byteCount)
        }
        let timing = try write("process/cells.lib", Data(library(String(decoding: Self.fixture("process/cells.lib"), as: UTF8.self)).utf8))
        assets.append(PDKAssetReference(assetID: "timing", role: .liberty, path: "cells.lib", kind: .timingLibrary, format: .liberty,
                                        sha256: timing.sha256.hexadecimal, byteCount: timing.byteCount))
        // The same cells in other units, and no cell of the design twice.
        let other = String(decoding: try Self.fixture("process/cells.lib"), as: UTF8.self).replacing("\"1ns\"", with: "\"1ps\"").replacing("cell(INV)", with: "cell(OTHER)")
        let picoseconds = try write("process/picoseconds.lib", Data(other.utf8))
        assets.append(PDKAssetReference(assetID: "picoseconds", role: .liberty, path: "picoseconds.lib", kind: .timingLibrary, format: .liberty,
                                        sha256: picoseconds.sha256.hexadecimal, byteCount: picoseconds.byteCount))
        constraints = try write("pair.sdc", Self.fixture("pair.sdc"))
        let manifest = try PDKManifestCodec.encode(PDKManifest(processID: "invented", version: "1", assets: assets))
        process = .init(manifest: try write("process/manifest.json", manifest), technology: "technology", cells: ["cells"])
        design = .init(netlist: try write("pair.v", Self.fixture("pair.v")), top: "pair")
    }

    /// Returns the bytes of a retained source.
    private static func fixture(_ path: String) throws -> Data {
        let package = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try Data(contentsOf: package.appending(path: "Fixtures/pair/\(path)"))
    }

    var store: RevisionStore { RevisionStore(root: root.appending(path: "store")) }

    func engine(_ observe: @escaping RevisionStore.StepObserver = { _, _ in }) -> PhysicalDesignEngine {
        PhysicalDesignEngine(projectRoot: root, store: RevisionStore(root: root.appending(path: "store"), observe: observe))
    }

    func write(_ path: String, _ data: Data) throws -> FileReference {
        try data.write(to: root.appending(path: path))
        return FileReference(path: path, sha256: ObjectID(of: data), byteCount: Int64(data.count))
    }

    func state(_ revision: ObjectID?) throws -> PhysicalState {
        guard let revision else { throw PublicationError.missingObject("revision") }
        let manifest = try JSONDecoder().decode(PhysicalRevision.self, from: store.object(revision))
        return try JSONDecoder().decode(PhysicalState.self, from: store.object(manifest.state))
    }

    func rules() throws -> ProcessRules {
        try InputLoader(root: root, budget: .ample).load(floorplan("rules")).rules
    }

    // MARK: Requests

    func request(_ run: String, _ operation: PhysicalDesignRequest.Operation,
                 _ change: (inout PhysicalDesignRequest) -> Void = { _ in }) throws -> PhysicalDesignRequest {
        var request = PhysicalDesignRequest(run: run, design: design, process: process,
                              limits: .init(seconds: 30, work: 10_000_000, memoryBytes: 8_000_000_000), reportLimit: operation.name == .export ? nil : 5, operation: operation)
        change(&request)
        return request
    }

    func floorplan(_ run: String, tapDistance: Int64 = 1200,
                   _ change: (inout PhysicalDesignRequest) -> Void = { _ in }) throws -> PhysicalDesignRequest {
        var request = try request(run, .floorplan(FloorplanParameters(
            outline: .explicit(die: Rect(0, 0, 6000, 5000), core: Self.core), site: "unit", firstRowOrientation: .n,
            portEdges: [.init(edge: .west, layer: "m1", from: 1000, to: 4000, width: 100, depth: 200, ports: ["in"]),
                        .init(edge: .north, layer: "m2", from: 1000, to: 4000, width: 100, depth: 200, ports: ["out"])],
            taps: .init(master: "TAP", distance: tapDistance), endCaps: .init(left: "CAP", right: "CAP"))))
        change(&request)
        return request
    }

    /// Returns the revision of a placement on a new floorplan and grid.
    func placed() async throws -> ObjectID {
        let base = try #require(await engine().execute(try floorplan("floorplan")).revision)
        let grid = try #require(await engine().execute(try grid("grid", base: base)).revision)
        return try #require(await engine().execute(try placement("placed", base: grid, timing: nil)).revision)
    }

    func placement(_ run: String, base: ObjectID, movable: [String]? = nil, weight: Int64 = 0, timing: TimingParameters?) throws -> PhysicalDesignRequest {
        let layers = ["m1", "m2"].map { RoutingCapacity.Layer(layer: $0, capacityPPM: 500_000) }
        return try request(run, .placement(base: base, PlacementParameters(
            movable: movable, density: .init(tile: 2000, maximumPPM: 800_000), objective: .init(wirelength: 1, congestion: 0, timing: weight),
            congestion: .init(tile: 1000, layers: layers)), timing: timing))
    }

    func routing(_ run: String, base: ObjectID, nets: [String]? = nil, capacity: Int64 = 800_000, detour: Int64 = 3000,
                 rules: [RoutingRule]? = nil) throws -> PhysicalDesignRequest {
        try request(run, .routing(base: base, RoutingParameters(nets: nets, layers: ["m1", "m2"].map { .init(layer: $0, capacityPPM: capacity) }, tile: 2000,
                                                                maximumDetour: detour, vias: ["V"], rules: rules)))
    }

    func grid(_ run: String, base: ObjectID, railWidth: Int64 = 200) throws -> PhysicalDesignRequest {
        try request(run, .powerGrid(base: base, PowerGridParameters(
            supplies: [.init(name: "VPWR", use: .power), .init(name: "VGND", use: .ground)],
            domains: [.init(name: "core", pinNets: Self.pinNets, rails: .init(layer: "m1", width: railWidth),
                            straps: [.init(layer: "m2", nets: ["VPWR", "VGND"], width: 200, spacing: 200, pitch: 2000, offset: 300)],
                            connections: [.init(from: "m1", to: "m2", rules: ["VR"])],
                            sources: [.init(net: "VPWR", layer: "m2"), .init(net: "VGND", layer: "m2")])])))
    }
}
