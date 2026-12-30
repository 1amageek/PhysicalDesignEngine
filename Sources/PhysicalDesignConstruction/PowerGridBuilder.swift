import PhysicalDesignModel

/// Constructs rails, straps and via arrays for the supply domains of a floorplan.
public struct PowerGridBuilder: Sendable {
    private typealias Shape = PhysicalState.SupplyNet.Shape

    private struct Net {
        let use: PhysicalState.SupplyNet.Use
        var sources: [LayerRect] = []
        var shapes: [Shape] = []
        var vias: [PhysicalState.Via] = []
    }

    private let rules: ProcessRules
    private let budget: ExecutionBudget

    public init(rules: ProcessRules, budget: ExecutionBudget) {
        self.rules = rules
        self.budget = budget
    }

    /// Returns `base` with the requested grid in place of any earlier one.
    ///
    /// - Throws: `Refusal` when a decision contradicts the process or a grid part cannot exist.
    public func build(_ parameters: PowerGridParameters, on base: PhysicalState) throws -> Candidate {
        var nets: [String: Net] = [:]
        let signals = Set(base.nets.map(\.name))
        for supply in parameters.supplies {
            guard !signals.contains(supply.name), nets.updateValue(Net(use: supply.use), forKey: supply.name) == nil else {
                throw Refusal.input("supply_name", field: "parameters.supplies", "The net name \(supply.name) is already used.",
                                    correction: "Name each supply net once and differently from every signal net.")
            }
        }
        var definitions: [String: ViaDefinition] = [:]
        var domains: [PhysicalState.Domain] = []
        for (position, domain) in parameters.domains.enumerated() {
            let field = "parameters.domains[\(position)]"
            for net in Set(domain.pinNets.values).union(domain.straps.flatMap(\.nets)).union(domain.sources.map(\.net)).sorted()
            where nets[net] == nil {
                throw Refusal.input("unknown_supply", field: field, "\(net) is not a declared supply net.",
                                    correction: "Declare every supply net in parameters.supplies.")
            }
            let region = domain.region ?? base.core
            if let other = domains.first(where: { $0.region.overlaps(region) }) {
                throw Refusal.input("domain_overlap", field: field, "Domains \(other.name) and \(domain.name) overlap.",
                                    correction: "Supply regions without a common area.")
            }
            domains.append(.init(name: domain.name, region: region, pinNets: domain.pinNets))
            var shapes: [String: [Shape]] = [:]
            try addRails(domain, region: region, field: field, base: base, to: &shapes)
            try addStraps(domain, region: region, field: field, to: &shapes)
            var vias: [String: [PhysicalState.Via]] = [:]
            for connection in domain.connections {
                try connect(connection, field: field, shapes: &shapes, vias: &vias, definitions: &definitions)
            }
            for source in domain.sources {
                let metal = (shapes[source.net] ?? []).filter { $0.layer == source.layer && $0.role == .strap }
                guard !metal.isEmpty else {
                    throw Refusal.input("source_without_strap", field: "\(field).sources",
                                        "\(source.net) has no strap on \(source.layer).",
                                        correction: "Name a layer on which the net has straps.")
                }
                nets[source.net]?.sources += metal.map { LayerRect($0.layer, $0.rect) }
            }
            for (name, metal) in shapes { nets[name]?.shapes += metal }
            for (name, placed) in vias { nets[name]?.vias += placed }
        }
        var state = base
        state.domains = domains
        state.supplyNets = nets.map { name, net in
            .init(name: name, use: net.use, sources: net.sources, shapes: net.shapes, vias: net.vias)
        }
        state.viaDefinitions = Array(definitions.values)
        return Candidate(state: state, measurements: measurements(state))
    }

    // MARK: Metal

