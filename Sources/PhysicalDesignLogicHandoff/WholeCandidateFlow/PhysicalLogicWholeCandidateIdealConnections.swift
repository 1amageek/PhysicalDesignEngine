import CoreSpice
import CoreSpiceIO

/// Checked interpretation of declared SPEF R=+0 as a passive CoreSpice constraint.
internal final class PhysicalLogicWholeCandidateIdealConnections: Sendable {
    struct Row: Sendable {
        let sourceOrdinal: Int
        let instanceIndex: Int
        let branch: Branch
    }
    /// Source-only mapping ownership; no numerical proposal or selected-forest claim.
    struct Preparation: Sendable {
        let source: PreparedSPICESimulation
        let circuit: CircuitIR
        let rows: [Row]
        fileprivate let storage: SPICESourceStorageReservation

        func validate(_ record: NativeCircuitPreparationRecord, control: PhysicalLogicWholeCandidateControl) throws {
            try PhysicalLogicWholeCandidateIdealConnections.validate(record, source: source, rows: rows, control: control)
        }
    }
    let source: PreparedSPICESimulation
    let circuit: CircuitIR
    let request: NativePrescribedVoltageFlowRequest
    let rows: [Row]
    private let storage: SPICESourceStorageReservation
    private init(source: PreparedSPICESimulation, circuit: CircuitIR, request: NativePrescribedVoltageFlowRequest,
        rows: [Row], storage: SPICESourceStorageReservation) {
        self.source = source; self.circuit = circuit; self.request = request; self.rows = rows; self.storage = storage
    }
    static func prepare(source: PreparedSPICESimulation,
        control: PhysicalLogicWholeCandidateControl) throws -> Preparation? {
        try build(source: source, flow: nil, control: control)?.preparation
    }
    static func prepare(source: PreparedSPICESimulation, flow: NativePrescribedVoltageFlowRequest,
        control: PhysicalLogicWholeCandidateControl) throws -> Self? {
        guard let built = try build(source: source, flow: flow, control: control) else { return nil }
        guard let request = built.request else { throw failure("Missing supplied Flow request") }
        let preparation = built.preparation
        return Self(source: preparation.source, circuit: preparation.circuit, request: request,
            rows: preparation.rows, storage: preparation.storage)
    }
    private static func build(source: PreparedSPICESimulation, flow: NativePrescribedVoltageFlowRequest?,
        control: PhysicalLogicWholeCandidateControl) throws -> (preparation: Preparation, request: NativePrescribedVoltageFlowRequest?)? {
        var definition: ParsedSubcircuit?, call: ParsedComponent?
        for candidate in source.netlist.subcircuits {
            try control.check()
            if try control.symbol(candidate.name, "whole_pex") {
                guard definition == nil else { throw failure("Duplicate PEX definition") }; definition = candidate
            }
        }
        for candidate in source.netlist.components {
            try control.check()
            if try control.symbol(candidate.name, "XPEX_whole") {
                guard call == nil else { throw failure("Duplicate PEX call") }; call = candidate
            }
        }
        guard let definition, let call else { throw failure("Missing checked generated PEX source") }
        var count = 0
        for component in definition.body.components {
            try control.check()
            if component.type == .resistor, case .numeric(let value) = component.parameters["r"], value == 0 {
                guard value.bitPattern == 0 else { throw failure("Only exact positive-zero SPEF resistance declares a connection") }
                let next = count.addingReportingOverflow(1)
                guard !next.overflow else { throw failure("Connection count overflow") }; count = next.partialValue
            }
        }
        guard count > 0 else { return nil }
        guard count <= control.limits.maximumAssociations else { throw failure("Connection count exceeds admission") }
        let input = source.circuit
        let indexes = try PhysicalLogicWholeCandidateIndex(count: input.instances.count, control: control) { input.instances[$0].name }
        var bytes: UInt64
        if flow != nil {
            bytes = UInt64(MemoryLayout<Self>.stride)
            // Admit the fixed stored payload rather than the size of the class reference.
            bytes = try PhysicalLogicWholeCandidateControl.sum(bytes, UInt64(MemoryLayout<PreparedSPICESimulation>.stride))
            bytes = try PhysicalLogicWholeCandidateControl.sum(bytes, UInt64(MemoryLayout<CircuitIR>.stride))
            bytes = try PhysicalLogicWholeCandidateControl.sum(bytes, UInt64(MemoryLayout<NativePrescribedVoltageFlowRequest>.stride))
            bytes = try PhysicalLogicWholeCandidateControl.sum(bytes, UInt64(MemoryLayout<SPICESourceStorageReservation>.stride))
        } else {
            bytes = UInt64(MemoryLayout<Preparation>.stride)
        }
        bytes = try PhysicalLogicWholeCandidateControl.sum(bytes, UInt64(MemoryLayout<[Row]>.stride))
        bytes = try PhysicalLogicWholeCandidateControl.sum(bytes,
            PhysicalLogicWholeCandidateControl.product(UInt64(count), UInt64(MemoryLayout<Row>.stride)))
        let storage = try control.reserve(bytes, kind: .liveOwnedBytes)
        try control.check()
        var rows: [Row] = []
        rows.reserveCapacity(count)
        for ordinal in definition.body.components.indices {
            try control.check()
            let component = definition.body.components[ordinal]
            guard component.type == .resistor, case .numeric(let value) = component.parameters["r"], value.bitPattern == 0 else { continue }
            let textBytes = try PhysicalLogicWholeCandidateControl.sum(UInt64(call.name.utf8.count),
                PhysicalLogicWholeCandidateControl.sum(1, UInt64(component.name.utf8.count)))
            let textLease = try control.reserve(textBytes)
            defer { withExtendedLifetime(textLease) {} }
            let name = call.name + "." + component.name
            guard let index = try indexes.find(name, control: control, key: { input.instances[$0].name }) else {
                throw failure("Declared connection is missing after lowering")
            }
            let original = input.instances[index]
            guard original.typeName == "resistor", original.nodes.count == 2, original.nodes[0] != original.nodes[1],
                  original.parameters.count == 1, case .real(let actual) = original.parameters["r"], actual.bitPattern == 0,
                  original.model == nil, original.mos == nil, original.diode == nil, original.osdi == nil,
                  original.ownedBranches.count == 1, original.ownedNodes.isEmpty, original.referencedBranches.isEmpty,
                  original.referencedNodes.isEmpty, original.opticalNodes.isEmpty else { throw failure("Unsupported declared ideal-connection form") }
            if let flow {
                for law in flow.sources {
                    try control.check()
                    guard law.deviceIndex != index else { throw failure("Caller cannot replace the declared connection law") }
                }
            }
            let branch = original.ownedBranches[0]
            var occurrences = 0
            for candidate in input.branches {
                try control.check()
                if candidate == branch { occurrences += 1 }
            }
            guard occurrences == 1 else { throw failure("Missing or repeated passive branch") }
            for row in rows {
                try control.check()
                guard row.instanceIndex != index, row.branch != branch else {
                    throw failure("Duplicate passive contact binding")
                }
            }
            rows.append(.init(sourceOrdinal: ordinal, instanceIndex: index, branch: branch))
        }
        guard rows.count == count else { throw failure("Incomplete declared connection inventory") }
        try control.check()
        return (Preparation(source: source, circuit: input, rows: rows, storage: storage), flow)
    }

