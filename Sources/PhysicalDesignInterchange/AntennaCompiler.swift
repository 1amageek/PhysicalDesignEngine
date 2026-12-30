import LEF
import PhysicalDesignModel
import TechIR

/// Converts the antenna statements of layers and pins.
///
/// A statement of the same kind and oxide replaces an earlier one, as the standard defines.
enum AntennaCompiler {
    static func rules(_ statements: [IRTechAntennaStatement]) -> [AntennaRules.Oxide: AntennaRules] {
        var result: [AntennaRules.Oxide: AntennaRules] = [:]
        var oxide = AntennaRules.Oxide.oxide1
        for statement in statements {
            switch statement {
            case .model(let model): oxide = self.oxide(model)
            case .ratio(let source, let value):
                let points: [AntennaRules.Point] = switch value {
                case .scalar(let ratio): [.init(diffusionArea: 0, ratio: ratio)]
                case .piecewiseLinear(let points): points.map { .init(diffusionArea: $0.diffusionAreaSquareMicrons, ratio: $0.ratio) }
                }
                let kind = kind(source)
                if source.isForDiffusion {
                    result[oxide, default: AntennaRules()].diffusion[kind] = points
                } else {
                    result[oxide, default: AntennaRules()].plain[kind] = points.first?.ratio
                }
            }
        }
        return result
    }

    static func pin(_ statements: [LEFPinAntennaStatement]) -> PinAntenna? {
        guard !statements.isEmpty else { return nil }
        var result = PinAntenna()
        var oxide = AntennaRules.Oxide.oxide1
        for statement in statements {
            switch statement {
            case .model(let model): oxide = self.oxide(model)
            case .value(let quantity, let value, let layer):
                func set(_ values: inout PinAntenna.Values) {
                    if let layer { values.layers[layer] = value } else { values.common = value }
                }
                switch quantity {
                case .gateArea: set(&result.gateAreas[oxide, default: .init()])
                case .diffusionArea: set(&result.diffusionArea)
                case .partialMetalArea: set(&result.metalArea)
                case .partialMetalSideArea: set(&result.metalSideArea)
                case .partialCutArea: set(&result.cutArea)
                // The codec refuses these without a layer.
                case .maximumAreaRatio: if let layer { result.metalRatios[oxide, default: [:]][layer] = value }
                case .maximumSideAreaRatio: if let layer { result.metalSideRatios[oxide, default: [:]][layer] = value }
                case .maximumCutRatio: if let layer { result.cutRatios[oxide, default: [:]][layer] = value }
                }
            }
        }
        return result
    }

    private static func oxide(_ model: IRTechAntennaStatement.Oxide) -> AntennaRules.Oxide {
        switch model {
        case .oxide1: .oxide1
        case .oxide2: .oxide2
        case .oxide3: .oxide3
        case .oxide4: .oxide4
        }
    }

    private static func kind(_ source: IRTechAntennaStatement.RatioKind) -> AntennaRules.Kind {
        switch source {
        case .area, .diffusionArea: .area
        case .cumulativeArea, .cumulativeDiffusionArea: .cumulativeArea
        case .sideArea, .diffusionSideArea: .sideArea
        case .cumulativeSideArea, .cumulativeDiffusionSideArea: .cumulativeSideArea
        }
    }
}
