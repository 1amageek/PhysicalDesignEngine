import DEF
import Foundation
import LayoutIR
import PhysicalDesignModel

/// Writes a state as DEF and compares the bytes with the state after reading them back.
///
/// The sources of a supply net are the rectangles of a special pin with the name of the net.
/// DEF has no statement for the core outline, the tap rule and the reason of an inserted
/// cell. An import receives these values from its request.
public struct DEFWriter: Sendable {
    let rules: ProcessRules
    let budget: ExecutionBudget

    public init(rules: ProcessRules, budget: ExecutionBudget) {
        self.rules = rules
        self.budget = budget
    }

    /// - Throws: `Refusal` when DEF cannot express a part of the state.
    public func write(_ state: PhysicalState) throws -> Data {
        let document = try document(state.canonical(budget.spend))
        let data = try DEFLibraryWriter.write(document, progress: budget.spend)
        let stored = try DEFLibraryReader.read(data, progress: budget.spend)
        guard try DEFLibraryWriter.write(stored, progress: budget.spend) == data else { throw StreamMismatch(cell: "\(state.designName) bytes") }
        let parts: [(String, Bool)] = [
            ("rows", stored.rows == document.rows), ("tracks", stored.tracks == document.tracks), ("routing cells", stored.gcellGrids == document.gcellGrids),
            ("vias", stored.viaDefs == document.viaDefs), ("nondefaultRules", stored.nondefaultRules == document.nondefaultRules), ("regions", stored.regions == document.regions),
            ("groups", stored.groups == document.groups), ("blockages", stored.blockages == document.blockages),
            ("components", stored.components == document.components), ("pins", stored.pins == document.pins),
            ("nets", stored.nets == document.nets), ("specialNets", stored.specialNets == document.specialNets),
            ("fills", stored.fills == document.fills), ("dieArea", stored.dieArea == document.dieArea),
        ]
        if let part = parts.first(where: { !$0.1 }) { throw StreamMismatch(cell: "\(state.designName) \(part.0)") }
        return data
    }

