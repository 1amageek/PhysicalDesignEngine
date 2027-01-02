import PhysicalDesignModel

/// Evaluates identity, correspondence, placement and preservation rules.
struct StateChecks {
    let state: PhysicalState
    let design: MappedDesign
    let rules: ProcessRules
    let bufferMasters: Set<String>
    let limit: Int
    let budget: ExecutionBudget

    // MARK: Range

    /// Returns the outcome that ends the examination when a number is too large to compute with.
    func rangeOutcome() throws -> CheckOutcome? {
        var log = ViolationLog(limit: limit)
        func add(_ value: Int64, _ object: String, _ region: Rect? = nil) {
            log.add(.init(rule: "coordinateRange", objects: [object], region: region, measured: value, required: AdmittedRange.limit))
        }
        try state.forEachNumber { value, object in
            try budget.spend()
            if !AdmittedRange.contains(value) { add(value, object) }
        }
        // Without numbers of the range, no placed shape can be computed.
        guard log.count == 0 else { return log.outcome(.structure, scope: Self.scope, source: "state model") }
        func placed(_ rect: Rect, _ object: String) {
            if let value = [rect.x0, rect.y0, rect.x1, rect.y1].first(where: { !AdmittedRange.contains($0) }) { add(value, object, rect) }
        }
        try state.forEachElement(rules) { element in
            try budget.spend()
            placed(element.rect, element.object)
        }
        var extents: [String: Rect] = [:]
        for instance in state.instances {
            try budget.spend()
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            let extent: Rect
            if let known = extents[instance.master] {
                extent = known
            } else {
                let shapes = master.pins.flatMap(\.shapes).map(\.rect) + master.obstructions.map(\.shape.rect) + master.wells.map(\.rect)
                try budget.spend(shapes.count)
                extent = shapes.reduce(Rect(0, 0, master.width, master.height)) { $0.union($1) }
                extents[instance.master] = extent
            }
            placed(master.place(extent, at: pose), instance.name)
        }
        return log.count == 0 ? nil : log.outcome(.structure, scope: Self.scope, source: "state model")
    }

    // MARK: Structure

    private static let scope = "All objects of the state"

    func structureOutcomes() throws -> [CheckOutcome] {
        var log = ViolationLog(limit: limit), grid = ViolationLog(limit: limit)
        func unique(_ names: [String], _ kind: String) throws {
            try budget.spend(names.count)
            log.checkedObjects += names.count
            var seen: Set<String> = []
            for name in names where !seen.insert(name).inserted {
                log.add(.init(rule: "uniqueIdentity", objects: ["\(kind) \(name)"]))
            }
        }
        try unique(state.rows.map(\.name), "row")
        try unique(state.instances.map(\.name), "instance")
        try unique(state.ports.map(\.name), "port")
        try unique(state.nets.map(\.name) + state.supplyNets.map(\.name), "net")
        try unique(state.wireRules.map(\.name), "wire rule")
        for rule in state.wireRules { try unique(rule.layers.map { "\(rule.name) \($0.layer)" }, "layer of wire rule") }
        for net in state.supplyNets { try unique(net.shields.map { "\(net.name) \($0.net)" }, "shield") }
        try unique(state.regions.map(\.name), "region")
        try unique(state.domains.map(\.name), "domain")
        try unique(state.viaDefinitions.map(\.name) + rules.vias.keys.sorted(), "via definition")
        if state.databaseUnitsPerMicron != rules.databaseUnitsPerMicron {
            log.add(.init(rule: "databaseUnits", objects: [state.designName], measured: state.databaseUnitsPerMicron,
                          required: rules.databaseUnitsPerMicron))
        }
        func atLeast(_ minimum: Int64, _ values: [Int64], _ object: String) {
            for value in values where value < minimum {
                log.add(.init(rule: "leastValue", objects: [object], measured: value, required: minimum))
            }
        }
        for row in state.rows {
            atLeast(1, [row.count], row.name)
            if rules.sites[row.site] == nil { log.add(.init(rule: "knownSite", objects: [row.name, row.site])) }
        }
        for tracks in state.tracks { atLeast(1, [tracks.step, tracks.count], "tracks \(tracks.layer)") }
        for cells in state.routingCells { atLeast(1, [cells.step, cells.count], "routing cells") }
        if let rule = state.tapRule { atLeast(0, [rule.distance], "tap rule") }

        let instances = Set(state.instances.map(\.name))
        for instance in state.instances {
            try budget.spend()
            if rules.masters[instance.master] == nil {
                log.add(.init(rule: "knownMaster", objects: [instance.name, instance.master]))
            }
        }
        for region in state.regions {
            try budget.spend(region.instances.count)
            for instance in region.instances where !instances.contains(instance) {
                log.add(.init(rule: "knownInstance", objects: [region.name, instance]))
            }
        }
        let nets = Set(state.nets.map(\.name)), wireRules = Set(state.wireRules.map(\.name))
        for net in state.nets {
            guard let rule = net.rule, !wireRules.contains(rule) else { continue }
            log.add(.init(rule: "knownWireRule", objects: [net.name, rule]))
        }
        for rule in state.wireRules {
            for layer in rule.layers {
                atLeast(1, [layer.width, layer.spacing], rule.name)
                if rules.layer(layer.layer)?.kind != .routing { log.add(.init(rule: "knownLayer", objects: [rule.name, layer.layer])) }
            }
        }
        for net in state.supplyNets {
            for shield in net.shields where !nets.contains(shield.net) { log.add(.init(rule: "knownNet", objects: [net.name, shield.net])) }
        }
        try addWireAndViaViolations(to: &log)
        try state.forEachElement(rules) { element in
            try budget.spend()
            if let name = element.layer {
                let kind = rules.layer(name)?.kind
                let isKnown = switch element.kind {
                case .cut: kind == .cut
                case .blockage: kind != nil
                default: kind == .routing
                }
                if !isKnown { log.add(.init(rule: "knownLayer", objects: [element.object, name])) }
            }
            let rect = element.rect, isMetal = element.kind == .metal || element.kind == .cut
            if rect.width == 0 || rect.height == 0, element.kind != .tracks, element.kind != .routingCells {
                log.add(.init(rule: "positiveExtent", objects: [element.object], layer: element.layer, region: rect))
            }
            // Outlines of cells belong to the library, so only their position is constructed.
            guard isMetal || element.kind == .instance || element.kind == .row else { return }
            grid.checkedObjects += 1
            let values = isMetal ? [rect.x0, rect.y0, rect.x1, rect.y1] : [rect.x0, rect.y0]
            if let value = values.first(where: { $0 % rules.manufacturingGrid != 0 }) {
                grid.add(.init(rule: "manufacturingGrid", objects: [element.object], layer: element.layer, region: rect,
                               measured: value, required: rules.manufacturingGrid))
            }
        }
        return [log.outcome(.structure, scope: Self.scope, source: "state model"),
                grid.outcome(.manufacturingGrid, scope: "Rows, cell positions, constructed metal and cuts", source: "MANUFACTURINGGRID")]
    }

