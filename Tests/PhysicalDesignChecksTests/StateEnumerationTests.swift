import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct StateEnumerationTests {
    /// A state with at least one value in every collection.
    private var full: PhysicalState {
        var state = ReferenceDesign.state
        let shape = LayerRect("m1", Rect(1, 2, 3, 4))
        state.tracks = [.init(layer: "m1", axis: .x, start: 1, step: 2, count: 3)]
        state.routingCells = [.init(axis: .x, start: 1, step: 2, count: 3)]
        state.regions = [.init(name: "r", rects: [shape.rect], instances: ["u1"])]
        state.blockages = [.init(layer: "m1", rect: shape.rect)]
        state.tapRule = .init(master: "TAP", distance: 5)
        state.nets[0].patches = [shape]
        state.nets[0].vias = [.init(definition: "V", at: Point(1, 2))]
        state.supplyNets[0].vias = [.init(definition: "V", at: Point(1, 2))]
        state.wireRules = [.init(name: "w", layers: [.init(layer: "m1", width: 7, spacing: 8)])]
        state.supplyNets[0].shields = [.init(net: "n1", shapes: [shape], vias: [.init(definition: "V", at: Point(1, 2))])]
        state.viaDefinitions = [ReferenceDesign.via("X", cuts: [shape.rect])]
        state.fill = [shape]
        return state
    }

    private func numbers(_ value: Any, _ path: String, _ empty: inout [String]) -> [Int64] {
        if let number = value as? Int64 { return [number] }
        if value is String { return [] }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .collection, mirror.children.isEmpty { empty.append(path) }
        return mirror.children.flatMap { numbers($0.value, "\(path).\($0.label ?? "")", &empty) }
    }

    @Test func enumerationContainsEveryNumber() {
        var empty: [String] = [], found: [Int64] = []
        let stored = Mirror(reflecting: full).children.flatMap { child -> [Int64] in
            var here: [String] = []
            defer { empty += here.filter { !$0.dropFirst().contains(".") } }
            return numbers(child.value, child.label ?? "", &here)
        }
        #expect(empty == [], "The state of this test has to fill every collection.")
        full.forEachNumber { value, _ in found.append(value) }
        #expect(found.sorted() == stored.sorted())
    }
}
