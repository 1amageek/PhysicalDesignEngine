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

    /// A placed macro of one domain.
    private struct Macro {
        let name: String
        let master: ProcessRules.Master
        let pose: PhysicalState.Instance.Pose
        var outline: Rect { master.outline(at: pose) }
    }

    private let rules: ProcessRules
    private let budget: ExecutionBudget

    public init(rules: ProcessRules, budget: ExecutionBudget) {
        self.rules = rules
        self.budget = budget
    }

    /// Returns `base` with the requested grid in place of any earlier one and without fill.
    ///
    /// - Throws: `Refusal` when a decision contradicts the process or a grid part cannot exist.
    public func build(_ parameters: PowerGridParameters, on base: PhysicalState) throws -> Candidate {
        try AdmittedRange.require(in: parameters, field: "parameters")
        try budget.spend(base.nets.count)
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
            guard base.die.contains(region) else {
                throw Refusal.input("domain_outside_die", field: "\(field).region", "The region of \(domain.name) leaves the die.",
                                    correction: "Supply a region inside the die.")
            }
            try budget.spend(base.instances.count)
            if let other = domains.first(where: { $0.region.overlaps(region) }) {
                throw Refusal.input("domain_overlap", field: field, "Domains \(other.name) and \(domain.name) overlap.",
                                    correction: "Supply regions without a common area.")
            }
            domains.append(.init(name: domain.name, region: region, pinNets: domain.pinNets))
            var shapes: [String: [Shape]] = [:]
            try addRails(domain, region: region, field: field, base: base, to: &shapes)
            let macros = base.instances.compactMap { instance -> Macro? in
                guard let master = rules.masters[instance.master], master.kind == .block, let pose = instance.pose else { return nil }
                let macro = Macro(name: instance.name, master: master, pose: pose)
                return region.overlaps(macro.outline) ? macro : nil
            }
            // Parts of straps that a macro cut. One without a via would be floating metal.
            var loose = try addStraps(domain, region: region, field: field, macros: macros, to: &shapes)
            var vias: [String: [PhysicalState.Via]] = [:]
            for connection in domain.connections {
                try connect(connection, field: field, pins: supplyPins(of: macros, on: connection.from, pinNets: domain.pinNets),
                            shapes: &shapes, vias: &vias, definitions: &definitions, loose: &loose)
            }
            // Without a via, the part would be floating metal. The grid would then have less metal than requested.
            if let (net, part) = shapes.sorted(by: { $0.key < $1.key }).lazy.compactMap({ net, metal in
                metal.first { loose.contains($0) }.map { (net, $0) } }).first {
                throw Refusal(.infeasible, code: "strap_without_connection", subject: "\(net) \(part.layer) \(part.rect)",
                              "A macro cuts the strap, and no requested connection joins this part to the grid.")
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
        // A shield goes with the wires of its net. The checks find one that the new grid does not reach.
        let shields = Dictionary(base.supplyNets.map { ($0.name, $0.shields) }, uniquingKeysWith: { first, _ in first })
        if let (name, _) = shields.sorted(by: { $0.key < $1.key }).first(where: { nets[$0.key] == nil && !$0.value.isEmpty }) {
            throw Refusal.input("shielding_supply", field: "parameters.supplies", "The supply net \(name) shields routed nets.", correction: "Declare the supply net.")
        }
        var state = base.withoutFill()
        state.domains = domains
        state.supplyNets = nets.map { name, net in
            .init(name: name, use: net.use, sources: net.sources, shapes: net.shapes, vias: net.vias, shields: shields[name] ?? [])
        }
        state.viaDefinitions = Array(definitions.values)
        return Candidate(state: state, measurements: try measurements(state))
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
            try budget.spend(master.pins.reduce(0) { $0 + $1.shapes.count })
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

    /// Adds the straps and returns the parts of those that a macro cut.
    private func addStraps(_ domain: PowerGridParameters.Domain, region: Rect, field: String, macros: [Macro],
                           to shapes: inout [String: [Shape]]) throws -> Set<Shape> {
        var parts: Set<Shape> = []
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
            let holes = try holes(in: straps.layer, macros: macros, halo: domain.macroHalo, field: field)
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
                    let crossed = holes.filter { $0.overlaps(rect) }
                    try budget.spend(holes.count)
                    var start = isVertical ? rect.y0 : rect.x0
                    func add(to end: Int64) {
                        guard end > start else { return }
                        let part = Shape(layer: straps.layer, rect: isVertical ? Rect(rect.x0, start, rect.x1, end)
                            : Rect(start, rect.y0, end, rect.y1), role: .strap)
                        shapes[net, default: []].append(part)
                        if !crossed.isEmpty { parts.insert(part) }
                    }
                    for hole in crossed.sorted(by: { isVertical ? $0.y0 < $1.y0 : $0.x0 < $1.x0 }) {
                        add(to: isVertical ? hole.y0 : hole.x0)
                        start = max(start, isVertical ? hole.y1 : hole.x1)
                    }
                    add(to: isVertical ? rect.y1 : rect.x1)
                    placed.insert(net)
                }
                group += straps.pitch
            }
            if let absent = straps.nets.first(where: { !placed.contains($0) }) {
                throw Refusal(.infeasible, code: "strap_outside_domain", subject: name,
                              "No strap of \(absent) on \(straps.layer) fits into domain \(domain.name).")
            }
        }
        return parts
    }

    // MARK: Macros

    /// Returns the regions that macros with metal on a layer keep free of straps.
    private func holes(in layer: String, macros: [Macro], halo: Int64?, field: String) throws -> [Rect] {
        let blocking = macros.filter { macro in
            macro.master.obstructions.contains { $0.shape.layer == layer }
                || macro.master.pins.contains { $0.shapes.contains { $0.layer == layer } }
        }
        guard let first = blocking.first else { return [] }
        guard let halo, halo >= 0 else {
            throw Refusal.input("macro_halo", field: "\(field).macroHalo",
                                "\(first.name) has metal on \(layer), and no distance between it and the straps is given.",
                                correction: "Supply a distance of zero or more.")
        }
        return blocking.map { $0.outline.expanded(x: halo, y: halo) }
    }

    /// Returns the metal of the supply pins of macros on one layer by net.
    private func supplyPins(of macros: [Macro], on layer: String, pinNets: [String: String]) throws -> [String: [Rect]] {
        var pins: [String: [Rect]] = [:]
        for macro in macros {
            for pin in macro.master.pins where pin.use == .power || pin.use == .ground {
                guard let net = pinNets[pin.name] else { continue }
                try budget.spend(pin.shapes.count)
                pins[net, default: []] += pin.shapes.filter { $0.layer == layer }.map { macro.master.place($0.rect, at: macro.pose) }
            }
        }
        return pins.mapValues { $0.sorted() }
    }

    // MARK: Vias

    private func connect(_ connection: PowerGridParameters.Connection, field: String, pins: [String: [Rect]],
                         shapes: inout [String: [Shape]], vias: inout [String: [PhysicalState.Via]],
                         definitions: inout [String: ViaDefinition], loose: inout Set<Shape>) throws {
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
                    guard let arrays = try arrays(stack, in: crossing, lower: shape.rect, upper: upper[other].rect) else {
                        throw Refusal(.infeasible, code: "via_does_not_fit", subject: connection.rules.joined(separator: ", "),
                                      "A crossing of \(crossing.width) by \(crossing.height) has no room for one cut of each rule with its enclosure.")
                    }
                    loose.remove(shape)
                    loose.remove(upper[other])
                    try place(arrays, at: crossing, net: net, shapes: &shapes, vias: &vias, definitions: &definitions)
                }
            }
            // A strap can meet a pin only at its edge. The pin then needs another crossing, which the checks verify.
            var used: [Int: [Rect]] = [:]
            for pin in pins[net] ?? [] {
                for other in index.indices(touching: pin) {
                    try budget.spend(1 + (used[other]?.count ?? 0))
                    guard let crossing = pin.intersection(upper[other].rect), crossing.width > 0, crossing.height > 0,
                          used[other]?.contains(where: { $0.touches(crossing) }) != true,
                          let arrays = try arrays(stack, in: crossing, lower: pin, upper: upper[other].rect) else { continue }
                    used[other, default: []].append(crossing)
                    loose.remove(upper[other])
                    try place(arrays, at: crossing, net: net, shapes: &shapes, vias: &vias, definitions: &definitions)
                }
            }
        }
    }

    /// Adds a stack of via arrays with the metal that joins them on the layers between.
    private func place(_ arrays: [ViaDefinition], at crossing: Rect, net: String, shapes: inout [String: [Shape]],
                       vias: inout [String: [PhysicalState.Via]], definitions: inout [String: ViaDefinition]) throws {
        let anchor = anchor(of: crossing)
        for (level, definition) in arrays.enumerated() {
            if let existing = definitions[definition.name], existing != definition {
                throw Refusal(.inputContract, code: "via_name", subject: definition.name, "Two via arrays have the same name.")
            }
            definitions[definition.name] = definition
            vias[net, default: []].append(.init(definition: definition.name, at: anchor))
            guard level > 0 else { continue }
            let patch = crossing.union(arrays[level - 1].upper.rect.offset(by: anchor))
                .union(definition.lower.rect.offset(by: anchor))
            shapes[net, default: []].append(Shape(layer: definition.lower.layer, rect: patch, role: .patch))
        }
    }

    /// Returns the grid point at or next to the center of a crossing. It is the position of the vias.
    private func anchor(of crossing: Rect) -> Point {
        func snapped(_ value: Int64) -> Int64 { Int64((Double(value) / Double(rules.manufacturingGrid)).rounded(.down)) * rules.manufacturingGrid }
        return Point(snapped(crossing.center.x), snapped(crossing.center.y))
    }

    /// Returns one array for each rule, or `nil` when the metal of one does not fit.
    ///
    /// The metal of the lowest and highest rule stays inside the shapes that cross. Layers between
    /// them have no other metal here, so theirs can be larger than the crossing.
    private func arrays(_ stack: [ProcessRules.ViaRule], in crossing: Rect, lower: Rect, upper: Rect) throws -> [ViaDefinition]? {
        var arrays: [ViaDefinition] = []
        for (level, rule) in stack.enumerated() {
            guard let array = try array(rule, in: crossing, lower: level == 0 ? lower : nil,
                                    upper: level == stack.count - 1 ? upper : nil) else { return nil }
            arrays.append(array)
        }
        return arrays
    }

    /// Returns the largest array of the rule whose metal stays inside the crossing, or a single line of
    /// cuts when the crossing is narrower than that.
    private func array(_ rule: ProcessRules.ViaRule, in crossing: Rect, lower: Rect?, upper: Rect?) throws -> ViaDefinition? {
        let margin = Point(max(rule.lowerEnclosure.x, rule.upperEnclosure.x), max(rule.lowerEnclosure.y, rule.upperEnclosure.y))
        let cut = rule.cutRect
        func counts(_ pitch: Point) -> (columns: Int64, lines: Int64) {
            (max(1, (crossing.width - 2 * margin.x - cut.width) / pitch.x + 1), max(1, (crossing.height - 2 * margin.y - cut.height) / pitch.y + 1))
        }
        var pitch = rule.cutPitch
        var (columns, lines) = counts(pitch)
        if let rule = rules.layer(rule.cut)?.adjacentCutSpacing, isCrowded(cut, pitch, columns, lines, rule) {
            pitch = Point(max(pitch.x, cut.width + rule.spacing), max(pitch.y, cut.height + rule.spacing))
            (columns, lines) = counts(pitch)
        }
        let size = Point((columns - 1) * pitch.x + cut.width, (lines - 1) * pitch.y + cut.height)
        // The first cut is snapped so that every cut lies on the manufacturing grid.
        let grid = rules.manufacturingGrid
        func start(_ center: Int64, _ size: Int64, _ bounds: [(low: Int64, high: Int64)?]) -> Int64? {
            var low = Int64((Double(center - size / 2) / Double(grid)).rounded(.down)) * grid
            // An array at the end of a shape moves inwards until its metal is inside.
            for bound in bounds.compactMap({ $0 }) where low < bound.low { low = bound.low + (grid - bound.low % grid) % grid }
            for bound in bounds.compactMap({ $0 }) where low + size > bound.high { low = bound.high - size - (bound.high - size) % grid }
            return bounds.allSatisfy { bound in bound.map { $0.low <= low && low + size <= $0.high } ?? true } ? low : nil
        }
        let anchor = anchor(of: crossing)
        let inner = [lower?.expanded(x: -rule.lowerEnclosure.x, y: -rule.lowerEnclosure.y),
                     upper?.expanded(x: -rule.upperEnclosure.x, y: -rule.upperEnclosure.y)]
        guard let left = start(anchor.x, size.x, inner.map { $0.map { ($0.x0, $0.x1) } }),
              let bottom = start(anchor.y, size.y, inner.map { $0.map { ($0.y0, $0.y1) } }) else { return nil }
        let x = left - anchor.x, y = bottom - anchor.y
        var cuts: [Rect] = []
        for column in 0..<columns {
            for line in 0..<lines {
                try budget.spend()
                let left = x + column * pitch.x, bottom = y + line * pitch.y
                cuts.append(Rect(left, bottom, left + cut.width, bottom + cut.height))
            }
        }
        let outline = Rect(x, y, x + size.x, y + size.y)
        return ViaDefinition(name: "\(rule.name)_\(columns)x\(lines)_\(outline.x0)_\(outline.y0)",
                             lower: LayerRect(rule.lower, outline.expanded(x: rule.lowerEnclosure.x, y: rule.lowerEnclosure.y)),
                             cutLayer: rule.cut, cuts: cuts,
                             upper: LayerRect(rule.upper, outline.expanded(x: rule.upperEnclosure.x, y: rule.upperEnclosure.y)))
    }

    /// Returns whether a cut in the middle of an array has the neighbors and distances that the rule forbids.
    private func isCrowded(_ cut: Rect, _ pitch: Point, _ columns: Int64, _ lines: Int64,
                           _ rule: ProcessRules.Layer.AdjacentCutSpacing) -> Bool {
        var count = 0, isClose = false
        for column in 0..<min(columns, 5) {
            for line in 0..<min(lines, 5) where column != min(columns, 5) / 2 || line != min(lines, 5) / 2 {
                let x = max(0, abs(column - min(columns, 5) / 2) * pitch.x - cut.width)
                let y = max(0, abs(line - min(lines, 5) / 2) * pitch.y - cut.height)
                let square = x * x + y * y
                if square < rule.within * rule.within { count += 1 }
                if square < rule.spacing * rule.spacing { isClose = true }
            }
        }
        return isClose && count >= rule.count
    }

    private func measurements(_ state: PhysicalState) throws -> [Measurement] {
        var area: [String: Double] = [:]
        for net in state.supplyNets {
            try budget.spend(net.shapes.count)
            for shape in net.shapes where shape.role != .patch { area[shape.layer, default: 0] += Double(shape.rect.area) }
        }
        return [
            Measurement(name: "supplyShapes", unit: "count", value: Int64(state.supplyNets.reduce(0) { $0 + $1.shapes.count })),
            Measurement(name: "supplyVias", unit: "count", value: Int64(state.supplyNets.reduce(0) { $0 + $1.vias.count })),
        ] + (try area.keys.sorted().map {
            Measurement(name: "supplyMetalShare", subject: $0, unit: "ppm of core",
                        value: try Measurement.partsPerMillion(area[$0] ?? 0, of: state.core.area))
        })
    }
}