    /// Returns the nets at the lower and upper edge of an unrotated cell.
    private func edgeNets(_ domain: PowerGridParameters.Domain, base: PhysicalState, layer: String,
                          field: String) throws -> (bottom: String, top: String) {
        var found: (bottom: String, top: String)?
        let masters = Set(base.instances.map(\.master)).sorted().compactMap { rules.masters[$0] }
        for master in masters where master.kind != .block && master.kind != .pad {
            try budget.spend()
            // A cell without supply pins needs no rail and does not define the rail order.
            guard master.pins.contains(where: { ($0.use == .power || $0.use == .ground) && !$0.isWellOnly }) else { continue }
            var bottom: String?, top: String?
            for pin in master.pins where pin.use == .power || pin.use == .ground {
                for shape in pin.shapes where shape.layer == layer {
                    if shape.rect.y0 <= 0, shape.rect.y1 >= 0 { bottom = pin.name }
                    if shape.rect.y0 <= master.height, shape.rect.y1 >= master.height { top = pin.name }
                }
            }
            guard let bottom, let top else {
                throw Refusal.input("rail_layer", field: "\(field).rails.layer",
                                    "\(master.name) has no supply pins at its edges on \(layer).",
                                    correction: "Name the layer of the supply pins at the cell edges.")
            }
            guard let low = domain.pinNets[bottom], let high = domain.pinNets[top] else {
                throw Refusal.input("pin_without_net", field: "\(field).pinNets", "Pins \(bottom) and \(top) need supply nets.",
                                    correction: "Assign a supply net to every supply pin name of the cells.")
            }
            if let found, found != (low, high) {
                throw Refusal(.unsupportedStatement, code: "rail_order", subject: master.name,
                              "Cells of the design have different supply nets at the same edge.")
            }
            found = (low, high)
        }
        guard let found else {
            throw Refusal.input("no_row_cell", field: "inputs.design", "The design has no row cell that defines the rail order.",
                                correction: "Supply a design or floorplan with row cells.")
        }
        return found
    }

    private func addRails(_ domain: PowerGridParameters.Domain, region: Rect, field: String, base: PhysicalState,
                          to shapes: inout [String: [Shape]]) throws {
        let rails = domain.rails
        guard rules.layer(rails.layer)?.kind == .routing, rails.width > 0, rails.width % 2 == 0 else {
            throw Refusal.input("rail_value", field: "\(field).rails", "The rail layer or width is invalid.",
                                correction: "Supply a routing layer and a positive even width.")
        }
        let nets = try edgeNets(domain, base: base, layer: rails.layer, field: field)
        var spans: [Int64: [String: [(Int64, Int64)]]] = [:]
        for row in base.rows {
            try budget.spend()
            guard let site = rules.sites[row.site] else { continue }
            let extent = Rect(row.origin.x, row.origin.y, row.origin.x + row.count * site.width, row.origin.y + site.height)
            guard region.contains(extent) else {
                if region.overlaps(extent) {
                    throw Refusal.input("domain_cuts_row", field: "\(field).region", "The region cuts row \(row.name).",
                                        correction: "Supply a region that contains whole rows.")
                }
                continue
            }
            let isFlipped = row.orientation == .fs || row.orientation == .s
            spans[extent.y0, default: [:]][isFlipped ? nets.top : nets.bottom, default: []].append((extent.x0, extent.x1))
            spans[extent.y1, default: [:]][isFlipped ? nets.bottom : nets.top, default: []].append((extent.x0, extent.x1))
        }
        guard !spans.isEmpty else {
            throw Refusal(.infeasible, code: "domain_without_row", subject: domain.name, "The region contains no row.")
        }
        for (y, nets) in spans {
            for (net, parts) in nets {
                // Rows above and below one boundary share its rail.
                var merged: [(Int64, Int64)] = []
                for part in parts.sorted(by: { $0 < $1 }) {
                    if let last = merged.last, part.0 <= last.1 {
                        merged[merged.count - 1].1 = max(last.1, part.1)
                    } else {
                        merged.append(part)
                    }
                }
                shapes[net, default: []] += merged.map {
                    Shape(layer: rails.layer, rect: Rect($0.0, y - rails.width / 2, $0.1, y + rails.width / 2), role: .rail)
                }
            }
        }
    }

