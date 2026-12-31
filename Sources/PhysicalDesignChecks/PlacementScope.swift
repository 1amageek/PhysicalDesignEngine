import PhysicalDesignModel

/// What the request of a placement allows and demands.
public struct PlacementScope: Sendable, Hashable {
    /// The instances that can move, or `nil` for every cell that a placement can move.
    public var movable: Set<String>?
    public var density: DensityLimit

    public init(movable: Set<String>?, density: DensityLimit) {
        self.movable = movable
        self.density = density
    }

    func allows(_ instance: PhysicalState.Instance, _ rules: ProcessRules) -> Bool {
        rules.canMove(instance) && movable?.contains(instance.name) ?? true
    }
}
