import Synchronization

/// Lends each running search a workspace, because a workspace holds as many places as the graph.
final class WorkspacePool: Sendable {
    private let idle = Mutex<[RoutingField.Workspace]>([])

    /// Calls `body` with a workspace that no other search uses meanwhile.
    func withWorkspace<Result>(for field: RoutingField, _ body: (inout RoutingField.Workspace) throws -> Result) rethrows -> Result {
        var workspace = idle.withLock { $0.popLast() } ?? field.workspace()
        defer { idle.withLock { $0.append(workspace) } }
        return try body(&workspace)
    }
}
