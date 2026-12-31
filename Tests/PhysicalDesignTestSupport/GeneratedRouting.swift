import PhysicalDesignModel

/// Placed designs without wires on three metals of the reference process.
public enum GeneratedRouting {
    /// The reference process with a third metal and an antenna cell that has a large diffusion.
    ///
    /// - Parameter limit: The largest ratio of metal to gate area on each layer. Input pins then have a gate of 0.01 square microns.
    public static func rules(antenna limit: Double? = nil) -> ProcessRules {
        var rules = ReferenceDesign.rules, cut = rules.layers[1], metal = rules.layers[0]
        (cut.name, metal.name) = ("v2", "m3")
        rules.layers += [cut, metal]
        let pad = Rect(-50, -50, 50, 50)
        rules.vias["W"] = .init(name: "W", lower: LayerRect("m2", pad), cutLayer: "v2", cuts: [Rect(-25, -25, 25, 25)], upper: LayerRect("m3", pad))
        rules.masters["DIODE"] = .init(name: "DIODE", kind: .antenna, width: 200, height: 1000, site: "unit", isSymmetricAboutX: true, isSymmetricAboutY: true,
                                       isSymmetricUnderRotation: false,
                                       pins: [.init(name: "D", direction: .input, use: .signal, shapes: [LayerRect("m1", Rect(50, 400, 150, 500))],
                                                    antenna: PinAntenna(diffusionArea: .init(common: 10)))],
                                       obstructions: [], layoutCell: "DIODE", layoutOrigin: Point(0, 0))
        guard let limit else { return rules }
        for index in rules.layers.indices where rules.layers[index].kind == .routing {
            rules.layers[index].thickness = 0.2
            rules.layers[index].antenna = [.oxide1: .init(plain: [.area: limit], diffusion: [.area: [.init(diffusionArea: 0, ratio: limit), .init(diffusionArea: 1, ratio: 1e6)]])]
        }
        for name in ["INV", "BUF"] {
            for index in rules.masters[name]!.pins.indices where rules.masters[name]!.pins[index].name == "A" {
                rules.masters[name]!.pins[index].antenna = PinAntenna(gateAreas: [.oxide1: .init(common: 0.01)])
            }
        }
        return rules
    }

    /// Returns rows of the reference site with tracks on all three layers.
    public static func state(rows: Int, sites: Int64, _ instances: [PhysicalState.Instance], _ nets: [PhysicalState.Net]) -> PhysicalState {
        var state = GeneratedPlacement.state(rows: rows, sites: sites, instances: instances, nets: nets)
        state.tracks.append(.init(layer: "m3", axis: .y, start: 100, step: 200, count: Int64(rows) * 5))
        return state.canonical()
    }

    public static func cell(_ name: String, _ x: Int64, row: Int64 = 0) -> PhysicalState.Instance {
        .init(name: name, master: "INV", pose: .init(at: Point(x, row * 1000), orientation: row % 2 == 0 ? .n : .fs))
    }

    /// Returns cells on two of five sites. Every pin belongs to at most one net.
    ///
    /// Each net has two to four pins within one row and three columns. The first `longNets` ones instead have four to nine
    /// pins anywhere in the design.
    public static func random(cells: Int, seed: UInt64, longNets: Int = 0) -> PhysicalState {
        var generator = SeededGenerator(seed: seed)
        let rows = Int((Double(cells) / 2).squareRoot().rounded(.up)), columns = (cells + rows - 1) / rows
        let instances = (0..<cells).map { cell("c\($0)", Int64($0 % columns) * 1000 + Int64.random(in: 0...5, using: &generator) * 100, row: Int64($0 / columns)) }
        var isFree = Array(repeating: true, count: cells), nets: [PhysicalState.Net] = []
        for driver in 0..<cells {
            let row = driver / columns, column = driver % columns, isLong = driver < longNets
            let near = isLong ? (0..<cells).filter { $0 != driver && isFree[$0] } : (max(0, row - 1)...min(rows - 1, row + 1)).flatMap { line in (max(0, column - 3)...min(columns - 1, column + 3)).map { line * columns + $0 } }
                .filter { $0 < cells && $0 != driver && isFree[$0] }
            let loads = near.shuffled(using: &generator).prefix(Int.random(in: isLong ? 3...8 : 1...3, using: &generator))
            guard !loads.isEmpty else { continue }
            for load in loads { isFree[load] = false }
            nets.append(.init(name: "n\(driver)", terminals: [.pin(instance: "c\(driver)", pin: "Y")] + loads.sorted().map { .pin(instance: "c\($0)", pin: "A") }, state: .unrouted))
        }
        return state(rows: rows, sites: Int64(columns) * 10, instances, nets)
    }
}
