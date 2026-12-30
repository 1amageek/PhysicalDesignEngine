/// The antenna ratios that one layer allows for one gate oxide.
public struct AntennaRules: Sendable, Hashable {
    public enum Oxide: String, Sendable, Hashable, CaseIterable { case oxide1, oxide2, oxide3, oxide4 }

    /// A conductor area divided by gate area. Cumulative kinds add the layers below.
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        /// The metal area of a routing layer or the cut area of a cut layer.
        case area, cumulativeArea
        /// The sidewall area of a routing layer.
        case sideArea, cumulativeSideArea
    }

    /// One corner of a piecewise linear limit.
    public struct Point: Sendable, Hashable {
        /// Diffusion area in square microns.
        public var diffusionArea: Double
        public var ratio: Double
        public init(diffusionArea: Double, ratio: Double) {
            self.diffusionArea = diffusionArea
            self.ratio = ratio
        }
    }

    /// Limits of conductors that reach no diffusion.
    public var plain: [Kind: Double]
    /// Limits as a function of the diffusion area that a conductor reaches, in the order of that area.
    public var diffusion: [Kind: [Point]]

    public init(plain: [Kind: Double] = [:], diffusion: [Kind: [Point]] = [:]) {
        self.plain = plain
        self.diffusion = diffusion
    }

    /// Returns the largest allowed ratio, or `nil` when the layer states none.
    ///
    /// The standard checks a diffusion limit also at an area of zero. It therefore holds for
    /// conductors without diffusion when the layer has no plain limit.
    ///
    /// - Parameter diffusionArea: The connected area in square microns, or `nil` without diffusion.
    public func limit(_ kind: Kind, diffusionArea: Double?) -> Double? {
        if diffusionArea == nil, let limit = plain[kind] { return limit }
        guard let points = diffusion[kind], let first = points.first, let last = points.last else { return nil }
        let area = diffusionArea ?? 0
        guard area > first.diffusionArea else { return first.ratio }
        guard let next = points.firstIndex(where: { $0.diffusionArea >= area }) else { return last.ratio }
        let low = points[next - 1], high = points[next]
        return low.ratio + (high.ratio - low.ratio) * (area - low.diffusionArea) / (high.diffusionArea - low.diffusionArea)
    }
}
