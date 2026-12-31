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
        case placement(base: ObjectID, PlacementParameters, timing: TimingParameters? = nil)
        case routing(base: ObjectID, RoutingParameters)
        /// Evaluates a published revision and returns the outcomes of `checks`.
        case check(base: ObjectID, CheckParameters)
        case importDEF(ImportParameters)
        case export(base: ObjectID, ExportParameters)
        /// An operation of the specification without a conforming implementation.
        case unavailable(OperationName)

        public var name: OperationName {
            switch self {
            case .floorplan: .floorplan
            case .powerGrid: .powerGrid
            case .placement: .placement
            case .routing: .routing
            case .check: .check
            case .importDEF: .importDEF
            case .export: .export
            case .unavailable(let name): name
            }
        }

        public var base: ObjectID? {
            switch self {
            case .powerGrid(let base, _), .placement(let base, _, _), .routing(let base, _), .check(let base, _), .export(let base, _): base
            case .floorplan, .importDEF, .unavailable: nil
            }
        }
    }

    /// Identifies the attempt. It is not part of a revision.
    public var run: String
    public var design: Design
    public var process: Process
    public var limits: ExecutionBudget.Limits
    /// The largest number of violations that each check lists. An export evaluates no check and has no limit.
    public var reportLimit: Int?
    /// Measured checks that must hold before a revision is published.
    public var requiredChecks: [CheckName]
    public var operation: Operation

    public init(run: String, design: Design, process: Process, limits: ExecutionBudget.Limits, reportLimit: Int?,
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

    private enum TimingKeys: String, CodingKey { case timing }

    /// The parameters of a placement with the timing sources in the same object.
    private struct PlacementDocument: Encodable {
        let parameters: PlacementParameters
        let timing: TimingParameters?

        func encode(to encoder: any Encoder) throws {
            try parameters.encode(to: encoder)
            var values = encoder.container(keyedBy: TimingKeys.self)
            try values.encodeIfPresent(timing, forKey: .timing)
        }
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
        let name = try values.decode(OperationName.self, forKey: .operation)
        reportLimit = name.evaluatesChecks ? try values.decode(Int.self, forKey: .reportLimit) : nil
        requiredChecks = name.publishesRevision ? try values.decode([CheckName].self, forKey: .requiredChecks) : []
        operation = switch name {
        case .floorplan: .floorplan(try values.decode(FloorplanParameters.self, forKey: .parameters))
        case .powerGrid: .powerGrid(base: try values.decode(ObjectID.self, forKey: .base),
                                    try values.decode(PowerGridParameters.self, forKey: .parameters))
        case .routing: .routing(base: try values.decode(ObjectID.self, forKey: .base), try values.decode(RoutingParameters.self, forKey: .parameters))
        case .placement: .placement(base: try values.decode(ObjectID.self, forKey: .base),
                                    try values.decode(PlacementParameters.self, forKey: .parameters),
                                    timing: try values.nestedContainer(keyedBy: TimingKeys.self, forKey: .parameters)
                                        .decodeIfPresent(TimingParameters.self, forKey: .timing))
        case .check: .check(base: try values.decode(ObjectID.self, forKey: .base),
                            try values.decode(CheckParameters.self, forKey: .parameters))
        case .importDEF: .importDEF(try values.decode(ImportParameters.self, forKey: .parameters))
        case .export: .export(base: try values.decode(ObjectID.self, forKey: .base),
                              try values.decode(ExportParameters.self, forKey: .parameters))
        case .clockTree, .fill, .eco: .unavailable(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.schemaVersion, forKey: .schemaVersion)
        try values.encode(run, forKey: .run)
        try values.encode(design, forKey: .design)
        try values.encode(process, forKey: .process)
        try values.encode(limits, forKey: .limits)
        if operation.name.evaluatesChecks { try values.encode(reportLimit, forKey: .reportLimit) }
        if operation.name.publishesRevision { try values.encode(requiredChecks.sorted(), forKey: .requiredChecks) }
        try values.encode(operation.name, forKey: .operation)
        try values.encodeIfPresent(operation.base, forKey: .base)
        switch operation {
        case .floorplan(let parameters): try values.encode(parameters, forKey: .parameters)
        case .powerGrid(_, let parameters): try values.encode(parameters, forKey: .parameters)
        case .routing(_, let parameters): try values.encode(parameters, forKey: .parameters)
        case .placement(_, let parameters, let timing):
            try values.encode(PlacementDocument(parameters: parameters, timing: timing), forKey: .parameters)
        case .importDEF(let parameters): try values.encode(parameters, forKey: .parameters)
        case .export(_, let parameters): try values.encode(parameters, forKey: .parameters)
        case .check(_, let parameters): try values.encode(parameters, forKey: .parameters)
        case .unavailable: break
        }
    }

    /// Refuses values that no operation can honor.
    ///
    /// The typed interface and the decoder share this rule.
    func validate() throws {
        for (field, value) in [("limits.seconds", limits.seconds), ("limits.work", limits.work), ("limits.memoryBytes", limits.memoryBytes),
                               ("reportLimit", Int64(reportLimit ?? 1))] where value <= 0 {
            throw Refusal.input("invalid_limit", field: field, "The value \(value) is not positive.", correction: "Supply a positive value.")
        }
        if case .unavailable = operation { return }
        guard (reportLimit != nil) == operation.name.evaluatesChecks else {
            throw Refusal.input("report_limit", field: "reportLimit", "\(operation.name.rawValue) \(reportLimit == nil ? "needs a" : "has no") report limit.",
                                correction: "Supply the limit only for an operation that evaluates checks.")
        }
        guard requiredChecks.isEmpty || operation.name.publishesRevision else {
            throw Refusal.input("required_checks", field: "requiredChecks", "\(operation.name.rawValue) publishes no revision.",
                                correction: "Supply required checks only for an operation that publishes a revision.")
        }
        guard Set(requiredChecks).count == requiredChecks.count else {
            throw Refusal.input("repeated_check", field: "requiredChecks", "A check is repeated.", correction: "Name each check once.")
        }
        if case .check(_, let parameters) = operation {
            guard !parameters.checks.isEmpty, Set(parameters.checks).count == parameters.checks.count else {
                throw Refusal.input("repeated_check", field: "parameters.checks", "The list is empty or repeats a check.",
                                    correction: "Name each check to run once.")
            }
        }
    }
}
