import PhysicalDesignInterchange
import PhysicalDesignModel

/// The DEF source of an import and the supply facts that DEF does not contain.
public struct ImportParameters: Sendable, Hashable, Codable {
    public var source: FileReference
    /// The core outline, which DEF does not state.
    public var core: Rect
    public var tapRule: PhysicalState.TapRule?
    public var domains: [PhysicalState.Domain]
    /// The shapes at which each supply net is supplied from outside.
    public var supplySources: [DEFReader.SupplySource]

    public init(source: FileReference, core: Rect, tapRule: PhysicalState.TapRule? = nil,
                domains: [PhysicalState.Domain] = [], supplySources: [DEFReader.SupplySource] = []) {
        self.source = source
        self.core = core
        self.tapRule = tapRule
        self.domains = domains
        self.supplySources = supplySources
    }
}
