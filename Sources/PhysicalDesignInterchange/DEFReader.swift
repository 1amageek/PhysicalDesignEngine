import DEF
import Foundation
import LayoutIR
import PhysicalDesignModel

/// Reads a DEF source into a state without dropping a statement.
public struct DEFReader: Sendable {
    /// A shape at which a supply net without a pin in the DEF source is supplied from outside.
    public struct SupplySource: Sendable, Hashable, Codable {
        public var net: String
        public var layer: String
        public var rect: Rect
        public init(net: String, layer: String, rect: Rect) {
            self.net = net
            self.layer = layer
            self.rect = rect
        }
    }

    private let rules: ProcessRules
    private let budget: ExecutionBudget

    public init(rules: ProcessRules, budget: ExecutionBudget) {
        self.rules = rules
        self.budget = budget
    }

    /// - Throws: `Refusal` when the source has a syntax error or a statement that the state cannot hold.
    public func read(_ data: Data, core: Rect, tapRule: PhysicalState.TapRule?, domains: [PhysicalState.Domain],
                     supplySources: [SupplySource]) throws -> PhysicalState {
        let document: DEFDocument
        do {
            document = try DEFLibraryReader.read(data, progress: budget.spend)
        } catch where !ExecutionBudget.isEnd(error) {
            throw Refusal.input("invalid_def", field: "parameters.source", "The DEF source cannot be read: \(error)",
                                correction: "Supply a DEF source without syntax errors.")
        }
        try requireEveryToken(of: data, in: document)
        guard document.dbuPerMicron == Double(rules.databaseUnitsPerMicron) else {
            throw unsupported("database_units", "UNITS", "The DEF source and the technology view have different database units.")
        }
        guard document.properties.isEmpty, document.propertyDefinitions.isEmpty else {
            throw unsupported("unsupported_statement", "PROPERTY", "The state cannot hold properties.")
        }
        guard let area = document.dieArea, area.isRectangular, let box = area.boundingBox else {
            throw unsupported("die_area", "DIEAREA", "The die must be a rectangle.")
        }
        var state = PhysicalState(designName: document.designName, databaseUnitsPerMicron: rules.databaseUnitsPerMicron,
                                  die: Rect(Int64(box.x1), Int64(box.y1), Int64(box.x2), Int64(box.y2)), core: core)
        state.tapRule = tapRule
        state.domains = domains
        state.rows = try document.rows.map(row)
        state.tracks = try document.tracks.flatMap { track in
            try budget.spend()
            guard !track.layerNames.isEmpty else {
                throw unsupported("unsupported_tracks", "TRACKS", "Tracks need the layers that they belong to.")
            }
            return try track.layerNames.map {
                guard rules.layer($0) != nil else {
                    throw unsupported("unknown_layer", "TRACKS", "The process has no layer \($0). Masks of tracks are not supported.")
                }
                return PhysicalState.Tracks(layer: $0, axis: track.direction == .x ? .x : .y, start: Int64(track.start),
                                     step: Int64(track.step), count: Int64(track.numTracks))
            }
        }
        state.routingCells = document.gcellGrids.map {
            .init(axis: $0.direction == .x ? .x : .y, start: Int64($0.start), step: Int64($0.step), count: Int64($0.numColumns))
        }
        state.viaDefinitions = try document.viaDefs.map(via)
        state.regions = try regions(document)
        state.blockages = try document.blockages.flatMap { blockage in
            try budget.spend(blockage.rects.count + 1)
            guard blockage.component == nil, !blockage.pushdown, blockage.polygons.isEmpty, !blockage.rects.isEmpty,
                  (blockage.blockageType == .routing) == (blockage.layerName != nil) else {
                throw unsupported("unsupported_blockage", "BLOCKAGES", "Only rectangles for placement or one layer are supported.")
            }
            return blockage.rects.map { PhysicalState.Blockage(layer: blockage.layerName, rect: Self.rect($0)) }
        }
        state.instances = try document.components.map(instance)
        state.ports = try document.pins.filter { !Self.isSupply($0) }.map(port)
        state.wireRules = try document.nondefaultRules.map(wireRule)
        let wireRules = Dictionary(state.wireRules.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        state.nets = try document.nets.map { try net($0, wireRules) }
        try setParents(&state)
        try setSupply(&state, document.specialNets, pins: document.pins.filter(Self.isSupply), supplySources)
        state.fill = try document.fills.flatMap { fill in
            try budget.spend(fill.rects.count + 1)
            guard fill.polygons.isEmpty, !fill.opc, !fill.rects.isEmpty else {
                throw unsupported("unsupported_fill", "FILLS", "Only rectangles without OPC are supported.")
            }
            return fill.rects.map { LayerRect(fill.layerName, Self.rect($0)) }
        }
        try requireEveryAttribute(of: document, in: state)
        return try state.canonical(budget.spend)
    }

    // MARK: Completeness

    /// Compares the source with the document that the state gives.
    ///
    /// The methods below examine routes completely. This comparison finds every other object and
    /// value that the state does not hold, also a value that a later version of the codec adds.
    private func requireEveryAttribute(of source: DEFDocument, in state: PhysicalState) throws {
        guard source.busbitChars ?? "[]" == "[]" else {
            throw unsupported("unsupported_names", "BUSBITCHARS", "Only [] is supported.")
        }
        // Another divider has the same meaning as long as no name contains either character.
        if let divider = source.dividerChar, divider != "/" {
            let names = [source.components.map(\.name), source.nets.map(\.name), source.pins.map(\.name), source.specialNets.map(\.name)].joined()
            if let name = names.first(where: { $0.contains("/") || $0.contains(divider) }) {
                throw unsupported("unsupported_names", name, "The name contains / or the divider \(divider) of the source.")
            }
        }
        var restored = try DEFWriter(rules: rules, budget: budget).document(state)
        // The caller supplied the sources of the other supply nets.
        let stated = Set(source.pins.filter(Self.isSupply).compactMap(\.netName))
        restored.pins.removeAll { Self.isSupply($0) && !stated.contains($0.netName ?? "") }
        /// Both documents have to state the same objects. Their order has no meaning.
        func compare<Object: Hashable>(_ section: String, _ name: (Object) -> String, _ objects: (DEFDocument) throws -> [Object]) throws {
            var counts: [Object: Int] = [:]
            for object in try objects(source) {
                try budget.spend()
                counts[object, default: 0] += 1
            }
            for object in try objects(restored) {
                try budget.spend()
                counts[object, default: 0] -= 1
            }
            if let name = counts.filter({ $0.value != 0 }).map({ name($0.key) }).min() {
                throw unsupported("unsupported_attribute", "\(section) \(name)", "The state cannot hold an attribute of the object.")
            }
        }
        /// Applies the defaults of the standard to an object.
        func normalized<Object>(_ objects: [Object], _ change: (inout Object) -> Void) throws -> [Object] {
            try objects.map { object in
                try budget.spend()
                var object = object
                change(&object)
                return object
            }
        }
        try compare("NETS", \.name) { document in
            try normalized(document.nets) { net in
                net.connections.sort { ($0.componentName, $0.pinName) < ($1.componentName, $1.pinName) }
                net.use = net.use ?? .signal
                net.routing = []
            }
        }
        try compare("PINS", \.name) { document in
            try normalized(document.pins) { pin in
                // The rectangles were converted to die coordinates.
                (pin.x, pin.y, pin.orientation, pin.layerRects, pin.layerName) = (0, 0, .n, [], nil)
                pin.use = pin.use ?? .signal
                // The position of a supply source has no state.
                if Self.isSupply(pin) { (pin.special, pin.placementStatus) = (true, .fixed) }
            }
        }
        try compare("COMPONENTS", \.name) { document in
            try normalized(document.components) { component in
                component.region = nil
                component.source = component.source ?? "NETLIST"
                component.placementStatus = component.placementStatus ?? .unplaced
            }
        }
        try compare("ROWS", \.rowName) { document in
            // A step has a meaning only between two sites.
            try normalized(document.rows) { row in (row.stepX, row.stepY) = (row.numX == 1 ? 0 : row.stepX, 0) }
        }
        try compare("TRACKS", { $0.layerNames.joined(separator: " ") }) { document in
            document.tracks.flatMap { track in
                track.layerNames.map { DEFTrack(direction: track.direction, start: track.start, numTracks: track.numTracks, step: track.step, layerNames: [$0]) }
            }
        }
        try compare("GCELLGRID", \.direction.rawValue, \.gcellGrids)
        try compare("VIAS", \.name) { document in
            try normalized(document.viaDefs) { via in
                via.layers.sort { $0.layerName < $1.layerName }
                for index in via.layers.indices { via.layers[index].rects.sort { ($0.x1, $0.y1, $0.x2, $0.y2) < ($1.x1, $1.y1, $1.x2, $1.y2) } }
            }
        }
        try compare("NONDEFAULTRULES", \.name) { document in
            // An entry with nothing but the width of the process says nothing.
            try normalized(document.nondefaultRules) { rule in
                rule.layers.removeAll { $0 == .init(name: $0.name, width: $0.width) }
                rule.layers.sort { $0.name < $1.name }
                if rule.layers.isEmpty { rule.hasHardSpacing = true }
            }
        }
        try compare("REGIONS", \.name) { document in
            try normalized(document.regions) { region in region.rects.sort { ($0.x1, $0.y1, $0.x2, $0.y2) < ($1.x1, $1.y1, $1.x2, $1.y2) } }
        }
        try compare("BLOCKAGES", { $0.layerName ?? "PLACEMENT" }) { document in
            document.blockages.flatMap { blockage in
                blockage.rects.map { rect in
                    var single = blockage
                    single.rects = [rect]
                    return single
                }
            }
        }
        try compare("FILLS", \.layerName) { document in
            document.fills.flatMap { fill in
                fill.rects.map { rect in
                    var single = fill
                    single.rects = [rect]
                    return single
                }
            }
        }
    }

    /// The codec skips tokens that it does not know. A second encoding shows which ones it lost.
    private func requireEveryToken(of data: Data, in document: DEFDocument) throws {
        func census(_ data: Data) throws -> [String: Int] {
            let tokens = try expandingCoordinates(DEFTokenizer.tokenize(String(decoding: data, as: UTF8.self), progress: budget.spend))
            var counts: [String: Int] = [:]
            for token in tokens {
                try budget.spend()
                counts[token, default: 0] += 1
            }
            // One PORT is the port that a pin without the word has. The codec refuses a second one.
            for (sign, word) in zip(tokens, tokens.dropFirst()) where sign == "+" && word == "PORT" {
                counts["+", default: 0] -= 1
                counts["PORT", default: 0] -= 1
            }
            return counts
        }
        let written: Data
        do {
            written = try DEFLibraryWriter.write(document, progress: budget.spend)
        } catch where !ExecutionBudget.isEnd(error) {
            throw unsupported("unsupported_statement", "DEF", "A statement cannot be represented: \(error)")
        }
        let source = try census(data), known = try census(written)
        let lost = source.keys.filter { source[$0, default: 0] > known[$0, default: 0] }.sorted()
        // Punctuation only accompanies the word that says what was lost.
        if let name = lost.first(where: { $0.first?.isLetter == true }) ?? lost.first {
            throw unsupported("unsupported_statement", name, "The DEF source contains \(name) in a place that is not supported.")
        }
    }

    /// Replaces each `*` in a route by the coordinate of the point before it, which the standard gives it.
    ///
    /// An asterisk without such a point stays, so the comparison finds it.
    private func expandingCoordinates(_ tokens: [String]) throws -> [String] {
        var tokens = tokens
        var last: (x: String, y: String)?
        for index in tokens.indices {
            try budget.spend()
            switch tokens[index] {
            case "NEW", "ROUTED", "FIXED", "COVER", "NOSHIELD", "SHIELD", ";": last = nil
            case "(":
                // A point has two coordinates and an optional extension. Other lists are longer or hold names.
                guard index + 3 < tokens.count, tokens[index + 3] == ")" || (index + 4 < tokens.count && tokens[index + 4] == ")"),
                      [tokens[index + 1], tokens[index + 2]].allSatisfy({ $0 == "*" || Double($0) != nil }) else { continue }
                if let last {
                    if tokens[index + 1] == "*" { tokens[index + 1] = last.x }
                    if tokens[index + 2] == "*" { tokens[index + 2] = last.y }
                }
                last = (tokens[index + 1], tokens[index + 2])
            default: break
            }
        }
        return tokens
    }

    private func unsupported(_ code: String, _ subject: String, _ message: String) -> Refusal {
        Refusal(.unsupportedStatement, code: code, subject: subject, message)
    }

    // MARK: Frame

    private func row(_ row: DEFRow) throws -> PhysicalState.Row {
        guard let site = rules.sites[row.siteName] else {
            throw unsupported("unknown_site", row.rowName, "The process has no site \(row.siteName).")
        }
        guard row.numY == 1, row.numX > 0, row.numX == 1 || Int64(row.stepX) == site.width else {
            throw unsupported("unsupported_row", row.rowName, "Only horizontal rows with abutted sites are supported.")
        }
        return .init(name: row.rowName, site: row.siteName, origin: Point(Int64(row.originX), Int64(row.originY)),
                     orientation: Self.orientation(row.orientation), count: Int64(row.numX))
    }

    private func via(_ via: DEFViaDef) throws -> ViaDefinition {
        let layers = via.layers.compactMap { layer in rules.layerIndex(layer.layerName).map { ($0, layer) } }.sorted { $0.0 < $1.0 }
        guard via.viaRule == nil, layers.count == 3, via.layers.count == 3, layers[0].1.rects.count == 1, layers[2].1.rects.count == 1,
              rules.layers[layers[1].0].kind == .cut, !layers[1].1.rects.isEmpty else {
            throw unsupported("unsupported_via", via.name, "Only fixed vias with one rectangle on each routing layer are supported.")
        }
        let definition = ViaDefinition(name: via.name, lower: LayerRect(layers[0].1.layerName, Self.rect(layers[0].1.rects[0])),
                             cutLayer: layers[1].1.layerName, cuts: layers[1].1.rects.map(Self.rect),
                             upper: LayerRect(layers[2].1.layerName, Self.rect(layers[2].1.rects[0])))
        guard rules.joinsNeighbors(definition) else {
            throw unsupported("unsupported_via", via.name, "The via does not join the routing layers directly below and above its cut layer.")
        }
        return definition
    }

    private func wireRule(_ rule: DEFNondefaultRule) throws -> WireRule {
        try budget.spend(rule.layers.count + 1)
        guard rule.hasHardSpacing || rule.layers.allSatisfy({ $0.spacing == nil }) else {
            throw unsupported("unsupported_rule", rule.name, "A rule without HARDSPACING only wishes for its spacing. The state holds required distances.")
        }
        let layers = try rule.layers.compactMap { layer -> WireRule.Layer? in
            guard let process = rules.layer(layer.name), process.kind == .routing else {
                throw unsupported("unknown_layer", rule.name, "The process has no routing layer \(layer.name).")
            }
            if let spacing = layer.spacing { return .init(layer: layer.name, width: Int64(layer.width), spacing: Int64(spacing)) }
            guard Int64(layer.width) == process.width else {
                throw unsupported("unsupported_rule", rule.name, "The rule states a width on \(layer.name) without a spacing.")
            }
            return nil
        }
        return WireRule(name: rule.name, layers: layers)
    }

    private func regions(_ document: DEFDocument) throws -> [PhysicalState.Region] {
        var instances: [String: [String]] = [:]
        for group in document.groups {
            guard let region = group.region, region == group.name, group.properties.isEmpty, !group.components.contains(where: { $0.contains("*") }) else {
                throw unsupported("unsupported_group", group.name, "Only groups of named components with the name of their region are supported.")
            }
            instances[region, default: []] += group.components
        }
        for component in document.components { if let region = component.region { instances[region, default: []].append(component.name) } }
        let regions = try document.regions.map { region in
            guard region.regionType == .fence else {
                throw unsupported("unsupported_region", region.name, "Only regions of type FENCE are supported.")
            }
            return PhysicalState.Region(name: region.name, rects: region.rects.map(Self.rect),
                                        instances: Set(instances.removeValue(forKey: region.name) ?? []).sorted())
        }
        if let unknown = instances.keys.min() { throw unsupported("unknown_region", unknown, "The region is not defined.") }
        return regions
    }

    // MARK: Objects

    private func instance(_ component: DEFComponent) throws -> PhysicalState.Instance {
        try budget.spend()
        guard component.properties.isEmpty, component.weight == nil, component.placementStatus != .cover else {
            throw unsupported("unsupported_component", component.name, "Weights, properties and COVER are not supported.")
        }
        let origin: PhysicalState.Instance.Origin
        switch component.source {
        case nil, "NETLIST": origin = .mapped
        case "TIMING": origin = .buffer
        case "DIST":
            // Taps and end caps are fixed. A protection cell has a signal pin.
            let hasSignal = rules.masters[component.macro]?.pins.contains { $0.use == .signal || $0.use == .clock } ?? true
            origin = component.placementStatus == .placed && !hasSignal ? .fill : .physicalOnly
        case let source?: throw unsupported("unsupported_component", component.name, "SOURCE \(source) is not supported.")
        }
        let isPlaced = component.placementStatus == .placed || component.placementStatus == .fixed
        return .init(name: component.name, master: component.macro,
                     pose: isPlaced ? .init(at: Point(Int64(component.x), Int64(component.y)),
                                            orientation: Self.orientation(component.orientation)) : nil,
                     isFixed: component.placementStatus == .fixed, origin: origin,
                     reason: origin == .mapped ? "" : "DEF SOURCE \(component.source ?? "")")
    }

    private static func isSupply(_ pin: DEFPin) -> Bool { pin.special || pin.use == .power || pin.use == .ground }

    private func port(_ pin: DEFPin) throws -> PhysicalState.Port {
        let shapes = try metal(of: pin)
        let direction: PortDirection = switch pin.direction {
        case .input: .input
        case .output: .output
        case .feedthru: .feedthrough
        case .inout_: .bidirectional
        case nil: throw unsupported("unsupported_pin", pin.name, "The pin has no direction.")
        }
        return .init(name: pin.name, direction: direction, shapes: shapes, isFixed: pin.placementStatus == .fixed)
    }

    /// Returns the rectangles of a pin in die coordinates.
    private func metal(of pin: DEFPin) throws -> [LayerRect] {
        guard pin.properties.isEmpty, !pin.layerRects.isEmpty, pin.layerRects.allSatisfy({ !$0.rects.isEmpty }),
              pin.placementStatus == .placed || pin.placementStatus == .fixed else {
            throw unsupported("unsupported_pin", pin.name, "Only placed pins with rectangles are supported.")
        }
        // Pin rectangles turn about the pin position, not about an outline.
        let orientation = Self.orientation(pin.orientation)
        let center = orientation.apply(Point(0, 0), width: 0, height: 0)
        return pin.layerRects.flatMap { layer in
            layer.rects.map { rect in
                LayerRect(layer.layerName, orientation.apply(Self.rect(rect), width: 0, height: 0)
                    .offset(by: Point(Int64(pin.x) - center.x, Int64(pin.y) - center.y)))
            }
        }
    }

    private func net(_ net: DEFNet, _ wireRules: [String: WireRule]) throws -> PhysicalState.Net {
        guard net.properties.isEmpty else { throw unsupported("unsupported_net", net.name, "Net properties are not supported.") }
        let rule = try net.nondefaultRule.map { name in
            guard let rule = wireRules[name] else { throw unsupported("unknown_rule", net.name, "The source has no nondefault rule \(name).") }
            return rule
        }
        var wires: [PhysicalState.Wire] = [], patches: [LayerRect] = [], vias: [PhysicalState.Via] = []
        try budget.spend(net.connections.count + 1)
        for route in net.routing {
            try budget.spend(route.points.count)
            // A via and a patch have the same metal with and without a taper.
            guard route.style == nil, route.status == .routed || route.status == .new_, route.viaOrientation == .n,
                  let normal = rules.layer(route.layerName)?.width, route.points.count > 1 || route.points.count == 1 && (route.viaName != nil || route.patch != nil) else {
                throw unsupported("unsupported_route", net.name, "Only ROUTED wires without a style and with unrotated vias are supported.")
            }
            let width = route.taper ? normal : rule?.layers.first { $0.layer == route.layerName }?.width ?? normal
            // An omitted extension is half the wire width.
            func end(_ index: Int) -> Int64 {
                route.pointExtensions.indices.contains(index) ? route.pointExtensions[index].map(Int64.init) ?? width / 2 : width / 2
            }
            for index in route.points.indices.dropFirst() {
                wires.append(.init(layer: route.layerName, from: Self.point(route.points[index - 1]), to: Self.point(route.points[index]),
                                   width: width, fromExtension: end(index - 1), toExtension: end(index), role: route.taper ? .taper : nil))
            }
            if let patch = route.patch, let last = route.points.last {
                patches.append(LayerRect(route.layerName, Self.rect(patch).offset(by: Self.point(last))))
            }
            if let via = route.viaName, let last = route.points.last { vias.append(.init(definition: via, at: Self.point(last))) }
        }
        let terminals = net.connections.map { connection -> Terminal in
            connection.componentName == "PIN" ? .port(connection.pinName)
                : .pin(instance: connection.componentName, pin: connection.pinName)
        }
        // The checker compares the recorded state with the shapes.
        let state: PhysicalState.Net.State = terminals.count < 2 ? .connected : net.routing.isEmpty ? .unrouted : .connected
        return .init(name: net.name, terminals: terminals.sorted(), state: state, rule: net.nondefaultRule, wires: wires, patches: patches, vias: vias)
    }

    /// The parent of a buffer's output net is its input net.
    private func setParents(_ state: inout PhysicalState) throws {
        let buffers = Dictionary(state.instances.filter { $0.origin == .buffer }.map { ($0.name, $0.master) }, uniquingKeysWith: { first, _ in first })
        guard !buffers.isEmpty else { return }
        var inputs: [String: String] = [:], outputs: [String: String] = [:]
        for net in state.nets {
            try budget.spend(net.terminals.count + 1)
            for case .pin(let instance, let pin) in net.terminals {
                guard let master = buffers[instance] else { continue }
                switch rules.masters[master]?.pins.first(where: { $0.name == pin })?.direction {
                case .input: inputs[instance] = net.name
                case .output: outputs[net.name] = instance
                case .bidirectional, .feedthrough, nil:
                    throw unsupported("unsupported_buffer", instance, "Pin \(pin) of the buffer is neither an input nor an output.")
                }
            }
        }
        for index in state.nets.indices { state.nets[index].parent = outputs[state.nets[index].name].flatMap { inputs[$0] } }
    }

    // MARK: Supply

    private func setSupply(_ state: inout PhysicalState, _ nets: [DEFSpecialNet], pins: [DEFPin],
                           _ sources: [SupplySource]) throws {
        let names = Set(nets.map(\.name))
        var stated: [String: [LayerRect]] = [:]
        for pin in pins {
            guard let name = pin.netName, let net = nets.first(where: { $0.name == name }), net.use == pin.use else {
                throw unsupported("unsupported_pin", pin.name, "A supply pin needs a special net with the same USE.")
            }
            stated[name, default: []] += try metal(of: pin)
        }
        if let repeated = sources.first(where: { stated[$0.net] != nil }) {
            throw Refusal.input("repeated_supply", field: "parameters.supplySources", "The DEF source has a pin for \(repeated.net).",
                                correction: "Name only supply nets without a pin in the DEF source.")
        }
        if let unknown = sources.first(where: { !names.contains($0.net) }) {
            throw Refusal.input("unknown_supply", field: "parameters.supplySources", "\(unknown.net) is no special net of the DEF source.",
                                correction: "Name supply nets of the DEF source.")
        }
        var domains: [String: PhysicalState.Domain] = [:]
        if nets.contains(where: { $0.connections.contains { !["PIN", "*"].contains($0.componentName) } }) {
            for instance in state.instances {
                try budget.spend(state.domains.count)
                guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
                domains[instance.name] = state.domain(at: master.outline(at: pose).center)
            }
        }
        state.supplyNets = try nets.map { net in
            guard net.use == .power || net.use == .ground, net.properties.isEmpty, net.source == nil, net.weight == nil else {
                throw unsupported("unsupported_special_net", net.name, "Only power and ground nets are supported.")
            }
            var shapes: [PhysicalState.SupplyNet.Shape] = [], vias: [PhysicalState.Via] = [], shields: [String: Shield] = [:]
            for segment in net.routing {
                try budget.spend(segment.points.count)
                guard [.routed, .new_, .shield].contains(segment.status), segment.shieldedNet == nil || segment.shape == nil, segment.width % 2 == 0, segment.points.count > 1 else {
                    throw unsupported("unsupported_route", net.name, "Only ROUTED segments and shields without a shape, of even width and with a wire or a via, are supported.")
                }
                let role: PhysicalState.SupplyNet.Shape.Role = switch segment.shape {
                case .followpin: .rail
                case .stripe: .strap
                case nil: .patch
                case let shape?: throw unsupported("unsupported_route", net.name, "SHAPE \(shape.rawValue) is not supported.")
                }
                var previous: (point: Point, ext: Int64)?
                for item in segment.points {
                    if let via = item.viaName {
                        guard let at = previous?.point, item.viaOrientation ?? .n == .n else {
                            throw unsupported("unsupported_route", net.name, "A via needs a position and no rotation.")
                        }
                        if let shielded = segment.shieldedNet { shields[shielded, default: .init(net: shielded, shapes: [], vias: [])].vias.append(.init(definition: via, at: at)) }
                        else { vias.append(.init(definition: via, at: at, role: segment.shape == nil ? nil : role)) }
                        continue
                    }
                    guard let x = item.x.map(Int64.init) ?? previous?.point.x, let y = item.y.map(Int64.init) ?? previous?.point.y else {
                        throw unsupported("unsupported_route", net.name, "The first point of a segment has no coordinate.")
                    }
                    let next = (point: Point(x, y), ext: item.ext.map(Int64.init) ?? 0)
                    if let previous {
                        let wire = PhysicalState.Wire(layer: segment.layerName, from: previous.point, to: next.point, width: Int64(segment.width),
                                                      fromExtension: previous.ext, toExtension: next.ext)
                        guard previous.point.x == x || previous.point.y == y else {
                            throw unsupported("unsupported_route", net.name, "Diagonal segments are not supported.")
                        }
                        if let shielded = segment.shieldedNet { shields[shielded, default: .init(net: shielded, shapes: [], vias: [])].shapes.append(LayerRect(segment.layerName, wire.rect)) }
                        else { shapes.append(.init(layer: segment.layerName, rect: wire.rect, role: role)) }
                    }
                    previous = next
                }
            }
            // One answer for each pin name, because a name can stand for every cell.
            var netsOfPin: [String: Bool] = [:]
            for connection in net.connections {
                try budget.spend()
                let isKnown = switch connection.componentName {
                case "PIN": connection.pinName == net.name && stated[net.name] != nil
                case "*": isSupplied(connection.pinName, by: net.name, in: state, &netsOfPin)
                default: domains[connection.componentName]?.pinNets[connection.pinName] == net.name
                }
                guard isKnown else {
                    throw unsupported("unsupported_special_net", "\(net.name) \(connection.componentName) \(connection.pinName)",
                                      "The connection differs from the supply pin of the net or from the pin rules of parameters.domains.")
                }
            }
            return .init(name: net.name, use: net.use == .power ? .power : .ground,
                         sources: stated[net.name] ?? sources.filter { $0.net == net.name }.map { LayerRect($0.layer, $0.rect) }, shapes: shapes, vias: vias,
                         shields: shields.values.sorted())
        }
    }

    /// Returns whether a pin name has the net in every domain that has the pin.
    private func isSupplied(_ pin: String, by net: String, in state: PhysicalState, _ known: inout [String: Bool]) -> Bool {
        if let result = known[pin] { return result }
        let result = Set(state.domains.compactMap { $0.pinNets[pin] }) == [net]
        known[pin] = result
        return result
    }

    // MARK: Values

    private static func rect(_ rect: DEFRect) -> Rect { Rect(Int64(rect.x1), Int64(rect.y1), Int64(rect.x2), Int64(rect.y2)) }
    private static func point(_ point: IRPoint) -> Point { Point(Int64(point.x), Int64(point.y)) }

    static func orientation(_ orientation: DEFOrientation) -> Orientation {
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
