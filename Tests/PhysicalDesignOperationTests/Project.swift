import CircuiteFoundation
import Foundation
import PDKCore
import PhysicalDesignConstruction
import PhysicalDesignEngine
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignPublication

/// A project directory with an invented process and a netlist of two inverters.
struct Project {
    static let core = Rect(500, 500, 5500, 4500)

    let root: URL
    let design: PhysicalDesignRequest.Design
    let process: PhysicalDesignRequest.Process

    static func with(_ body: (Project) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            try await body(Project(root: root))
            try FileManager.default.removeItem(at: root)
        } catch {
            try FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private init(root: URL) throws {
        self.root = root
        func write(_ path: String, _ data: Data) throws -> FileReference {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            return FileReference(path: path, sha256: ObjectID(of: data), byteCount: Int64(data.count))
        }
        let assets = try [("technology", Self.technology), ("cells", Self.cells)].map { name, text in
            let file = try write("process/\(name).lef", Data(text.utf8))
            return PDKAssetReference(assetID: name, role: .lef, path: "\(name).lef", kind: .technology, format: .lef,
                                     sha256: file.sha256.hexadecimal, byteCount: file.byteCount)
        }
        let manifest = try PDKManifestCodec.encode(PDKManifest(processID: "invented", version: "1", assets: assets))
        process = .init(manifest: try write("process/manifest.json", manifest), technology: "technology", cells: ["cells"])
        design = .init(netlist: try write("pair.v", Data(Self.netlist.utf8)), top: "pair")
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

    func request(_ run: String, _ operation: PhysicalDesignRequest.Operation) throws -> PhysicalDesignRequest {
        PhysicalDesignRequest(run: run, design: design, process: process,
                              limits: .init(seconds: 30, work: 10_000_000, memoryBytes: 8_000_000_000), reportLimit: 5, operation: operation)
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
            domains: [.init(name: "core", pinNets: ["VP": "VPWR", "VN": "VGND"], rails: .init(layer: "m1", width: railWidth),
                            straps: [.init(layer: "m2", nets: ["VPWR", "VGND"], width: 200, spacing: 200, pitch: 2000, offset: 300)],
                            connections: [.init(from: "m1", to: "m2", rules: ["VR"])],
                            sources: [.init(net: "VPWR", layer: "m2"), .init(net: "VGND", layer: "m2")])])))
    }

    // MARK: Sources

    static let netlist = """
    module pair (in, out);
      input in; output out; wire n1;
      INV u1 (.A(in), .Y(n1));
      INV u2 (.A(n1), .Y(out));
    endmodule
    """

    static let technology: String = {
        func metal(_ name: String, _ direction: String) -> String {
            """
            LAYER \(name)
              TYPE ROUTING ; DIRECTION \(direction) ; PITCH 0.2 0.2 ; OFFSET 0.1 0.1 ; WIDTH 0.1 ; SPACING 0.1 ; AREA 0.02 ;
            END \(name)

            """
        }
        return """
        VERSION 5.7 ;
        BUSBITCHARS "[]" ;
        DIVIDERCHAR "/" ;
        UNITS
          DATABASE MICRONS 1000 ;
        END UNITS
        MANUFACTURINGGRID 0.005 ;
        SITE unit
          CLASS CORE ; SYMMETRY Y ; SIZE 0.1 BY 1 ;
        END unit

        """ + metal("m1", "HORIZONTAL") + """
        LAYER v1
          TYPE CUT ; WIDTH 0.05 ; SPACING 0.06 ; ENCLOSURE BELOW 0.01 0.02 ; ENCLOSURE ABOVE 0.01 0.02 ;
        END v1

        """ + metal("m2", "VERTICAL") + """
        VIARULE VR GENERATE
          LAYER m1 ; ENCLOSURE 0.02 0.01 ;
          LAYER m2 ; ENCLOSURE 0.01 0.02 ;
          LAYER v1 ; RECT -0.025 -0.025 0.025 0.025 ; SPACING 0.11 BY 0.11 ;
        END VR
        END LIBRARY
        """
    }()

    static let cells: String = {
        func pin(_ name: String, _ direction: String, _ use: String, _ rect: String) -> String {
            "  PIN \(name)\n    DIRECTION \(direction) ; USE \(use) ;\n    PORT\n      LAYER m1 ; RECT \(rect) ;\n    END\n  END \(name)\n"
        }
        func macro(_ name: String, _ kind: String, _ width: String, _ pins: String) -> String {
            """
            MACRO \(name)
              CLASS \(kind) ; ORIGIN 0 0 ; SIZE \(width) BY 1 ; SYMMETRY X Y ; SITE unit ;
            \(pins)END \(name)

            """
        }
        let supply = { (width: String) in
            pin("VP", "INOUT", "POWER", "0 0.95 \(width) 1.05") + pin("VN", "INOUT", "GROUND", "0 -0.05 \(width) 0.05")
        }
        return "VERSION 5.7 ;\nBUSBITCHARS \"[]\" ;\nDIVIDERCHAR \"/\" ;\n"
            + macro("INV", "CORE", "0.4", pin("A", "INPUT", "SIGNAL", "0.05 0.4 0.15 0.5") + pin("Y", "OUTPUT", "SIGNAL", "0.25 0.4 0.35 0.5") + supply("0.4"))
            + macro("TAP", "CORE WELLTAP", "0.1", supply("0.1")) + macro("CAP", "CORE SPACER", "0.1", supply("0.1"))
            + "END LIBRARY\n"
    }()
}