    private func addStraps(_ domain: PowerGridParameters.Domain, region: Rect, field: String,
                           to shapes: inout [String: [Shape]]) throws {
        // Straps reach the outer edge of the outer rails, so that their vias are enclosed.
        let extent = shapes.values.flatMap { $0 }.reduce(region) { $0.union($1.rect) }
        for (position, straps) in domain.straps.enumerated() {
            let name = "\(field).straps[\(position)]"
            guard let layer = rules.layer(straps.layer), layer.kind == .routing, let direction = layer.direction else {
                throw Refusal.input("strap_layer", field: "\(name).layer", "\(straps.layer) is no routing layer with a direction.",
                                    correction: "Name a routing layer of the process.")
            }
            let count = Int64(straps.nets.count)
            guard straps.width > 0, straps.width % 2 == 0, straps.spacing > 0, count > 0,
                  straps.pitch >= count * (straps.width + straps.spacing), straps.offset >= 0 else {
                throw Refusal.input("strap_value", field: name, "The width, spacing, pitch or offset is invalid.",
                                    correction: "Supply a positive even width, a positive spacing and a pitch that holds one group.")
            }
            let isVertical = direction == .vertical
            let low = isVertical ? region.x0 : region.y0, high = isVertical ? region.x1 : region.y1
            var placed: Set<String> = []
            var group = low + straps.offset
            while group + straps.width / 2 <= high {
                for (index, net) in straps.nets.enumerated() {
                    try budget.spend()
                    let center = group + Int64(index) * (straps.width + straps.spacing)
                    guard center - straps.width / 2 >= low, center + straps.width / 2 <= high else { continue }
                    let rect = isVertical
                        ? Rect(center - straps.width / 2, extent.y0, center + straps.width / 2, extent.y1)
                        : Rect(extent.x0, center - straps.width / 2, extent.x1, center + straps.width / 2)
                    shapes[net, default: []].append(Shape(layer: straps.layer, rect: rect, role: .strap))
                    placed.insert(net)
                }
                group += straps.pitch
            }
            if let absent = straps.nets.first(where: { !placed.contains($0) }) {
                throw Refusal(.infeasible, code: "strap_outside_domain", subject: name,
                              "No strap of \(absent) on \(straps.layer) fits into domain \(domain.name).")
            }
        }
    }

    // MARK: Vias

    private func connect(_ connection: PowerGridParameters.Connection, field: String, shapes: inout [String: [Shape]],
                         vias: inout [String: [PhysicalState.Via]], definitions: inout [String: ViaDefinition]) throws {
        guard let from = rules.layerIndex(connection.from), let to = rules.layerIndex(connection.to), from < to,
              rules.layers[from].kind == .routing, rules.layers[to].kind == .routing else {
            throw Refusal.input("connection_layers", field: "\(field).connections",
                                "\(connection.from) and \(connection.to) are not routing layers in ascending order.",
                                correction: "Name a lower and a higher routing layer.")
        }
        let path = (from...to).filter { rules.layers[$0].kind == .routing }.map { rules.layers[$0].name }
        let stack = connection.rules.compactMap { rules.viaRules[$0] }
        guard stack.count == connection.rules.count, stack.map(\.lower) == Array(path.dropLast()),
              stack.map(\.upper) == Array(path.dropFirst()) else {
            throw Refusal.input("connection_rules", field: "\(field).connections",
                                "The rules do not lead from \(connection.from) to \(connection.to) one layer at a time.",
                                correction: "Name one generate rule for each cut layer, from bottom to top.")
        }
        for net in shapes.keys.sorted() {
            let metal = shapes[net] ?? []
            let lower = metal.filter { $0.layer == connection.from && $0.role != .patch }
            let upper = metal.filter { $0.layer == connection.to && $0.role != .patch }
            let index = SpatialIndex(upper.map(\.rect))
            for shape in lower {
                for other in index.indices(touching: shape.rect) {
                    try budget.spend()
                    guard let crossing = shape.rect.intersection(upper[other].rect), crossing.width > 0, crossing.height > 0
                    else { continue }
                    for (level, rule) in stack.enumerated() {
                        let definition = try array(rule, in: crossing)
                        if let existing = definitions[definition.name], existing != definition {
                            throw Refusal(.inputContract, code: "via_name", subject: definition.name,
                                          "Two via arrays have the same name.")
                        }
                        definitions[definition.name] = definition
                        vias[net, default: []].append(.init(definition: definition.name, at: crossing.center))
                        if level > 0 {
                            shapes[net, default: []].append(Shape(layer: rule.lower, rect: crossing, role: .patch))
                        }
                    }
                }
            }
        }
    }

