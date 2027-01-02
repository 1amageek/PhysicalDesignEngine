import Foundation
import GDSII
import LayoutIR
import OASIS
import PhysicalDesignModel

/// Writes a placed state with its cell layouts as a layout stream.
public struct StreamWriter: Sendable {
    public enum Format: String, Sendable, Hashable, Codable { case gdsii, oasis }

    /// A layer and datatype number of a stream.
    public struct StreamLayer: Sendable, Hashable, Codable {
        public var layer: Int16
        public var datatype: Int16
        public init(layer: Int16, datatype: Int16) {
            self.layer = layer
            self.datatype = datatype
        }
    }

    /// The stream layers of one process layer.
    public struct LayerMapping: Sendable, Hashable, Codable {
        public var layer: String
        public var drawing: StreamLayer
        /// The layer that marks port shapes.
        public var pin: StreamLayer?
        /// The layer and text type of net and port names.
        public var label: StreamLayer?
        public init(layer: String, drawing: StreamLayer, pin: StreamLayer? = nil, label: StreamLayer? = nil) {
            self.layer = layer
            self.drawing = drawing
            self.pin = pin
            self.label = label
        }
    }

    private let format: Format
    private let layers: [String: LayerMapping]
    private let rules: ProcessRules
    private let budget: ExecutionBudget

    /// - Throws: `Refusal` when a process layer is mapped twice.
    public init(format: Format, layers: [LayerMapping], rules: ProcessRules, budget: ExecutionBudget) throws {
        var byName: [String: LayerMapping] = [:]
        for mapping in layers where byName.updateValue(mapping, forKey: mapping.layer) != nil {
            throw Refusal.input("repeated_layer_mapping", field: "parameters.layers", "Layer \(mapping.layer) is mapped twice.",
                                correction: "Map every process layer once.")
        }
        self.format = format
        self.layers = byName
        self.rules = rules
        self.budget = budget
    }

    /// Returns the stream bytes after they were read back and compared.
    ///
    /// - Parameter layouts: Streams that contain the layout cells of the placed masters.
    public func write(_ state: PhysicalState, layouts: [Data]) throws -> Data {
        let state = try state.canonical(budget.spend)
        if let instance = state.instances.first(where: { $0.pose == nil }) {
            throw Refusal(.inputContract, code: "unplaced_instance", subject: instance.name,
                          "A layout stream cannot represent an instance without a position.")
        }
        let libraries = try layouts.enumerated().map { try read($1, "parameters.layouts[\($0)]") }
        guard let scale = libraries.first?.databaseUnitScale else {
            throw Refusal.input("missing_cell_layouts", field: "parameters.layouts", "No cell layout is supplied.",
                                correction: "Supply the stream that contains the layouts of the placed cells.")
        }
        guard libraries.allSatisfy({ $0.databaseUnitScale == scale }),
              abs(scale.databaseUnitsPerMicrometer - Double(state.databaseUnitsPerMicron)) < 1e-6 else {
            throw Refusal.input("layout_database_unit", field: "parameters.layouts",
                                "A cell layout does not use \(state.databaseUnitsPerMicron) database units per micrometer.",
                                correction: "Supply cell layouts with the database unit of the technology view.")
        }
        let roots = Set(state.instances.compactMap { rules.masters[$0.master]?.layoutCell }).sorted()
        var cells = try closure(of: roots, in: libraries)
        guard !cells.contains(where: { $0.name == state.designName }) else {
            throw Refusal(.inputContract, code: "design_name_is_a_cell", subject: state.designName,
                          "A cell layout has the name of the design.")
        }
        if format == .oasis { cells = try cells.map(withoutTextOrientation) }
        cells.append(try topCell(state))
        // The codec would write the current time where a cell states none.
        if format == .gdsii { cells = cells.map(Self.withStatedTime) }
        let library = IRLibrary(name: state.designName, databaseUnitScale: scale, cells: cells,
                                createdAt: libraries[0].createdAt ?? Self.unstatedTime, modifiedAt: libraries[0].modifiedAt ?? Self.unstatedTime)
        let data = try format == .gdsii ? GDSLibraryWriter.write(library, progress: budget.spend) : OASISLibraryWriter.write(library, progress: budget.spend)
        let stored = try format == .gdsii ? GDSLibraryReader.read(data, progress: budget.spend) : OASISLibraryReader.read(data, progress: budget.spend)
        try compare(library, stored)
        return data
    }

    // MARK: Cell layouts

    /// Returns the format of a stream. Every OASIS stream starts with a fixed text.
    public static func format(of data: Data) -> Format {
        data.starts(with: Array("%SEMI-OASIS".utf8)) ? .oasis : .gdsii
    }