    /// Reports wires that are not parallel to an axis and vias that do not join neighboring layers.
    private func addWireAndViaViolations(to log: inout ViolationLog) throws {
        let definitions = Dictionary(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<String> = Set(definitions.keys)
        func add(_ vias: [PhysicalState.Via], _ net: String) throws {
            for via in vias {
                try budget.spend()
                if definitions[via.definition] == nil, rules.vias[via.definition] == nil {
                    log.add(.init(rule: "knownViaDefinition", objects: [net, via.definition]))
                }
                used.insert(via.definition)
            }
        }
        for net in state.nets {
            try budget.spend(net.wires.count + 1)
            for wire in net.wires where wire.from.x != wire.to.x && wire.from.y != wire.to.y {
                log.add(.init(rule: "axisParallelWire", objects: [net.name], layer: wire.layer))
            }
            try add(net.vias, net.name)
        }
        for net in state.supplyNets {
            try add(net.vias, net.name)
            for shield in net.shields { try add(shield.vias, net.name) }
        }
        for name in used.sorted() {
            try budget.spend()
            guard let definition = definitions[name] ?? rules.vias[name] else { continue }
            if !rules.joinsNeighbors(definition) {
                log.add(.init(rule: "viaLayers", objects: [name, definition.lower.layer, definition.cutLayer, definition.upper.layer]))
            }
            if definition.cuts.isEmpty { log.add(.init(rule: "viaWithoutCut", objects: [name])) }
        }
    }

    // MARK: Preservation

    func preservationOutcome(base: PhysicalState?, changed: Set<StatePart>, _ scope: OperationScope?) throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        guard var base else {
            return log.outcome(.preservation, scope: "Parts outside the operation", source: "base revision",
                               absent: "The operation has no base revision.")
        }
        // Both sides lose what the operation can replace. The rest must agree.
        var state = state
        if let scope {
            try budget.spend(2 * (base.instances.count + base.nets.count))
            switch scope {
            case .placement(let placement): base = base.unrouting(base.netNames(touching: movedInstances(from: base, placement)))
            case .routing(let routing): (base, state) = (base.unrouting(routing.nets), state.unrouting(routing.nets))
            }
        }
        func same<Value: Equatable>(_ part: StatePart, _ name: String, _ value: KeyPath<PhysicalState, Value>) {
            guard !changed.contains(part) else { return }
            log.checkedObjects += 1
            if base[keyPath: value] != state[keyPath: value] { log.add(.init(rule: "preserved", objects: [name])) }
        }
        func same<Value: Equatable>(_ part: StatePart, _ name: String, _ values: KeyPath<PhysicalState, [Value]>) throws {
            guard !changed.contains(part) else { return }
            log.checkedObjects += 1
            let first = base[keyPath: values], second = state[keyPath: values]
            var isEqual = first.count == second.count
            for (one, other) in zip(first, second) where isEqual {
                try budget.spend()
                isEqual = one == other
            }
            if !isEqual { log.add(.init(rule: "preserved", objects: [name])) }
        }
        same(.frame, "design", \.designName)
        same(.frame, "database units", \.databaseUnitsPerMicron)
        same(.frame, "die", \.die)
        same(.frame, "core", \.core)
        same(.frame, "tap rule", \.tapRule)
        try same(.frame, "rows", \.rows)
        try same(.frame, "tracks", \.tracks)
        try same(.frame, "routing cells", \.routingCells)
        try same(.frame, "regions", \.regions)
        try same(.frame, "blockages", \.blockages)
        try same(.instances, "instances", \.instances)
        try same(.ports, "ports", \.ports)
        try same(.nets, "nets", \.nets)
        try same(.nets, "wire rules", \.wireRules)
        try same(.supply, "domains", \.domains)
        try same(.supply, "supply nets", \.supplyNets)
        try same(.viaDefinitions, "via definitions", \.viaDefinitions)
        try same(.fill, "fill", \.fill)
        if let placement = scope?.placement { try addPlacementChanges(from: base, placement, to: &log) }
        if let routing = scope?.routing { try addForeignProtection(routing, to: &log) }
        return log.outcome(.preservation, scope: "Parts outside the operation", source: "base revision")
    }
}
