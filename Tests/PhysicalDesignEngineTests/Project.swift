import CircuiteFoundation
import Foundation
import PDKCore
import PhysicalDesignConstruction
import PhysicalDesignEngine
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignPublication

/// A project directory with the retained sources of `Fixtures/pair`.
struct Project {
    static let pinNets = ["VP": "VPWR", "VN": "VGND", "VB": "VPWR"]
    static let core = Rect(500, 500, 5500, 4500)

    let root: URL
    let design: PhysicalDesignRequest.Design
    let process: PhysicalDesignRequest.Process

    /// - Parameter cells: Changes the text of the cell view before the manifest identifies it.
    static func with(cells: (String) -> String = { $0 }, _ body: (Project) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try await body(Project(root: root, cells: cells))
            try FileManager.default.removeItem(at: root)
        } catch {
            try FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private init(root: URL, cells: (String) -> String) throws {
        self.root = root
        func write(_ path: String, _ data: Data) throws -> FileReference {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            return FileReference(path: path, sha256: ObjectID(of: data), byteCount: Int64(data.count))
        }
        let assets = try ["technology", "cells"].map { name in
            let source = try Self.fixture("process/\(name).lef")
            let text = name == "cells" ? Data(cells(String(decoding: source, as: UTF8.self)).utf8) : source
            let file = try write("process/\(name).lef", text)
            return PDKAssetReference(assetID: name, role: .lef, path: "\(name).lef", kind: .technology, format: .lef,
                                     sha256: file.sha256.hexadecimal, byteCount: file.byteCount)
        }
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

    func supplySources(of revision: ObjectID) throws -> [DEFReader.SupplySource] {
        try state(revision).supplyNets.flatMap { net in net.sources.map { .init(net: net.name, layer: $0.layer, rect: $0.rect) } }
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

    func grid(_ run: String, base: ObjectID, railWidth: Int64 = 200) throws -> PhysicalDesignRequest {
        try request(run, .powerGrid(base: base, PowerGridParameters(
            supplies: [.init(name: "VPWR", use: .power), .init(name: "VGND", use: .ground)],
            domains: [.init(name: "core", pinNets: Self.pinNets, rails: .init(layer: "m1", width: railWidth),
                            straps: [.init(layer: "m2", nets: ["VPWR", "VGND"], width: 200, spacing: 200, pitch: 2000, offset: 300)],
                            connections: [.init(from: "m1", to: "m2", rules: ["VR"])],
                            sources: [.init(net: "VPWR", layer: "m2"), .init(net: "VGND", layer: "m2")])])))
    }
}