    private func read(_ data: Data, _ field: String) throws -> IRLibrary {
        do {
            return try Self.format(of: data) == .oasis ? OASISLibraryReader.read(data, progress: budget.spend) : GDSLibraryReader.read(data, progress: budget.spend)
        } catch where !ExecutionBudget.isEnd(error) {
            throw Refusal.input("invalid_cell_layout", field: field, "The cell layout cannot be read: \(error)",
                                correction: "Supply a GDSII or OASIS stream.")
        }
    }

    private func closure(of roots: [String], in libraries: [IRLibrary]) throws -> [IRCell] {
        var known: [String: IRCell] = [:]
        for library in libraries {
            for cell in library.cells {
                try budget.spend(cell.elements.count + 1)
                if let existing = known[cell.name], existing.elements != cell.elements {
                    throw Refusal.input("repeated_cell_layout", field: "parameters.layouts",
                                        "Two different layouts define \(cell.name).",
                                        correction: "Supply one layout for each cell.")
                }
                known[cell.name] = cell
            }
        }
        var found: Set<String> = []
        var pending = roots
        while let name = pending.popLast() {
            guard found.insert(name).inserted else { continue }
            guard let cell = known[name] else {
                throw Refusal.input("missing_cell_layout", field: "parameters.layouts", "No layout defines \(name).",
                                    correction: "Supply the layout of every placed cell.")
            }
            for element in cell.elements {
                try budget.spend()
                switch element {
                case .cellRef(let reference): pending.append(reference.cellName)
                case .arrayRef(let reference): pending.append(reference.cellName)
                case .boundary, .path, .via, .text: break
                }
            }
        }
        return found.sorted().compactMap { known[$0] }
    }

    /// The time of every record whose time no source states, so that equal inputs give equal bytes.
    private static let unstatedTime = IRDateTime(year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0)

    private static func withStatedTime(_ cell: IRCell) -> IRCell {
        var cell = cell
        cell.createdAt = cell.createdAt ?? unstatedTime
        cell.modifiedAt = cell.modifiedAt ?? cell.createdAt
        return cell
    }

    /// OASIS defines no orientation for names. Their strings, layers and positions stay.
    private func withoutTextOrientation(_ cell: IRCell) throws -> IRCell {
        var cell = cell
        cell.elements = try cell.elements.map { element in
            try budget.spend()
            guard case .text(var text) = element else { return element }
            text.transform = IRTransform()
            return .text(text)
        }
        return cell
    }

    // MARK: Top cell

    private func topCell(_ state: PhysicalState) throws -> IRCell {
        var elements: [IRElement] = []
        for instance in state.instances {
            try budget.spend()
            guard let pose = instance.pose, let master = rules.masters[instance.master] else {
                throw Refusal(.inputContract, code: "unknown_master", subject: instance.name,
                              "The process defines no master \(instance.master).")
            }
            elements.append(.cellRef(IRCellRef(cellName: master.layoutCell, origin: try origin(of: master, at: pose),
                                               transform: Self.transform(pose.orientation))))
        }
        let definitions = Dictionary((state.viaDefinitions + rules.vias.values).map { ($0.name, $0) },
                                     uniquingKeysWith: { first, _ in first })
        func add(_ vias: [PhysicalState.Via]) throws {
            for via in vias {
                try budget.spend()
                guard let definition = definitions[via.definition] else {
                    throw Refusal(.inputContract, code: "unknown_via", subject: via.definition, "The via has no definition.")
                }
                for metal in [definition.lower, definition.upper] {
                    elements.append(try shape(metal.rect.offset(by: via.at), try mapping(metal.layer).drawing))
                }
                for cut in definition.cuts {
                    elements.append(try shape(cut.offset(by: via.at), try mapping(definition.cutLayer).drawing))
                }
            }
        }
        for net in state.nets {
            try budget.spend()
            for wire in net.wires { try budget.spend(); elements.append(try shape(wire.rect, try mapping(wire.layer).drawing)) }
            for patch in net.patches { try budget.spend(); elements.append(try shape(patch.rect, try mapping(patch.layer).drawing)) }
            try add(net.vias)
            if let wire = net.wires.first, !net.terminals.contains(where: { if case .port = $0 { true } else { false } }) {
                try label(net.name, wire.layer, wire.rect, isRequired: false, to: &elements)
            }
        }
        for net in state.supplyNets {
            for metal in net.shapes { try budget.spend(); elements.append(try shape(metal.rect, try mapping(metal.layer).drawing)) }
            try add(net.vias)
            for shield in net.shields {
                for metal in shield.shapes { try budget.spend(); elements.append(try shape(metal.rect, try mapping(metal.layer).drawing)) }
                try add(shield.vias)
            }
            for source in net.sources { try pin(net.name, source, to: &elements) }
        }
        for port in state.ports {
            for metal in port.shapes {
                try budget.spend()
                elements.append(try shape(metal.rect, try mapping(metal.layer).drawing))
                try pin(port.name, metal, to: &elements)
            }
        }
        for metal in state.fill { try budget.spend(); elements.append(try shape(metal.rect, try mapping(metal.layer).drawing)) }
        return IRCell(name: state.designName, elements: elements)
    }

