import Foundation
import PhysicalDesignChecks
import PhysicalDesignConstruction
import PhysicalDesignInterchange
import PhysicalDesignModel
import PhysicalDesignPublication

/// Executes physical design operations and publishes checked revisions.
///
/// A candidate becomes a revision only when the independent checker accepts the state
/// that was decoded from its stored bytes.
public struct PhysicalDesignEngine: Sendable {
    /// The version that revisions record.
    public static let packageVersion = "2"

    /// What an operation produced before publication.
    private struct Product {
        var candidate: Candidate?
        var base: PhysicalState?
        var output: PhysicalDesignResult.Output?
        var checks: [CheckOutcome] = []
    }

    private let loader: InputLoader
    private let store: RevisionStore

    /// - Parameter projectRoot: The directory that contains every input file.
    public init(projectRoot: URL, store: RevisionStore) {
        loader = InputLoader(root: projectRoot)
        self.store = store
    }

    /// Decodes a request document.
    ///
    /// - Throws: `Refusal` for an unknown, absent or invalid field.
    public static func request(from data: Data) throws -> PhysicalDesignRequest {
        let request = try CanonicalJSON.decodeStrictly(PhysicalDesignRequest.self, from: data) { request in
            // The operation is refused as a whole, so none of its fields is judged.
            if case .unavailable = request.operation { true } else { false }
        }
        try request.validate()
        return request
    }

    /// Returns the canonical bytes of a result.
    public static func data(of result: PhysicalDesignResult) throws -> Data { try CanonicalJSON.encode(result) }

    /// Executes a request, or returns the outcome that its run already has.
    public func execute(_ request: PhysicalDesignRequest) async -> PhysicalDesignResult {
        var anonymous = request
        anonymous.run = ""
        let digest: ObjectID
        do {
            digest = ObjectID(of: try CanonicalJSON.encode(anonymous))
        } catch {
            return failure(request, ObjectID(of: Data()), code: "request_encoding", error, .none)
        }
        do {
            if let recorded = try store.outcome(ofRun: request.run) { return try reply(recorded, request, digest) }
        } catch {
            return storageOutcome(request, digest, error)
        }
        let result: PhysicalDesignResult
        do {
            result = try perform(request, digest)
        } catch let refusal as Refusal {
            result = blocked(request, digest, refusal)
        } catch let limit as ExecutionBudget.Exhausted {
            result = blocked(request, digest, Refusal(.exhaustedLimit, code: "exhausted_limit", subject: "limits.\(limit.limit)",
                                                      "The execution used \(limit.used) of \(limit.value)."))
        } catch is CancellationError {
            result = PhysicalDesignResult(run: request.run, operation: request.operation.name, request: digest, status: .cancelled,
                                          publication: .none)
        } catch let error as PublicationError {
            return storageOutcome(request, digest, error)
        } catch {
            return failure(request, digest, code: "implementation_fault", error, .none)
        }
        do {
            return try reply(try store.decide(run: request.run, CanonicalJSON.encode(result)), request, digest)
        } catch {
            return storageOutcome(request, digest, error)
        }
    }

    // MARK: Results

    private func reply(_ recorded: Data, _ request: PhysicalDesignRequest, _ digest: ObjectID) throws -> PhysicalDesignResult {
        let result = try JSONDecoder().decode(PhysicalDesignResult.self, from: recorded)
        guard result.request == digest else {
            return blocked(request, digest, Refusal.input("run_identity_conflict", field: "run",
                                                          "The run \(request.run) belongs to another request.",
                                                          correction: "Supply a run name that no other request uses."))
        }
        return result
    }

    private func blocked(_ request: PhysicalDesignRequest, _ digest: ObjectID, _ refusal: Refusal) -> PhysicalDesignResult {
        PhysicalDesignResult(run: request.run, operation: request.operation.name, request: digest, status: .blocked, publication: .none,
                             refusal: refusal)
    }

    private func storageOutcome(_ request: PhysicalDesignRequest, _ digest: ObjectID, _ error: any Error) -> PhysicalDesignResult {
        if case .invalidRunName(let name)? = error as? PublicationError {
            return blocked(request, digest, Refusal.input("invalid_run_name", field: "run", "\(name) cannot name a run.",
                                                          correction: "Use 1 to 128 letters, digits, dots, hyphens and underscores."))
        }
        return failure(request, digest, code: "storage_fault", error, .unknown)
    }

