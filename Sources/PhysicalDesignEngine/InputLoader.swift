import CircuiteFoundation
import Darwin
import Foundation
import LEF
import PDKCore
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignPublication

/// Reads exact input files below one project root.
struct InputLoader {
    let root: URL
    let budget: ExecutionBudget

    /// The verified sources of one request.
    struct Inputs {
        let rules: ProcessRules
        let design: MappedDesign
        let manifest: PDKManifest
        let manifestDirectory: String
    }

    func load(_ request: PhysicalDesignRequest) throws -> Inputs {
        let netlist = try bytes(request.design.netlist, field: "design.netlist")
        let manifestData = try bytes(request.process.manifest, field: "process.manifest")
        let manifest: PDKManifest
        do {
            manifest = try PDKManifestCodec.decode(data: manifestData)
        } catch {
            throw Refusal.input("invalid_process_manifest", field: "process.manifest", "The manifest cannot be read: \(error)",
                                correction: "Supply a manifest of the PDKKit schema.")
        }
        let path = request.process.manifest.path
        let directory = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
        let technology = try lef(asset(request.process.technology, manifest, directory, formats: [.lef], field: "process.technology").data, "process.technology")
        guard !request.process.cells.isEmpty, Set(request.process.cells).count == request.process.cells.count else {
            throw Refusal.input("cell_views", field: "process.cells", "The cell views are absent or repeated.",
                                correction: "Name each cell view asset once.")
        }
        let cells = try request.process.cells.enumerated().map { index, asset in
            try lef(self.asset(asset, manifest, directory, formats: [.lef], field: "process.cells[\(index)]").data, "process.cells[\(index)]")
        }
        let rules = try ProcessCompiler().compile(technology: technology, cells: cells, budget: budget)
        let design = try NetlistReader(budget: budget).read(netlist, top: request.design.top)
        return Inputs(rules: rules, design: design, manifest: manifest, manifestDirectory: directory)
    }

    /// Returns the bytes and the format of an asset that the manifest identifies exactly.
    ///
    /// - Parameter formats: The formats that the use accepts. The role of the asset must be the same view.
    func asset(_ name: String, _ manifest: PDKManifest, _ directory: String, formats: [ArtifactFormat],
               field: String) throws -> (data: Data, format: ArtifactFormat) {
        let matches = manifest.assets.filter { $0.assetID == name }
        guard matches.count == 1, let asset = matches.first else {
            throw Refusal.input("unknown_asset", field: field, "The manifest has \(matches.count) assets named \(name).",
                                correction: "Name one asset of the process manifest.")
        }
        guard formats.contains(asset.format), asset.role.rawValue == asset.format.rawValue.lowercased() else {
            throw Refusal.input("asset_kind", field: field,
                                "The manifest declares \(name) with role \(asset.role.rawValue) and format \(asset.format.rawValue).",
                                correction: "Name an asset whose role and format are \(formats.map(\.rawValue).joined(separator: " or ")).")
        }
        guard let digest = asset.sha256.flatMap({ ObjectID($0) }), let byteCount = asset.byteCount else {
            throw Refusal.input("asset_without_identity", field: field, "The manifest states no digest or size for \(name).",
                                correction: "Record the SHA-256 digest and the byte count of the asset in the manifest.")
        }
        let path = directory.isEmpty ? asset.path : "\(directory)/\(asset.path)"
        return (try bytes(FileReference(path: path, sha256: digest, byteCount: byteCount), field: field), asset.format)
    }

    /// Returns the bytes of a file after its size and digest were verified.
    func bytes(_ file: FileReference, field: String) throws -> Data {
        let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
        guard !file.path.hasPrefix("/"), !components.contains(".."), !components.contains(".") , !components.contains("") else {
            throw Refusal.input("input_path", field: field, "\(file.path) is not a plain path below the project root.",
                                correction: "Supply a relative path without empty, . or .. components.")
        }
        let base = root.resolvingSymlinksInPath().path
        let resolved = root.appending(path: file.path).resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(base.hasSuffix("/") ? base : base + "/") else {
            throw Refusal.input("input_path", field: field, "\(file.path) leads outside the project root.",
                                correction: "Supply a file below the project root.")
        }
        do {
            let source = try RegularFile(path: resolved.path, followsLink: false)
            // Another size decides without reading the file.
            if source.byteCount == file.byteCount {
                let data = try source.contents(budget.spend)
                if Int64(data.count) == file.byteCount, try ObjectID(of: data, budget.spend) == file.sha256 { return data }
            }
        } catch is PublicationError {
            throw Refusal.input("missing_input", field: field, "\(file.path) cannot be read as a file.", correction: "Supply an existing file.")
        }
        throw Refusal.input("input_identity", field: field, "\(file.path) has other bytes than the reference states.",
                            correction: "Supply the size and SHA-256 digest of the current file.")
    }

    private func lef(_ data: Data, _ field: String) throws -> LEFDocument {
        do {
            return try LEFLibraryReader.read(data, progress: budget.spend)
        } catch where !ExecutionBudget.isEnd(error) {
            throw Refusal(.unsupportedStatement, code: "unreadable_process_view", subject: field, "The LEF view cannot be read: \(error)")
        }
    }
}
