import PhysicalDesignModel

/// A hand-drawn legal state of two inverters. No constructor takes part in it.
public enum ReferenceDesign {
    public static let rules: ProcessRules = {
        func metal(_ name: String, _ direction: ProcessRules.Layer.Direction) -> ProcessRules.Layer {
            .init(name: name, kind: .routing, direction: direction, pitch: Point(200, 200), offset: Point(100, 100), width: 100, parallelRunLengths: [0],
                  spacingRows: [.init(width: 0, spacings: [100]), .init(width: 300, spacings: [200])],
                  minimumArea: 20_000, minimumEnclosedArea: 20_000)
        }
        let cut = ProcessRules.Layer(name: "v1", kind: .cut, width: 50, spacingRows: [.init(width: 0, spacings: [60])],
                                     enclosures: [.init(side: .below, first: 10, second: 20),
                                                  .init(side: .above, first: 10, second: 20)])
        func master(_ name: String, _ kind: ProcessRules.Master.Class, width: Int64,
                    pins: [ProcessRules.Master.Pin], obstructions: [ProcessRules.Master.Obstruction] = []) -> ProcessRules.Master {
            .init(name: name, kind: kind, width: width, height: 1000, site: "unit", isSymmetricAboutX: true,
                  isSymmetricAboutY: true, isSymmetricUnderRotation: false, pins: pins, obstructions: obstructions,
                  layoutCell: name, layoutOrigin: Point(0, 0))
        }
        let pins: [ProcessRules.Master.Pin] = [
            .init(name: "A", direction: .input, use: .signal, shapes: [LayerRect("m1", Rect(50, 400, 150, 500))]),
            .init(name: "Y", direction: .output, use: .signal, shapes: [LayerRect("m1", Rect(250, 400, 350, 500))]),
            .init(name: "VN", direction: .bidirectional, use: .ground, shapes: [LayerRect("m1", Rect(0, -50, 400, 50))]),
            .init(name: "VP", direction: .bidirectional, use: .power, shapes: [LayerRect("m1", Rect(0, 950, 400, 1050))]),
        ]
        let masters = [master("INV", .core, width: 400, pins: pins), master("INV2", .core, width: 400, pins: pins),
                       master("BUF", .core, width: 400, pins: pins), master("GAP", .spacer, width: 100, pins: []), master("TAP", .wellTap, width: 100, pins: []),
                       // Cells with cuts at different distances from their left edge, and a wide pin drawn in narrow pieces.
                       master("CUT_NEAR", .spacer, width: 100, pins: [], obstructions: [.init(LayerRect("v1", Rect(-35, 425, 15, 475)))]),
                       master("CUT_FAR", .spacer, width: 100, pins: [], obstructions: [.init(LayerRect("v1", Rect(0, 425, 50, 475)))]),
                       master("CUT_STATED", .spacer, width: 100, pins: [],
                              obstructions: [.init(LayerRect("v1", Rect(0, 425, 50, 475)), condition: .minimumSpacing(80))]),
                       master("CUT_PIN", .spacer, width: 100, pins: [
                           .init(name: "P", direction: .input, use: .signal, shapes: [LayerRect("v1", Rect(-35, 425, 15, 475))])]),
                       master("WIDE", .spacer, width: 400, pins: [
                           .init(name: "P", direction: .input, use: .signal,
                                 shapes: (0..<4).map { LayerRect("m2", Rect($0 * 100, 300, $0 * 100 + 100, 700)) })])]
        return ProcessRules(
            databaseUnitsPerMicron: 1000, manufacturingGrid: 5, layers: [metal("m1", .horizontal), cut, metal("m2", .vertical)],
            sites: ["unit": .init(name: "unit", width: 100, height: 1000)], vias: ["V": via("V", cuts: [Rect(-25, -25, 25, 25)])],
            viaRules: ["VR": .init(name: "VR", lower: "m1", cut: "v1", upper: "m2", lowerEnclosure: Point(20, 10),
                                   upperEnclosure: Point(10, 20), cutRect: Rect(-25, -25, 25, 25), cutPitch: Point(110, 110))], masters: Dictionary(uniqueKeysWithValues: masters.map { ($0.name, $0) }), statements: [])
    }()

    public static let design = MappedDesign(
        name: "pair",
        ports: [.init(name: "in", direction: .input, net: "in"), .init(name: "out", direction: .output, net: "out")],
        instances: [.init(name: "u1", master: "INV", connections: ["A": "in", "Y": "n1"]),
                    .init(name: "u2", master: "INV", connections: ["A": "n1", "Y": "out"])])

    public static let state: PhysicalState = {
        func wire(_ layer: String, _ from: Point, _ to: Point) -> PhysicalState.Wire {
            .init(layer: layer, from: from, to: to, width: 100, fromExtension: 0, toExtension: 0)
        }
        let rails = [("VGND", PhysicalState.SupplyNet.Use.ground, Int64(0)), ("VPWR", .power, 1000)].map { name, use, y in
            PhysicalState.SupplyNet(name: name, use: use, sources: [LayerRect("m1", Rect(0, y - 50, 100, y + 50))],
                                    shapes: [.init(layer: "m1", rect: Rect(0, y - 50, 2000, y + 50), role: .rail)], vias: [])
        }
        return PhysicalState(
            designName: "pair", databaseUnitsPerMicron: 1000, die: Rect(-200, -200, 2200, 1200), core: Rect(0, 0, 2000, 1000),
            rows: [.init(name: "R0", site: "unit", origin: Point(0, 0), orientation: .n, count: 20)],
            instances: [.init(name: "u1", master: "INV", pose: .init(at: Point(200, 0), orientation: .n)),
                        .init(name: "u2", master: "INV", pose: .init(at: Point(1000, 0), orientation: .n))],
            ports: [.init(name: "in", direction: .input, shapes: [LayerRect("m1", Rect(-200, 400, 0, 500))]),
                    .init(name: "out", direction: .output, shapes: [LayerRect("m2", Rect(1250, -200, 1350, 0))])],
            nets: [
                .init(name: "in", terminals: [.port("in"), .pin(instance: "u1", pin: "A")], state: .connected,
                      wires: [wire("m1", Point(-200, 450), Point(300, 450))]),
                .init(name: "n1", terminals: [.pin(instance: "u1", pin: "Y"), .pin(instance: "u2", pin: "A")], state: .connected,
                      wires: [wire("m1", Point(500, 450), Point(1100, 450))]),
                .init(name: "out", terminals: [.port("out"), .pin(instance: "u2", pin: "Y")], state: .connected,
                      wires: [wire("m2", Point(1300, 500), Point(1300, -200)),
                              // The pin alone is smaller than the minimum area of metal with a via.
                              wire("m1", Point(1250, 450), Point(1450, 450))],
                      vias: [.init(definition: "V", at: Point(1300, 450))]),
            ],
            domains: [.init(name: "core", region: Rect(0, 0, 2000, 1000), pinNets: ["VN": "VGND", "VP": "VPWR"])],
            supplyNets: rails)
    }()

    public static func via(_ name: String, cuts: [Rect], metal: Rect = Rect(-50, -50, 50, 50)) -> ViaDefinition {
        .init(name: name, lower: LayerRect("m1", metal), cutLayer: "v1", cuts: cuts, upper: LayerRect("m2", metal))
    }
}