    private func failure(_ request: PhysicalDesignRequest, _ digest: ObjectID, code: String, _ error: any Error,
                         _ publication: PhysicalDesignResult.Publication) -> PhysicalDesignResult {
        PhysicalDesignResult(run: request.run, operation: request.operation.name, request: digest, status: .failed,
                             publication: publication, failure: .init(code: code, message: "\(error)"))
    }

    // MARK: Execution

    private func perform(_ request: PhysicalDesignRequest, _ digest: ObjectID) throws -> PhysicalDesignResult {
        if case .unavailable(let name) = request.operation {
            // FIXME(INCOMPLETE_IMPLEMENTATION): Placement, clock tree, routing, ECO, repair, fill and
            // redundant vias have no conforming implementation. Every request for them ends here.
            // They must not be reported as available before the acceptance profile of each one passes.
            throw Refusal(.unsupportedOperation, code: "unsupported_operation", subject: name.rawValue,
                          "This version has no conforming implementation of \(name.rawValue).")
        }
        try request.validate()
        let budget = ExecutionBudget(request.limits)
        let inputs = try loader.load(request)
        try budget.observe()
        // FIXME(INCOMPLETE_IMPLEMENTATION): No cell library source proves a buffer master yet, so the checker
        // receives none and import refuses every inserted buffer. clockTree and eco must not be
        // reported as available before the proven masters are supplied here.
        let checker = RevisionChecker(rules: inputs.rules, design: inputs.design, reportLimit: request.reportLimit ?? 0, budget: budget)
        var product = try construct(request, inputs, checker, budget)
        try budget.observe()
        guard let candidate = product.candidate else {
            return PhysicalDesignResult(run: request.run, operation: request.operation.name, request: digest, status: .completed,
                                        publication: .none, output: product.output, checks: product.checks)
        }
        let stateID = try store.stage(CanonicalJSON.encode(candidate.state.canonical()))
        let stored = try JSONDecoder().decode(PhysicalState.self, from: store.object(stateID))
        try refuseUnsupportedStatements(governing: stored, checker)
        product.checks = try checker.check(stored, base: product.base, changed: Self.changedParts(by: request.operation.name))
        if let refusal = refusal(for: product.checks, request) {
            var result = blocked(request, digest, refusal)
            result.checks = product.checks
            return result
        }
        // The last point at which a limit or a cancellation stops the publication.
        try budget.observe()
        let revision = PhysicalRevision(
            package: Self.packageVersion, operation: request.operation.name, request: digest, base: request.operation.base, state: stateID,
            checks: try store.stage(CanonicalJSON.encode(product.checks)),
            statements: try store.stage(CanonicalJSON.encode(inputs.rules.statements)), design: request.design, process: request.process)
        let revisionID = try store.stage(CanonicalJSON.encode(revision))
        return PhysicalDesignResult(run: request.run, operation: request.operation.name, request: digest, status: .completed,
                                    publication: .committed, revision: revisionID, checks: product.checks,
                                    measurements: candidate.measurements, valueOrigins: candidate.origins)
    }

    /// An unsupported statement about an object of the candidate means that a rule is missing from the checks.
    private func refuseUnsupportedStatements(governing state: PhysicalState, _ checker: RevisionChecker) throws {
        let statements = checker.unsupportedStatements(governing: state)
        guard let first = statements.first else { return }
        throw Refusal(.unsupportedStatement, code: "unsupported_statement", subject: first.subject.isEmpty ? first.statement : first.subject,
                      "\(first.statement): \(first.reason) \(statements.count) unsupported statements govern the candidate.")
    }

    /// A check that is violated, or requested and not evaluated, stops the publication.
    private func refusal(for checks: [CheckOutcome], _ request: PhysicalDesignRequest) -> Refusal? {
        let requested = Set(request.requiredChecks)
        for check in checks {
            guard check.isRequired || requested.contains(check.name) else { continue }
            let isMissing = check.outcome == .notEvaluated
            guard isMissing || check.outcome == .violated else { continue }
            let first = check.violations.first.map { ": \($0.rule) \($0.objects.joined(separator: ", "))" } ?? ""
            return Refusal(.violatedCheck, code: isMissing ? "check_not_evaluated" : "violated_check", subject: check.name.rawValue,
                          "\(check.violationCount) violations in \(check.checkedObjects) objects\(first)")
        }
        return nil
    }