    /// Returns the DEF statements of a state.
    func document(_ state: PhysicalState) throws -> DEFDocument {
        var document = DEFDocument(version: "5.8", designName: state.designName, dbuPerMicron: Double(state.databaseUnitsPerMicron))
        document.busbitChars = "[]"
        document.dividerChar = "/"
        document.dieArea = DEFDieArea(points: [try point(Point(state.die.x0, state.die.y0)), try point(Point(state.die.x1, state.die.y1))])
        document.rows = try state.rows.map { row in
            guard let site = rules.sites[row.site] else { throw inexpressible("unknown_site", row.name, "The row has no known site.") }
            return DEFRow(rowName: row.name, siteName: row.site, originX: try value(row.origin.x), originY: try value(row.origin.y),
                          orientation: Self.orientation(row.orientation), numX: try value(row.count), numY: 1,
                          stepX: try value(site.width), stepY: 0)
        }
        document.gcellGrids = try state.routingCells.map {
            DEFGCellGrid(direction: $0.axis == .x ? .x : .y, start: try value($0.start), numColumns: try value($0.count), step: try value($0.step))
        }
        document.tracks = try state.tracks.map {
            DEFTrack(direction: $0.axis == .x ? .x : .y, start: try value($0.start), numTracks: try value($0.count),
                     step: try value($0.step), layerNames: [$0.layer])
        }
        document.viaDefs = try state.viaDefinitions.map { via in
            try budget.spend(via.cuts.count + 1)
            return DEFViaDef(name: via.name, layers: [
                DEFViaLayer(layerName: via.lower.layer, rects: [try rect(via.lower.rect)]),
                DEFViaLayer(layerName: via.cutLayer, rects: try via.cuts.map(rect)),
                DEFViaLayer(layerName: via.upper.layer, rects: [try rect(via.upper.rect)]),
            ])
        }
        document.nondefaultRules = try state.wireRules.map(rule)
        document.regions = try state.regions.map { DEFRegion(name: $0.name, rects: try $0.rects.map(rect), regionType: .fence) }
        document.groups = try state.regions.map { DEFGroup(name: $0.name, components: try $0.instances.map(token), region: $0.name) }
        document.blockages = try state.blockages.map {
            DEFBlockage(blockageType: $0.layer == nil ? .placement : .routing, layerName: $0.layer, component: nil, pushdown: false,
                        rects: [try rect($0.rect)], polygons: [])
        }
        document.components = try state.instances.map { instance in
            try budget.spend()
            let source = switch instance.origin {
            case .mapped: "NETLIST"
            case .buffer: "TIMING"
            case .physicalOnly, .fill: "DIST"
            }
            guard let pose = instance.pose else {
                return DEFComponent(name: try token(instance.name), macro: instance.master, x: 0, y: 0, orientation: .n,
                                    placementStatus: .unplaced, source: source)
            }
            return DEFComponent(name: try token(instance.name), macro: instance.master, x: try value(pose.at.x), y: try value(pose.at.y),
                                orientation: Self.orientation(pose.orientation), placementStatus: instance.isFixed ? .fixed : .placed,
                                source: source)
        }
        var netOfPort: [String: String] = [:]
        for net in state.nets {
            try budget.spend(net.terminals.count + 1)
            for case .port(let name) in net.terminals { netOfPort[name] = net.name }
        }
        document.pins = try state.ports.map { port in
            try budget.spend(port.shapes.count + 1)
            guard let net = netOfPort[port.name], let first = port.shapes.first else {
                throw inexpressible("port_without_net", port.name, "DEF needs a net and metal for each port.")
            }
            let direction: DEFPin.Direction = switch port.direction {
            case .input: .input
            case .output: .output
            case .bidirectional: .inout_
            case .feedthrough: .feedthru
            }
            var pin = DEFPin(name: try token(port.name), direction: direction, netName: try token(net))
            pin.use = .signal
            pin.placementStatus = port.isFixed ? .fixed : .placed
            try setMetal(port.shapes, around: first.rect.center, of: &pin)
            return pin
        }
        let portNames = Set(state.ports.map(\.name))
        document.pins += try state.supplyNets.compactMap { net in
            guard let first = net.sources.first else { return nil }
            guard !portNames.contains(net.name) else {
                throw inexpressible("supply_port_name", net.name, "A signal port has the name of the supply net, which names the supply pin.")
            }
            var pin = DEFPin(name: try token(net.name), direction: .inout_, netName: net.name)
            pin.use = net.use == .power ? .power : .ground
            pin.special = true
            pin.placementStatus = .fixed
            try setMetal(net.sources, around: first.rect.center, of: &pin)
            return pin
        }
        let vias = rules.vias.merging(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            .mapValues(\.lower.layer)
        let wireRules = Dictionary(state.wireRules.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        document.nets = try state.nets.map { try net($0, vias: vias, wireRules) }
        let supplied = try suppliedPins(state)
        document.specialNets = try state.supplyNets.map { try supplyNet($0, connections: supplied[$0.name] ?? [], vias: vias) }
        document.fills = try state.fill.map {
            try budget.spend()
            return DEFFill(layerName: $0.layer, rects: [try rect($0.rect)], polygons: [], opc: false)
        }
        return document
    }

    /// Places a pin at a point and describes its metal relative to that point.
    private func setMetal(_ shapes: [LayerRect], around center: Point, of pin: inout DEFPin) throws {
        // The codec names the last layer again beside the rectangles.
        pin.layerName = shapes.last?.layer
        pin.x = try value(center.x)
        pin.y = try value(center.y)
        pin.layerRects = try shapes.map {
            DEFPinLayerRect(layerName: $0.layer, rects: [try rect($0.rect.offset(by: Point(-center.x, -center.y)))])
        }
    }

    /// Returns a rule with an entry for every routing layer, which other tools expect.
    ///
    /// An entry without a spacing stands for a layer that the rule does not name.
    private func rule(_ rule: WireRule) throws -> DEFNondefaultRule {
        try budget.spend(rules.layers.count)
        if let unknown = rule.layers.first(where: { rules.layer($0.layer)?.kind != .routing }) {
            throw inexpressible("unknown_layer", rule.name, "The process has no routing layer \(unknown.layer).")
        }
        let layers = try rules.layers.filter { $0.kind == .routing }.map { layer in
            let values = rule.layers.first { $0.layer == layer.name }
            return DEFNondefaultRule.Layer(name: layer.name, width: try value(values?.width ?? layer.width), spacing: try values.map { try value($0.spacing) })
        }
        return DEFNondefaultRule(name: try token(rule.name), hasHardSpacing: true, layers: layers)
    }

    private func net(_ net: PhysicalState.Net, vias: [String: String], _ wireRules: [String: WireRule]) throws -> DEFNet {
        let rule = try net.rule.map { name in
            guard let rule = wireRules[name] else { throw inexpressible("unknown_rule", net.name, "The state has no wire rule \(name).") }
            return rule
        }
        try budget.spend(net.wires.count + net.patches.count + net.vias.count + net.terminals.count + 1)
        var routing: [DEFRouteWire] = []
        func status() -> DEFRouteWire.RouteStatus { routing.isEmpty ? .routed : .new_ }
        for wire in net.wires {
            guard wire.width == rule?.values(of: wire)?.width ?? rules.layer(wire.layer)?.width else {
                throw inexpressible("wire_width_in_def", net.name, "A DEF wire on \(wire.layer) has the width of the rule of its net or the default width.")
            }
            routing.append(DEFRouteWire(status: status(), layerName: wire.layer, points: [try point(wire.from), try point(wire.to)], taper: wire.role == .taper,
                                        pointExtensions: [try value(wire.fromExtension), try value(wire.toExtension)]))
        }
        for patch in net.patches {
            // The point is the lower left corner, so equal metal always gives equal bytes.
            let rect = patch.rect
            routing.append(DEFRouteWire(status: status(), layerName: patch.layer, points: [try point(Point(rect.x0, rect.y0))], pointExtensions: [nil],
                                        patch: DEFRect(x1: 0, y1: 0, x2: try value(rect.width), y2: try value(rect.height))))
        }
        for via in net.vias {
            routing.append(DEFRouteWire(status: status(), layerName: try lower(of: via, vias), points: [try point(via.at)], viaName: via.definition,
                                        pointExtensions: [nil]))
        }
        return DEFNet(name: try token(net.name), connections: try net.terminals.map { terminal in
            switch terminal {
            case .port(let name): DEFConnection(componentName: "PIN", pinName: try token(name))
            case .pin(let instance, let pin): DEFConnection(componentName: try token(instance), pinName: pin)
            }
        }, use: .signal, routing: routing, nondefaultRule: try net.rule.map(token))
    }

    /// Returns the supply pins of cells for each supply net.
    ///
    /// A pin name that has one net in every domain gives one statement for all cells.
    private func suppliedPins(_ state: PhysicalState) throws -> [String: [DEFConnection]] {
        var nets: [String: Set<String>] = [:]
        for domain in state.domains { for (pin, net) in domain.pinNets { nets[pin, default: []].insert(net) } }
        var result: [String: [DEFConnection]] = [:]
        for (pin, names) in nets.sorted(by: { $0.key < $1.key }) where names.count == 1 {
            for net in names { result[net, default: []].append(DEFConnection(componentName: "*", pinName: pin)) }
        }
        guard nets.values.contains(where: { $0.count > 1 }) else { return result }
        for instance in state.instances {
            try budget.spend(state.domains.count)
            guard let pose = instance.pose, let master = rules.masters[instance.master],
                  let domain = state.domain(at: master.outline(at: pose).center) else { continue }
            for pin in master.pins where nets[pin.name, default: []].count > 1 {
                guard let net = domain.pinNets[pin.name] else { continue }
                result[net, default: []].append(DEFConnection(componentName: try token(instance.name), pinName: pin.name))
            }
        }
        return result
    }

    private func supplyNet(_ net: PhysicalState.SupplyNet, connections: [DEFConnection], vias: [String: String]) throws -> DEFSpecialNet {
        try budget.spend(net.shapes.count + net.vias.count + connections.count + 1)
        var routing: [DEFRouteSegment] = []
        // Every shield starts its own list, so the net beside it stays with its metal.
        func add(_ shapes: [(LayerRect, DEFRouteSegment.RouteShape?)], _ placed: [PhysicalState.Via], beside shielded: String?) throws {
            let first = routing.count
            func status() -> DEFRouteSegment.RouteStatus { routing.count > first ? .new_ : shielded == nil ? .routed : .shield }
            for (metal, shape) in shapes { routing.append(try segment(metal, shape, status(), shielded, of: net)) }
            for via in placed {
                routing.append(DEFRouteSegment(status: status(), layerName: try lower(of: via, vias), width: 0,
                                               points: [DEFRoutePoint(x: try value(via.at.x), y: try value(via.at.y)), DEFRoutePoint(viaName: via.definition)],
                                               shape: Self.shape(via.role), shieldedNet: shielded))
            }
        }
        try add(net.shapes.map { (LayerRect($0.layer, $0.rect), Self.shape($0.role)) }, net.vias, beside: nil)
        for shield in net.shields {
            try budget.spend(shield.shapes.count + shield.vias.count)
            try add(shield.shapes.map { ($0, nil) }, shield.vias, beside: try token(shield.net))
        }
        let source = net.sources.isEmpty ? [] : [DEFConnection(componentName: "PIN", pinName: net.name)]
        return DEFSpecialNet(name: try token(net.name), connections: source + connections, use: net.use == .power ? .power : .ground, routing: routing)
    }

    /// Returns a rectangle as a wire along its center line.
    private func segment(_ metal: LayerRect, _ shape: DEFRouteSegment.RouteShape?, _ status: DEFRouteSegment.RouteStatus, _ shielded: String?,
                         of net: PhysicalState.SupplyNet) throws -> DEFRouteSegment {
        let rect = metal.rect
        let isHorizontal = rect.width >= rect.height
        let width = isHorizontal ? rect.height : rect.width
        guard width % 2 == 0 else {
            throw inexpressible("odd_width_in_def", net.name, "A DEF wire of odd width has no center line in database units.")
        }
        let points = isHorizontal ? [Point(rect.x0, rect.y0 + width / 2), Point(rect.x1, rect.y0 + width / 2)]
            : [Point(rect.x0 + width / 2, rect.y0), Point(rect.x0 + width / 2, rect.y1)]
        return DEFRouteSegment(status: status, layerName: metal.layer, width: try value(width),
                               points: try points.map { DEFRoutePoint(x: try value($0.x), y: try value($0.y)) }, shape: shape, shieldedNet: shielded)
    }

    private static func shape(_ role: PhysicalState.SupplyNet.Shape.Role?) -> DEFRouteSegment.RouteShape? {
        switch role {
        case .rail: .followpin
        case .strap: .stripe
        case .patch, nil: nil
        }
    }

    private func lower(of via: PhysicalState.Via, _ vias: [String: String]) throws -> String {
        guard let layer = vias[via.definition] else {
            throw inexpressible("unknown_via", via.definition, "The via has no definition.")
        }
        return layer
    }

    // MARK: Values

    /// Returns a name that DEF tokens can carry without a change.
    private func token(_ name: String) throws -> String {
        let isSafe = !name.isEmpty && !["-", "+", "*", ";", "PIN"].contains(name)
            && name.utf8.allSatisfy { $0 > 32 && $0 != 127 && ![34, 35, 40, 41, 59, 92].contains($0) }
        guard isSafe else { throw inexpressible("name_in_def", name, "The name contains a character that separates DEF tokens.") }
        return name
    }

    private func value(_ value: Int64) throws -> Int32 {
        guard let result = Int32(exactly: value) else {
            throw inexpressible("coordinate_range", "\(value)", "The value does not fit into the DEF codec.")
        }
        return result
    }

    private func point(_ point: Point) throws -> IRPoint { IRPoint(x: try value(point.x), y: try value(point.y)) }

    private func rect(_ rect: Rect) throws -> DEFRect {
        DEFRect(x1: try value(rect.x0), y1: try value(rect.y0), x2: try value(rect.x1), y2: try value(rect.y1))
    }

    private func inexpressible(_ code: String, _ subject: String, _ message: String) -> Refusal {
        Refusal(.unsupportedStatement, code: code, subject: subject, message)
    }

    static func orientation(_ orientation: Orientation) -> DEFOrientation {
        switch orientation {
        case .n: .n
        case .s: .s
        case .e: .e
        case .w: .w
        case .fn: .fn
        case .fs: .fs
        case .fe: .fe
        case .fw: .fw
        }
    }
}
