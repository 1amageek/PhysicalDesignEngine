import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// One change of the reference state with the exact set of checks that must reject it.
struct Defect: Sendable, CustomTestStringConvertible {
    let name: String
    let violated: Set<CheckName>
    let apply: @Sendable (inout PhysicalState) -> Void

    init(_ name: String, _ violated: Set<CheckName>, _ apply: @escaping @Sendable (inout PhysicalState) -> Void) {
        self.name = name
        self.violated = violated
        self.apply = apply
    }

    var testDescription: String { name }

    private static func fill(_ rects: Rect...) -> @Sendable (inout PhysicalState) -> Void {
        { $0.fill = rects.map { LayerRect("m2", $0) } }
    }

    /// Adds metal of the net `out` as horizontal wires on m2.
    private static func out(_ rects: Rect...) -> @Sendable (inout PhysicalState) -> Void {
        { state in
            let index = state.nets.firstIndex { $0.name == "out" }!
            state.nets[index].wires += rects.map {
                .init(layer: "m2", from: Point($0.x0, ($0.y0 + $0.y1) / 2), to: Point($0.x1, ($0.y0 + $0.y1) / 2),
                      width: $0.y1 - $0.y0, fromExtension: 0, toExtension: 0)
            }
        }
    }

    private static func via(_ cuts: [Rect], metal: Rect = Rect(-50, -50, 50, 50)) -> @Sendable (inout PhysicalState) -> Void {
        { state in
            state.viaDefinitions = [ReferenceDesign.via("X", cuts: cuts, metal: metal)]
            state.nets[state.nets.firstIndex { $0.name == "out" }!].vias[0].definition = "X"
        }
    }

    private static func cell(_ master: String, _ x: Int64, _ orientation: Orientation = .n,
                             reason: String = "gap") -> PhysicalState.Instance {
        .init(name: "x\(x)", master: master, pose: .init(at: Point(x, 0), orientation: orientation), origin: .physicalOnly,
              reason: reason)
    }

    private static func insertBuffer(_ master: String = "BUF", parent: String) -> @Sendable (inout PhysicalState) -> Void {
        { state in
            state.instances.append(.init(name: "b1", master: master, pose: .init(at: Point(600, 0), orientation: .n),
                                         origin: .buffer, reason: "repair"))
            let index = state.nets.firstIndex { $0.name == "n1" }!
            state.nets[index] = .init(name: "n1", terminals: [.pin(instance: "u1", pin: "Y"), .pin(instance: "b1", pin: "A")],
                                      state: .unrouted)
            state.nets.append(.init(name: "n1_b", terminals: [.pin(instance: "b1", pin: "Y"), .pin(instance: "u2", pin: "A")],
                                    parent: parent, state: .unrouted))
        }
    }

    /// Gives the net `n1` a rule for its layer and changes its wire.
    private static func ruled(width: Int64 = 140, spacing: Int64 = 150, wire: PhysicalState.Wire? = nil,
                              _ change: @escaping @Sendable (inout PhysicalState) -> Void = { _ in }) -> @Sendable (inout PhysicalState) -> Void {
        { state in
            let index = state.nets.firstIndex { $0.name == "n1" }!
            state.wireRules = [.init(name: "wide", layers: [.init(layer: "m1", width: width, spacing: spacing)])]
            state.nets[index].rule = "wide"
            state.nets[index].wires = [wire ?? .init(layer: "m1", from: Point(500, 450), to: Point(1100, 450), width: 140, fromExtension: 0, toExtension: 0)]
            change(&state)
        }
    }

    /// Metal of the net `VGND` between its rail and the wire of `n1`, which ends 380 above the die edge of the cells.
    private static func shield(_ rects: Rect...) -> @Sendable (inout PhysicalState) -> Void {
        { $0.supplyNets[0].shields = [.init(net: "n1", shapes: rects.map { LayerRect("m1", $0) }, vias: [])] }
    }