    private func construct(_ request: PhysicalDesignRequest, _ inputs: InputLoader.Inputs, _ checker: RevisionChecker,
                           _ budget: ExecutionBudget) throws -> Product {
        switch request.operation {
        case .floorplan(let parameters):
            return Product(candidate: try Floorplanner(rules: inputs.rules, design: inputs.design, budget: budget).floorplan(parameters))
        case .powerGrid(let base, let parameters):
            let state = try self.state(of: revision(base, for: request))
            guard !state.nets.contains(where: \.isRouted) else {
                throw Refusal(.inputContract, code: "routed_base", subject: base.hexadecimal,
                              "The base revision has signal wires, which a new power grid could touch.")
            }
            return Product(candidate: try PowerGridBuilder(rules: inputs.rules, budget: budget).build(parameters, on: state), base: state)
        case .check(let base, let parameters):
            // The comparison with the base of the revision repeats what its publication compared.
            let revision = try self.revision(base, for: request)
            let origin = try revision.base.map { try state(of: self.revision($0, for: request)) }
            let state = try state(of: revision)
            try refuseUnsupportedStatements(governing: state, checker)
            let outcomes = try checker.check(state, base: origin, changed: Self.changedParts(by: revision.operation))
            let requested = Set(parameters.checks)
            return Product(checks: outcomes.filter { requested.contains($0.name) })
        case .importDEF(let parameters):
            let source = try loader.bytes(parameters.source, field: "parameters.source")
            return Product(candidate: Candidate(state: try DEFReader(rules: inputs.rules).read(
                source, core: parameters.core, tapRule: parameters.tapRule, domains: parameters.domains,
                supplySources: parameters.supplySources ?? [])))
        case .export(let base, let parameters):
            let state = try state(of: revision(base, for: request))
            let data: Data, format: String
            switch parameters {
            case .def:
                format = "def"
                data = try DEFWriter(rules: inputs.rules).write(state)
            case .stream(let kind, let layers, let layouts):
                format = kind.rawValue
                let cells = try layouts.enumerated().map { index, name in
                    let field = "parameters.layouts[\(index)]"
                    let layout = try loader.asset(name, inputs.manifest, inputs.manifestDirectory, formats: [.gdsii, .oasis], field: field)
                    guard StreamWriter.format(of: layout.data).rawValue == layout.format.rawValue.lowercased() else {
                        throw Refusal.input("asset_kind", field: field, "The bytes of \(name) are no \(layout.format.rawValue) stream.",
                                            correction: "Correct the format of the asset in the manifest.")
                    }
                    return layout.data
                }
                data = try StreamWriter(format: kind, layers: layers, rules: inputs.rules).write(state, layouts: cells)
            }
            return Product(output: .init(format: format, object: try store.stage(data), byteCount: Int64(data.count)))
        case .unavailable(let name):
            throw Refusal(.unsupportedOperation, code: "unsupported_operation", subject: name.rawValue, "The operation is not available.")
        }
    }

    /// The parts of its base that an operation may change.
    private static func changedParts(by operation: OperationName) -> Set<StatePart> {
        operation == .powerGrid ? [.supply, .viaDefinitions] : []
    }

    private func state(of revision: PhysicalRevision) throws -> PhysicalState {
        try JSONDecoder().decode(PhysicalState.self, from: store.object(revision.state))
    }

    /// Returns a published revision that has the same design and process as the request.
    ///
    /// The object of an interrupted run can exist. Only a recorded outcome makes it a revision.
    private func revision(_ base: ObjectID, for request: PhysicalDesignRequest) throws -> PhysicalRevision {
        let name = Data(base.hexadecimal.utf8)
        let isPublished = try store.containsOutcome { outcome in
            guard outcome.range(of: name) != nil else { return false }
            return try JSONDecoder().decode(PhysicalDesignResult.self, from: outcome).revision == base
        }
        guard isPublished else {
            throw Refusal.input("unknown_base", field: "base", "No run of the store published \(base).",
                                correction: "Name a revision that this store published.")
        }
        let revision: PhysicalRevision
        do {
            revision = try JSONDecoder().decode(PhysicalRevision.self, from: store.object(base))
        } catch is DecodingError {
            throw Refusal.input("unknown_base", field: "base", "The object \(base) is not a revision.",
                                correction: "Name a revision that this store published.")
        }
        guard revision.schemaVersion == PhysicalRevision.currentSchemaVersion else {
            throw Refusal.input("revision_schema", field: "base",
                                "The base revision has schema \(revision.schemaVersion). Only schema \(PhysicalRevision.currentSchemaVersion) is accepted.",
                                correction: "Name a revision of the accepted schema.")
        }
        guard revision.design == request.design, revision.process == request.process else {
            throw Refusal.input("base_inputs", field: "base", "The base revision has another design or process.",
                                correction: "Supply the design and process of the base revision.")
        }
        return revision
    }
}
