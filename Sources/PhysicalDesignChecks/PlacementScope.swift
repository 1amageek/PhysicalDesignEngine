import PhysicalDesignModel

/// What the request of a placement allows and demands.
public struct PlacementScope: Sendable, Hashable {
    /// The instances that can move, or `nil` for every instance that is not fixed.
    public var movable: Set<String>?
    public var density: DensityLimit

    public init(movable: Set<String>?, density: DensityLimit) {
        self.movable = movable
        self.density = density
    }

    func allows(_ instance: PhysicalState.Instance) -> Bool { movable?.contains(instance.name) ?? !instance.isFixed }
}