    private static func add(_ master: String, _ x: Int64) -> @Sendable (inout PhysicalState) -> Void {
        { $0.instances.append(cell(master, x)) }
    }

    private static func region(_ name: String, _ rect: Rect, _ instances: String...) -> PhysicalState.Region {
        .init(name: name, rects: [rect], instances: instances)
    }

    /// Legal states next to each rule limit.
    static let legal: [Defect] = [
        Defect("reference", []) { _ in },
        Defect("corner distance above the limit", [], fill(Rect(500, 300, 700, 500), Rect(775, 575, 975, 775))),
        Defect("width equal to the wide limit", [], fill(Rect(400, 200, 700, 600), Rect(800, 200, 900, 600))),
        // The inner corners of the step are 60 and 80 apart, which is exactly the width.
        Defect("step whose corners keep the width", [], out(Rect(1290, 420, 1490, 620))),
        Defect("wide metal at the wide distance", [], fill(Rect(400, 200, 800, 600), Rect(1000, 200, 1100, 600))),
        Defect("hole above the limit", [], out(Rect(1350, 0, 1600, 100), Rect(1350, 250, 1600, 350), Rect(1500, 0, 1600, 350))),
        Defect("buffer", [], insertBuffer(parent: "n1")),
        Defect("tap that covers the row", []) { state in
            state.tapRule = .init(master: "TAP", distance: 1700)
            state.instances.append(cell("TAP", 1700))
        },
        Defect("tap that covers every site without a blockage", []) { state in
            state.tapRule = .init(master: "TAP", distance: 1600)
            state.blockages = [.init(layer: nil, rect: Rect(-100, 500, 1, 600))]
            state.instances.append(cell("TAP", 1700))
        },
        // The space at (1600, 200) lies in the concave corner of the wire.
        Defect("wire with two bends", [], out(Rect(1300, 100, 1600, 200), Rect(1500, 100, 1600, 350), Rect(1500, 250, 1750, 350), Rect(1650, 250, 1750, 800))),
        Defect("cut in a cell at the distance of the layer", [], add("CUT_FAR", 1400)),
        Defect("wide pin at the wide distance", []) { state in
            state.instances.append(cell("WIDE", 600))
            state.fill = [LayerRect("m2", Rect(300, 300, 400, 700))]
        },
        Defect("wire with its rule", [], ruled()),
        Defect("tapered wire of a net with a rule", [], ruled(wire: .init(layer: "m1", from: Point(500, 450), to: Point(1100, 450), width: 100, fromExtension: 0, toExtension: 0, role: .taper))),
        // The metal above the wire is exactly 150 away.
        Defect("metal at the distance of the rule", [], ruled { $0.fill = [LayerRect("m1", Rect(700, 670, 900, 770))] }),
        Defect("rule for another layer", [], ruled { state in
            state.wireRules[0].layers[0].layer = "m2"
        }),
        // The foot of the shield stands on the rail. The shield is closer to its wire than other metal can be.
        Defect("shield inside the distance of the rule", [], ruled { shield(Rect(700, 50, 800, 260), Rect(700, 160, 900, 260))(&$0) }),
        Defect("region with its cell", []) { $0.regions = [region("A", Rect(1000, 0, 1400, 1000), "u2")] },
    ]

