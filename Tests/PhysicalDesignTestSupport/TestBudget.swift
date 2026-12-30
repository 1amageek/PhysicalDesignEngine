import PhysicalDesignModel

extension ExecutionBudget {
    /// A budget that no test of behavior reaches.
    public static var ample: ExecutionBudget { ExecutionBudget(.init(seconds: 300, work: 10_000_000_000, memoryBytes: 8_000_000_000)) }
}