    private func mapping(_ layer: String) throws -> LayerMapping {
        guard let mapping = layers[layer] else {
            throw Refusal.input("unmapped_layer", field: "parameters.layers", "Layer \(layer) has no stream layer.",
                                correction: "Map every layer that the revision uses.")
        }
        return mapping
    }

    private func pin(_ name: String, _ metal: LayerRect, to elements: inout [IRElement]) throws {
        if let layer = try mapping(metal.layer).pin { elements.append(try shape(metal.rect, layer)) }
        try label(name, metal.layer, metal.rect, isRequired: true, to: &elements)
    }

    private func label(_ name: String, _ layer: String, _ rect: Rect, isRequired: Bool, to elements: inout [IRElement]) throws {
        guard let target = try mapping(layer).label else {
            guard isRequired else { return }
            throw Refusal.input("unmapped_label", field: "parameters.layers", "Layer \(layer) has no stream layer for names.",
                                correction: "Map the label of every layer that has a port or supply source.")
        }
        elements.append(.text(IRText(layer: target.layer, texttype: target.datatype, transform: IRTransform(),
                                     position: try point(rect.center), string: name)))
    }

    private func point(_ point: Point) throws -> IRPoint {
        guard let x = Int32(exactly: point.x), let y = Int32(exactly: point.y) else {
            throw Refusal(.unsupportedStatement, code: "coordinate_range", subject: "\(point)",
                          "The coordinate does not fit into a layout stream.")
        }
        return IRPoint(x: x, y: y)
    }

    private func shape(_ rect: Rect, _ layer: StreamLayer) throws -> IRElement {
        let points = try [Point(rect.x0, rect.y0), Point(rect.x1, rect.y0), Point(rect.x1, rect.y1), Point(rect.x0, rect.y1),
                          Point(rect.x0, rect.y0)].map(point)
        return .boundary(IRBoundary(layer: layer.layer, datatype: layer.datatype, points: points))
    }

    /// Returns the position of the layout cell's own origin.
    private func origin(of master: ProcessRules.Master, at pose: PhysicalState.Instance.Pose) throws -> IRPoint {
        let local = pose.orientation.apply(master.layoutOrigin, width: master.width, height: master.height)
        return try point(Point(local.x + pose.at.x, local.y + pose.at.y))
    }

    /// Streams reflect about the horizontal axis first and rotate counterclockwise afterwards.
    static func transform(_ orientation: Orientation) -> IRTransform {
        switch orientation {
        case .n: IRTransform()
        case .w: IRTransform(angle: 90)
        case .s: IRTransform(angle: 180)
        case .e: IRTransform(angle: 270)
        case .fs: IRTransform(mirrorX: true)
        case .fw: IRTransform(mirrorX: true, angle: 90)
        case .fn: IRTransform(mirrorX: true, angle: 180)
        case .fe: IRTransform(mirrorX: true, angle: 270)
        }
    }

    // MARK: Read-back

    /// The stream must contain every element. Formats can reorder and split them.
    private func compare(_ written: IRLibrary, _ stored: IRLibrary) throws {
        guard written.databaseUnitScale == stored.databaseUnitScale, written.cells.count == stored.cells.count else {
            throw mismatch(written.name)
        }
        let cells = Dictionary(stored.cells.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for cell in written.cells {
            guard let other = cells[cell.name], try census(cell) == census(other) else { throw mismatch(cell.name) }
        }
    }

    private func mismatch(_ cell: String) -> StreamMismatch { StreamMismatch(cell: cell) }

    private func census(_ cell: IRCell) throws -> [IRElement: Int] {
        try cell.elements.reduce(into: [:]) { counts, element in
            try budget.spend()
            var element = element
            // A closed boundary can start at any of its corners.
            if case .boundary(var boundary) = element {
                var points = boundary.points
                if points.count > 1, points.first == points.last { points.removeLast() }
                if let start = points.indices.min(by: { (points[$0].x, points[$0].y) < (points[$1].x, points[$1].y) }) {
                    points = Array(points[start...] + points[..<start])
                    if points.count > 2, let last = points.last, (last.x, last.y) < (points[1].x, points[1].y) {
                        points = [points[0]] + points[1...].reversed()
                    }
                }
                boundary.points = points
                boundary.properties = []
                element = .boundary(boundary)
            }
            counts[element, default: 0] += 1
        }
    }
}
