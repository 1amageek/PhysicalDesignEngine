import PhysicalDesignModel

/// The checks that a `check` operation reports.
public struct CheckParameters: Sendable, Hashable, Codable {
    public var checks: [CheckName]

    public init(checks: [CheckName]) { self.checks = checks }
}
