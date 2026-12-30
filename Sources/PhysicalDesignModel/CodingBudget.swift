extension CodingUserInfoKey {
    /// The budget to which encoded and decoded geometry is reported.
    public static let executionBudget: CodingUserInfoKey = {
        guard let key = CodingUserInfoKey(rawValue: "PhysicalDesignModel.executionBudget") else {
            preconditionFailure("The name of the key is a constant.")
        }
        return key
    }()
}

extension Encoder {
    /// Reports one encoded object when the caller supplied a budget.
    func spendWork() throws { try (userInfo[.executionBudget] as? ExecutionBudget)?.spend() }
}

extension Decoder {
    /// Reports one decoded object when the caller supplied a budget.
    func spendWork() throws { try (userInfo[.executionBudget] as? ExecutionBudget)?.spend() }
}
