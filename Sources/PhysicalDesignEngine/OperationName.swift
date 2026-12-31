/// The operations of the package.
public enum OperationName: String, Sendable, Hashable, Codable, CaseIterable {
    case floorplan, powerGrid, placement, clockTree, routing, fill, eco, check
    case importDEF = "import"
    case export

    /// Whether a completed operation commits a revision.
    var publishesRevision: Bool { self != .check && self != .export }

    /// Whether the operation evaluates checks.
    var evaluatesChecks: Bool { self != .export }
}