    /// Returns the largest array of the rule whose metal stays inside the crossing.
    private func array(_ rule: ProcessRules.ViaRule, in crossing: Rect) throws -> ViaDefinition {
        let margin = Point(max(rule.lowerEnclosure.x, rule.upperEnclosure.x), max(rule.lowerEnclosure.y, rule.upperEnclosure.y))
        let cut = rule.cutRect
        let columns = (crossing.width - 2 * margin.x - cut.width) / rule.cutPitch.x + 1
        let lines = (crossing.height - 2 * margin.y - cut.height) / rule.cutPitch.y + 1
        guard crossing.width >= 2 * margin.x + cut.width, crossing.height >= 2 * margin.y + cut.height else {
            throw Refusal(.infeasible, code: "via_does_not_fit", subject: rule.name,
                          "A crossing of \(crossing.width) by \(crossing.height) is too small for one cut with its enclosure.")
        }
        // The first cut is snapped so that every cut lies on the manufacturing grid.
        let grid = rules.manufacturingGrid
        func start(_ count: Int64, _ size: Int64, _ pitch: Int64, _ center: Int64) -> Int64 {
            let low = center - ((count - 1) * pitch + size) / 2
            return Int64((Double(low) / Double(grid)).rounded(.down)) * grid - center
        }
        let x = start(columns, cut.width, rule.cutPitch.x, crossing.center.x)
        let y = start(lines, cut.height, rule.cutPitch.y, crossing.center.y)
        var cuts: [Rect] = []
        for column in 0..<columns {
            for line in 0..<lines {
                let left = x + column * rule.cutPitch.x, bottom = y + line * rule.cutPitch.y
                cuts.append(Rect(left, bottom, left + cut.width, bottom + cut.height))
            }
        }
        let outline = cuts.dropFirst().reduce(cuts[0]) { $0.union($1) }
        return ViaDefinition(name: "\(rule.name)_\(columns)x\(lines)_\(outline.x0)_\(outline.y0)",
                             lower: LayerRect(rule.lower, outline.expanded(x: rule.lowerEnclosure.x, y: rule.lowerEnclosure.y)),
                             cutLayer: rule.cut, cuts: cuts,
                             upper: LayerRect(rule.upper, outline.expanded(x: rule.upperEnclosure.x, y: rule.upperEnclosure.y)))
    }

    private func measurements(_ state: PhysicalState) -> [Measurement] {
        var area: [String: Int64] = [:]
        for net in state.supplyNets { for shape in net.shapes where shape.role != .patch { area[shape.layer, default: 0] += shape.rect.area } }
        return [
            Measurement(name: "supplyShapes", unit: "count", value: Int64(state.supplyNets.reduce(0) { $0 + $1.shapes.count })),
            Measurement(name: "supplyVias", unit: "count", value: Int64(state.supplyNets.reduce(0) { $0 + $1.vias.count })),
        ] + area.keys.sorted().map {
            Measurement(name: "supplyMetalShare", subject: $0, unit: "ppm of core",
                        value: Int64(Double(area[$0] ?? 0) / Double(state.core.area) * 1_000_000))
        }
    }
}
