import Foundation
import GDSII
import LayoutIR
import OASIS
import PhysicalDesignModel
@testable import PhysicalDesignInterchange
import PhysicalDesignTestSupport
import Testing

@Suite struct StreamWriterTests {
    private static let layers: [StreamWriter.LayerMapping] = [
        .init(layer: "m1", drawing: .init(layer: 1, datatype: 0), pin: .init(layer: 1, datatype: 1), label: .init(layer: 1, datatype: 2)),
        .init(layer: "v1", drawing: .init(layer: 2, datatype: 0)),
        .init(layer: "m2", drawing: .init(layer: 3, datatype: 0), pin: .init(layer: 3, datatype: 1), label: .init(layer: 3, datatype: 2)),
    ]

    private func layouts() throws -> Data {
        let cells = ["INV", "SUB", "UNUSED"].map { name in
            IRCell(name: name, elements: name == "INV" ? [
                .cellRef(IRCellRef(cellName: "SUB", origin: IRPoint(x: 0, y: 0))),
                .text(IRText(layer: 9, texttype: 0, transform: IRTransform(angle: 90), position: IRPoint(x: 5, y: 7), string: "cell")),
            ] : [])
        }
        return try GDSLibraryWriter.write(IRLibrary(name: "cells", databaseUnitScale: .init(databaseUnitsPerMicrometer: 1000), cells: cells))
    }

    @Test(arguments: [StreamWriter.Format.gdsii, .oasis]) func streamHoldsEveryShapeAndName(_ format: StreamWriter.Format) throws {
        let writer = try StreamWriter(format: format, layers: Self.layers, rules: ReferenceDesign.rules, budget: .ample)
        let data = try writer.write(ReferenceDesign.state, layouts: [try layouts()])
        let library = try format == .gdsii ? GDSLibraryReader.read(data) : OASISLibraryReader.read(data)
        #expect(Set(library.cells.map(\.name)) == ["INV", "SUB", "pair"])
        let top = try #require(library.cell(named: "pair"))
        var shapes: [String: Int] = [:], names: Set<String> = [], references = 0
        for element in top.elements {
            switch element {
            case .boundary(let shape): shapes["\(shape.layer)/\(shape.datatype)", default: 0] += 1
            case .text(let text): names.insert(text.string)
            case .cellRef: references += 1
            case .path, .via, .arrayRef: Issue.record("unexpected element")
            }
        }
        // m1: 2 rails, 3 wires, 1 via metal, 1 port. m2: 1 wire, 1 via metal, 1 port.
        #expect(shapes == ["1/0": 7, "2/0": 1, "3/0": 3, "1/1": 3, "3/1": 1])
        #expect(names == ["in", "out", "n1", "VGND", "VPWR"])
        #expect(references == 2)
        #expect(try writer.write(ReferenceDesign.state, layouts: [try layouts()]) == data)
        if format == .gdsii { #expect(top.createdAt?.year == 1970 && top.modifiedAt == top.createdAt) }
    }

    /// A shield is metal of the chip like every other supply shape.
    @Test func streamHoldsTheShields() throws {
        func count(_ state: PhysicalState) throws -> Int {
            let writer = try StreamWriter(format: .gdsii, layers: Self.layers, rules: ReferenceDesign.rules, budget: .ample)
            return try #require(try GDSLibraryReader.read(writer.write(state, layouts: [try layouts()])).cell(named: "pair")).elements.count
        }
        var state = ReferenceDesign.state
        let before = try count(state)
        state.supplyNets[0].shields = [.init(net: "n1", shapes: [LayerRect("m2", Rect(0, 0, 100, 400))], vias: [.init(definition: "V", at: Point(50, 50))])]
        // One strip, and two pads with one cut.
        #expect(try count(state) == before + 4)
    }

    @Test(arguments: Orientation.allCases) func streamTransformMatchesTheOrientation(_ orientation: Orientation) {
        let transform = StreamWriter.transform(orientation)
        func stream(_ point: Point) -> Point {
            var x = point.x, y = transform.mirrorX ? -point.y : point.y
            for _ in 0..<Int(transform.angle / 90) { (x, y) = (-y, x) }
            return Point(x, y)
        }
        let origin = orientation.apply(Point(0, 0), width: 30, height: 100)
        for point in [Point(30, 0), Point(0, 100), Point(7, 11)] {
            let placed = orientation.apply(point, width: 30, height: 100)
            #expect(stream(point) == Point(placed.x - origin.x, placed.y - origin.y))
        }
    }

    @Test func incompleteStreamsAreRefused() throws {
        func code(_ change: (inout PhysicalState) -> Void = { _ in }, layers: [StreamWriter.LayerMapping] = Self.layers,
                  layouts: [Data]? = nil) throws -> String? {
            var state = ReferenceDesign.state
            change(&state)
            do {
                _ = try StreamWriter(format: .gdsii, layers: layers, rules: ReferenceDesign.rules, budget: .ample)
                    .write(state, layouts: try layouts ?? [self.layouts()])
                return nil
            } catch let refusal as Refusal { return refusal.code }
        }
        #expect(try code() == nil)
        #expect(try code({ $0.instances[0].pose = nil }) == "unplaced_instance")
        #expect(try code({ $0.instances[0].master = "GAP" }) == "missing_cell_layout")
        #expect(try code(layers: Array(Self.layers.dropLast())) == "unmapped_layer")
        #expect(try code(layers: Self.layers + [Self.layers[0]]) == "repeated_layer_mapping")
        #expect(try code(layouts: []) == "missing_cell_layouts")
        #expect(try code(layouts: [Data("text".utf8)]) == "invalid_cell_layout")
    }

    /// A limit that ends any phase is reported as itself, never as a fault of the input.
    @Test(arguments: [StreamWriter.Format.gdsii, .oasis]) func everyPhaseEndsAtTheLimit(_ format: StreamWriter.Format) throws {
        func write(_ budget: ExecutionBudget) throws {
            _ = try StreamWriter(format: format, layers: Self.layers, rules: ReferenceDesign.rules, budget: budget)
                .write(ReferenceDesign.state, layouts: [try layouts()])
        }
        let complete = ExecutionBudget.ample
        try write(complete)
        for limit in 0..<complete.usedWork {
            #expect(throws: ExecutionBudget.Exhausted.self) { try write(.init(.init(seconds: 300, work: limit, memoryBytes: 8_000_000_000))) }
        }
    }
}