    static let defective: [Defect] = [
        Defect("wire over a pin of another net", [.shorts]) { $0.nets[0].wires[0].to.x = 500 },
        Defect("two nets with the same name", [.structure, .netState]) { state in
            state.nets.append(.init(name: "n1", terminals: [], state: .unrouted))
        },
        Defect("metal closer than the limit", [.metalSpacing]) { $0.fill = [LayerRect("m1", Rect(600, 550, 900, 650))] },
        Defect("corner distance below the limit", [.metalSpacing], fill(Rect(500, 300, 700, 500), Rect(770, 570, 970, 770))),
        Defect("wide metal at the narrow distance", [.metalSpacing], fill(Rect(400, 200, 800, 600), Rect(950, 200, 1050, 600))),
        Defect("notch in one net", [.metalSpacing], out(Rect(1350, 0, 1550, 100), Rect(1350, 150, 1550, 250))),
        Defect("narrow metal", [.wireWidth], fill(Rect(500, 300, 590, 700))),
        Defect("step whose corners are too close", [.wireWidth], out(Rect(1295, 420, 1495, 620))),
        Defect("neck between wide parts", [.wireWidth], out(Rect(1340, 490, 1540, 690))),
        Defect("small area", [.metalArea], fill(Rect(500, 300, 600, 400))),
        Defect("small hole", [.enclosedArea],
               out(Rect(1350, 0, 1560, 100), Rect(1350, 220, 1560, 320), Rect(1460, 0, 1560, 320))),
        Defect("small cut", [.cutSize], via([Rect(-20, -20, 20, 20)])),
        Defect("close cuts", [.cutSpacing],
               via([Rect(-25, -75, 25, -25), Rect(-25, 25, 25, 75)], metal: Rect(-50, -100, 50, 100))),
        Defect("cut outside its metal", [.cutEnclosure], via([Rect(10, -25, 60, 25)])),
        Defect("off-grid metal", [.manufacturingGrid], fill(Rect(501, 300, 701, 500))),
        Defect("metal outside the die", [.containment], fill(Rect(2100, 300, 2300, 500))),
        Defect("recorded connection without metal", [.netState]) { $0.nets[1].wires = [] },
        Defect("metal that no terminal reaches", [.netState]) { state in
            state.nets[1].wires.append(.init(layer: "m2", from: Point(500, 300), to: Point(500, 700), width: 100,
                                             fromExtension: 0, toExtension: 0))
        },
        Defect("wire without the width of its rule", [.wireRules], ruled(width: 150)),
        Defect("metal closer than the rule", [.wireRules], ruled { $0.fill = [LayerRect("m1", Rect(700, 665, 900, 765))] }),
        Defect("shield of another net inside the distance of the rule", [.wireRules], ruled { state in
            shield(Rect(700, 50, 800, 260), Rect(700, 160, 900, 260))(&state)
            state.supplyNets[0].shields[0].net = "in"
        }),
        Defect("taper on a net without a rule", [.wireRules]) { $0.nets[1].wires[0].role = .taper },
        Defect("taper with another width", [.wireRules], ruled(wire: .init(layer: "m1", from: Point(500, 450), to: Point(1100, 450), width: 140, fromExtension: 0, toExtension: 0, role: .taper))),
        Defect("net with an unknown rule", [.structure]) { $0.nets[1].rule = "wide" },
        Defect("two rules with one name", [.structure], ruled { $0.wireRules.append($0.wireRules[0]) }),
        Defect("rule for a layer of cuts", [.structure], ruled { $0.wireRules[0].layers.append(.init(layer: "v1", width: 50, spacing: 60)) }),
        Defect("shield of an unknown net", [.structure]) { state in
            shield(Rect(700, 50, 800, 260))(&state)
            state.supplyNets[0].shields[0].net = "none"
        },
        Defect("shield that nothing connects", [.supplyConnection], ruled { shield(Rect(700, 160, 900, 260))(&$0) }),
        Defect("shield that touches its wire", [.shorts], ruled { shield(Rect(700, 50, 800, 400))(&$0) }),
        Defect("no supply source", [.supplyConnection]) { $0.supplyNets[0].sources = [] },
        Defect("rail that misses a cell", [.supplyConnection]) { $0.supplyNets[1].shapes[0].rect = Rect(0, 950, 900, 1050) },
        Defect("other master", [.designCorrespondence]) { $0.instances[0].master = "INV2" },
        Defect("lost connection", [.designCorrespondence, .shorts]) { $0.nets[0].terminals.removeLast() },
        Defect("buffer with a wrong parent", [.designCorrespondence], insertBuffer(parent: "in")),
        Defect("inserted cell that is no buffer", [.designCorrespondence], insertBuffer("INV", parent: "n1")),
        Defect("inserted cell without a reason", [.designCorrespondence]) { $0.instances.append(cell("GAP", 1500, reason: "")) },
        Defect("overlap", [.cellLegality]) { $0.instances.append(cell("GAP", 300)) },
        Defect("cell between sites", [.cellLegality]) { $0.instances.append(cell("GAP", 1550)) },
        Defect("orientation of another row", [.cellLegality]) { $0.instances.append(cell("GAP", 1500, .fs)) },
        Defect("tap too far from a row end", [.tapDistance]) { state in
            state.tapRule = .init(master: "TAP", distance: 1600)
            state.instances.append(cell("TAP", 1700))
        },
        Defect("shapes that share one corner", [.metalSpacing, .netState], out(Rect(1350, 500, 1550, 600))),
        Defect("wire that meets itself in one corner", [.metalSpacing],
               out(Rect(1350, 200, 1550, 300), Rect(1450, 200, 1550, 600), Rect(1350, 500, 1550, 600))),
        Defect("wide pin at the narrow distance", [.metalSpacing]) { state in
            state.instances.append(cell("WIDE", 600))
            state.fill = [LayerRect("m2", Rect(350, 300, 450, 700))]
        },
        Defect("cut close to a cut of an obstruction", [.cutSpacing], add("CUT_NEAR", 1400)),
        Defect("cut close to a cut of a pin", [.cutSpacing], add("CUT_PIN", 1400)),
        Defect("cut closer than the obstruction states", [.cutSpacing], add("CUT_STATED", 1400)),
        Defect("cut close to a blockage of its layer", [.cutSpacing]) { $0.blockages = [.init(layer: "v1", rect: Rect(1340, 425, 1390, 475))] },
        Defect("via with exchanged layers", [.structure]) { state in
            let metal = Rect(-50, -50, 50, 50)
            state.viaDefinitions = [.init(name: "X", lower: LayerRect("m2", metal), cutLayer: "v1", cuts: [Rect(-25, -25, 25, 25)],
                                          upper: LayerRect("m1", metal))]
            state.nets[state.nets.firstIndex { $0.name == "out" }!].vias[0].definition = "X"
        },
        Defect("via outside the die", [.containment, .metalArea]) { state in
            state.nets[state.nets.firstIndex { $0.name == "out" }!].vias.append(.init(definition: "V", at: Point(1300, -200)))
        },
        Defect("supply source outside the die", [.containment]) { $0.supplyNets[0].sources.append(LayerRect("m1", Rect(-300, -50, 100, 50))) },
        Defect("tracks outside the die", [.containment]) { $0.tracks = [.init(layer: "m1", axis: .y, start: 0, step: 200, count: 100)] },
        Defect("tracks without a step", [.structure]) { $0.tracks = [.init(layer: "m1", axis: .y, start: 0, step: 0, count: 2)] },
        Defect("blockage outside the die", [.containment]) { $0.blockages = [.init(layer: nil, rect: Rect(1500, 0, 2300, 1000))] },
        Defect("domain outside the die", [.containment]) { $0.domains[0].region = Rect(0, 0, 2000, 1300) },
        Defect("cell outside the first of its regions", [.containment]) { state in
            state.regions = [region("A", Rect(700, 0, 800, 1000), "u1"), region("B", Rect(200, 0, 600, 1000), "u1")]
        },
        Defect("cell inside the region of others", [.containment]) { $0.regions = [region("A", Rect(1300, 0, 1500, 1000))] },
        Defect("net without terminals that the design does not have", [.designCorrespondence]) { state in
            state.nets.append(.init(name: "extra", terminals: [], state: .connected))
        },
    ]
}
