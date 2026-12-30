import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignPublication

/// One operation on one design with every decision of the caller.
public struct PhysicalDesignRequest: Sendable, Hashable, Codable {
    public static let schemaVersion = 1

    /// The mapped gate-level netlist.
    public struct Design: Sendable, Hashable, Codable {
        public var netlist: FileReference
        public var top: String
        public init(netlist: FileReference, top: String) {
            self.netlist = netlist
            self.top = top
        }
    }

    /// The process manifest and the views that it declares.
    public struct Process: Sendable, Hashable, Codable {
        public var manifest: FileReference
        /// The asset identifier of the technology view.
        public var technology: String
        /// The asset identifiers of the cell views.
        public var cells: [String]
        public init(manifest: FileReference, technology: String, cells: [String]) {
            self.manifest = manifest
            self.technology = technology
            self.cells = cells
        }
    }

    /// The operation with the values that only it consumes.
    public enum Operation: Sendable, Hashable {
        case floorplan(FloorplanParameters)
        case powerGrid(base: ObjectID, PowerGridParameters)
        case check(base: ObjectID)
        case importDEF(ImportParameters)
        case export(base: ObjectID, ExportParameters)
        /// An operation of the specification without a conforming implementation.
        case unavailable(OperationName)

        public var name: OperationName {
            switch self {
            case .floorplan: .floorplan
            case .powerGrid: .powerGrid
            case .check: .check
            case .importDEF: .importDEF
            case .export: .export
            case .unavailable(let name): name
            }
        }

        public var base: ObjectID? {
            switch self {
            case .powerGrid(let base, _), .check(let base), .export(let base, _): base
            case .floorplan, .importDEF, .unavailable: nil
            }
        }
    }

    /// Identifies the attempt. It is not part of a revision.
    public var run: String
    public var design: Design
    public var process: Process
    public var limits: ExecutionBudget.Limits
    /// The largest number of violations that each check lists.
    public var reportLimit: Int
    /// Measured checks that must hold for this operation.
    public var requiredChecks: [CheckName]
    public var operation: Operation

    public init(run: String, design: Design, process: Process, limits: ExecutionBudget.Limits, reportLimit: Int,
                requiredChecks: [CheckName] = [], operation: Operation) {
        self.run = run
        self.design = design
        self.process = process
        self.limits = limits
        self.reportLimit = reportLimit
        self.requiredChecks = requiredChecks
        self.operation = operation
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, run, design, process, limits, reportLimit, requiredChecks, operation, base, parameters
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.schemaVersion else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values,
                debugDescription: "Only request schema \(Self.schemaVersion) is accepted.")
        }
        run = try values.decode(String.self, forKey: .run)
        design = try values.decode(Design.self, forKey: .design)
        process = try values.decode(Process.self, forKey: .process)
        limits = try values.decode(ExecutionBudget.Limits.self, forKey: .limits)
        reportLimit = try values.decode(Int.self, forKey: .reportLimit)
        requiredChecks = try values.decodeIfPresent([CheckName].self, forKey: .requiredChecks) ?? []
        let name = try values.decode(OperationName.self, forKey: .operation)
        operation = switch name {
        case .floorplan: .floorplan(try values.decode(FloorplanParameters.self, forKey: .parameters))
        case .powerGrid: .powerGrid(base: try values.decode(ObjectID.self, forKey: .base),
                                    try values.decode(PowerGridParameters.self, forKey: .parameters))
        case .check: .check(base: try values.decode(ObjectID.self, forKey: .base))
        case .importDEF: .importDEF(try values.decode(ImportParameters.self, forKey: .parameters))
        case .export: .export(base: try values.decode(ObjectID.self, forKey: .base),
                              try values.decode(ExportParameters.self, forKey: .parameters))
        case .placement, .clockTree, .globalRouting, .detailedRouting, .eco, .antennaRepair, .hotspotRepair, .fill,
             .redundantVia: .unavailable(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.schemaVersion, forKey: .schemaVersion)
        try values.encode(run, forKey: .run)
        try values.encode(design, forKey: .design)
        try values.encode(process, forKey: .process)
        try values.encode(limits, forKey: .limits)
        try values.encode(reportLimit, forKey: .reportLimit)
        try values.encode(requiredChecks.sorted(), forKey: .requiredChecks)
        try values.encode(operation.name, forKey: .operation)
        try values.encodeIfPresent(operation.base, forKey: .base)
        switch operation {
        case .floorplan(let parameters): try values.encode(parameters, forKey: .parameters)
        case .powerGrid(_, let parameters): try values.encode(parameters, forKey: .parameters)
        case .importDEF(let parameters): try values.encode(parameters, forKey: .parameters)
        case .export(_, let parameters): try values.encode(parameters, forKey: .parameters)
        case .check, .unavailable: break
        }
    }
}