    func validate(_ record: NativeCircuitPreparationRecord, control: PhysicalLogicWholeCandidateControl) throws {
        try Self.validate(record, source: source, rows: rows, control: control)
    }

    private static func validate(_ record: NativeCircuitPreparationRecord, source: PreparedSPICESimulation,
        rows: [Row], control: PhysicalLogicWholeCandidateControl) throws {
        let plan = record.plan
        for row in rows {
            try control.check()
            guard plan.ir.instances.indices.contains(row.instanceIndex) else {
                throw failure("Missing prepared contact")
            }
            let actual = plan.ir.instances[row.instanceIndex]
            let original = source.circuit.instances[row.instanceIndex]
            guard try control.symbol(actual.name, original.name),
                  actual.typeName == "resistor", actual.nodes == original.nodes,
                  actual.parameters.count == 1, case .real(let value) = actual.parameters["r"], value.bitPattern == 0,
                  actual.ownedBranches.count == 1, actual.ownedBranches[0] == row.branch,
                  plan.topology.variableMap[.branchCurrent(row.branch)] != nil else {
                throw failure("Prepared passive contact differs from the checked source")
            }
            for node in original.nodes where node != .ground {
                guard plan.topology.variableMap[.nodeVoltage(node)] != nil else {
                    throw failure("Missing passive contact terminal")
                }
            }
        }
    }

    func rejectSource(_ fact: NativeVoltageSourceFact, control: PhysicalLogicWholeCandidateControl) throws {
        for row in rows {
            try control.check()
            let original = source.circuit.instances[row.instanceIndex]
            guard fact.branch != row.branch, try !control.symbol(fact.instance.name, original.name) else {
                throw Self.failure("Passive contact exposed as an independent source")
            }
        }
    }

    private static func failure(_ message: String) -> PhysicalLogicWholeCandidateFlowFailure { .parasitics(message) }
}
