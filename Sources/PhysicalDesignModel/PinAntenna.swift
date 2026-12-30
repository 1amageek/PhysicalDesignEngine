/// The areas inside a cell that the antenna ratios of a connected net depend on.
///
/// Areas are in square microns.
public struct PinAntenna: Sendable, Hashable {
    /// One value for each named layer, or one for all layers.
    public struct Values: Sendable, Hashable {
        public var common: Double?
        public var layers: [String: Double]
        public init(common: Double? = nil, layers: [String: Double] = [:]) {
            self.common = common
            self.layers = layers
        }
        public var isEmpty: Bool { common == nil && layers.isEmpty }
    }

    /// Gate area that is connected to the pin on a layer.
    public var gateAreas: [AntennaRules.Oxide: Values]
    /// Diffusion area that is connected to the pin on a layer.
    public var diffusionArea: Values
    /// Conductor area inside the cell, without the shapes of the pin.
    public var metalArea: Values
    public var metalSideArea: Values
    public var cutArea: Values
    /// The largest cumulative ratio inside the cell on each layer, without the shapes of the pin.
    public var metalRatios: [AntennaRules.Oxide: [String: Double]]
    public var metalSideRatios: [AntennaRules.Oxide: [String: Double]]
    public var cutRatios: [AntennaRules.Oxide: [String: Double]]

    public init(gateAreas: [AntennaRules.Oxide: Values] = [:], diffusionArea: Values = Values(), metalArea: Values = Values(),
                metalSideArea: Values = Values(), cutArea: Values = Values(), metalRatios: [AntennaRules.Oxide: [String: Double]] = [:],
                metalSideRatios: [AntennaRules.Oxide: [String: Double]] = [:], cutRatios: [AntennaRules.Oxide: [String: Double]] = [:]) {
        self.gateAreas = gateAreas
        self.diffusionArea = diffusionArea
        self.metalArea = metalArea
        self.metalSideArea = metalSideArea
        self.cutArea = cutArea
        self.metalRatios = metalRatios
        self.metalSideRatios = metalSideRatios
        self.cutRatios = cutRatios
    }
}
