import PhysicalDesignModel

/// Evaluates identity, correspondence, placement and preservation rules.
struct StateChecks {
    let state: PhysicalState
    let design: MappedDesign
    let rules: ProcessRules
    let bufferMasters: Set<String>
    let limit: Int
    let budget: ExecutionBudget

    // MARK: Structure

    func structureOutcomes() throws -> [CheckOutcome] {
        var log = ViolationLog(limit: limit), grid = ViolationLog(limit: limit)
        func unique(_ names: [String], _ kind: String) {
            log.checkedObjects += names.count
            var seen: Set<String> = []
            for name in names where !seen.insert(name).inserted {
                log.add(.init(rule: "uniqueIdentity", objects: ["\(kind) \(name)"]))
            }
        }
        unique(state.rows.map(\.name), "row")
        unique(state.instances.map(\.name), "instance")
        unique(state.ports.map(\.name), "port")
        unique(state.nets.map(\.name) + state.supplyNets.map(\.name), "net")
        unique(state.regions.map(\.name), "region")
        unique(state.domains.map(\.name), "domain")
        unique(state.viaDefinitions.map(\.name) + rules.vias.keys.sorted(), "via definition")
        if state.databaseUnitsPerMicron != rules.databaseUnitsPerMicron {
            log.add(.init(rule: "databaseUnits", objects: [state.designName], measured: state.databaseUnitsPerMicron,
                          required: rules.databaseUnitsPerMicron))
        }
        let definitions = Set(state.viaDefinitions.map(\.name)).union(rules.vias.keys)
        let instances = Set(state.instances.map(\.name))
        func layer(_ name: String, _ kind: ProcessRules.Layer.Kind, _ object: String) {
            if rules.layer(name)?.kind != kind { log.add(.init(rule: "knownLayer", objects: [object, name])) }
        }
        func onGrid(_ values: [Int64], _ object: String, layer: String?, _ region: Rect?) {
            grid.checkedObjects += 1
            for value in values where value % rules.manufacturingGrid != 0 {
                grid.add(.init(rule: "manufacturingGrid", objects: [object], layer: layer, region: region,
                               measured: value, required: rules.manufacturingGrid))
                return
            }
        }
        func metal(_ shape: LayerRect, _ object: String) {
            layer(shape.layer, .routing, object)
            let rect = shape.rect
            onGrid([rect.x0, rect.y0, rect.x1, rect.y1], object, layer: shape.layer, rect)
            if rect.width == 0 || rect.height == 0 {
                log.add(.init(rule: "positiveExtent", objects: [object], layer: shape.layer, region: rect))
            }
        }
        for instance in state.instances {
            try budget.spend()
            if rules.masters[instance.master] == nil {
                log.add(.init(rule: "knownMaster", objects: [instance.name, instance.master]))
            }
            if let pose = instance.pose { onGrid([pose.at.x, pose.at.y], instance.name, layer: nil, nil) }
        }
        for port in state.ports { for shape in port.shapes { metal(shape, port.name) } }
        for shape in state.fill { metal(shape, "fill") }
        for blockage in state.blockages { if let name = blockage.layer { layer(name, .routing, "blockage") } }
        for tracks in state.tracks { layer(tracks.layer, .routing, "tracks") }
        for region in state.regions {
            for instance in region.instances where !instances.contains(instance) {
                log.add(.init(rule: "knownInstance", objects: [region.name, instance]))
            }
        }
        func vias(_ vias: [PhysicalState.Via], _ net: String) {
            for via in vias {
                if !definitions.contains(via.definition) {
                    log.add(.init(rule: "knownViaDefinition", objects: [net, via.definition]))
                }
                onGrid([via.at.x, via.at.y], net, layer: nil, Rect(via.at.x, via.at.y, via.at.x, via.at.y))
            }
        }
        for net in state.nets {
            try budget.spend(net.wires.count + net.patches.count + net.vias.count + 1)
            for wire in net.wires {
                if wire.from.x != wire.to.x, wire.from.y != wire.to.y {
                    log.add(.init(rule: "axisParallelWire", objects: [net.name], layer: wire.layer))
                }
                metal(LayerRect(wire.layer, wire.rect), net.name)
            }
            for patch in net.patches { metal(patch, net.name) }
            for guide in net.guides { layer(guide.layer, .routing, net.name) }
            vias(net.vias, net.name)
        }
        for net in state.supplyNets {
            try budget.spend(net.shapes.count + net.vias.count + 1)
            for shape in net.shapes { metal(LayerRect(shape.layer, shape.rect), net.name) }
            for source in net.sources { layer(source.layer, .routing, net.name) }
            vias(net.vias, net.name)
        }
        for definition in state.viaDefinitions {
            metal(definition.lower, definition.name)
            metal(definition.upper, definition.name)
            layer(definition.cutLayer, .cut, definition.name)
            for cut in definition.cuts {
                onGrid([cut.x0, cut.y0, cut.x1, cut.y1], definition.name, layer: definition.cutLayer, cut)
            }
        }
        let bound = Int64(Int32.max)
        for value in [state.die.x0, state.die.y0, state.die.x1, state.die.y1] where abs(value) > bound {
            log.add(.init(rule: "coordinateRange", objects: ["die"], measured: value, required: bound))
        }
        return [log.outcome(.structure, scope: "All objects of the state", source: "state model"),
                grid.outcome(.manufacturingGrid, scope: "Positions, metal and cuts", source: "MANUFACTURINGGRID")]
    }

    // MARK: Correspondence

    func correspondenceOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        if state.designName != design.name {
            log.add(.init(rule: "designName", objects: [state.designName, design.name]))
        }
        let expected = Dictionary(design.instances.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var found: Set<String> = []
        var bufferPins: [String: Set<Terminal>] = [:]
        for instance in state.instances {
            try budget.spend()
            log.checkedObjects += 1
            switch instance.origin {
            case .mapped:
                found.insert(instance.name)
                guard let original = expected[instance.name] else {
                    log.add(.init(rule: "unknownInstance", objects: [instance.name]))
                    continue
                }
                if original.master != instance.master {
                    log.add(.init(rule: "master", objects: [instance.name, instance.master, original.master]))
                }
            case .buffer, .physicalOnly:
                if expected[instance.name] != nil {
                    log.add(.init(rule: "insertedIdentity", objects: [instance.name]))
                }
                if instance.reason.isEmpty { log.add(.init(rule: "insertionReason", objects: [instance.name])) }
                if instance.origin == .buffer {
                    bufferPins[instance.name] = []
                    if !bufferMasters.contains(instance.master) {
                        log.add(.init(rule: "bufferFunction", objects: [instance.name, instance.master]))
                    }
                }
            }
        }
        for instance in design.instances where !found.contains(instance.name) {
            log.add(.init(rule: "missingInstance", objects: [instance.name]))
        }
        let ports = Dictionary(state.ports.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for port in design.ports {
            log.checkedObjects += 1
            if ports[port.name]?.direction != port.direction {
                log.add(.init(rule: "port", objects: [port.name, port.direction.rawValue]))
            }
        }
        let designPorts = Set(design.ports.map(\.name))
        for port in state.ports where !designPorts.contains(port.name) {
            log.add(.init(rule: "unknownPort", objects: [port.name]))
        }

        // Contract each buffer output net into the net that drives the buffer.
        let nets = Dictionary(state.nets.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var contracted: [String: Set<Terminal>] = [:]
        for net in state.nets {
            var root = net.name
            var visited: Set<String> = [root]
            while let parent = nets[root]?.parent {
                try budget.spend()
                guard nets[parent] != nil, visited.insert(parent).inserted else {
                    log.add(.init(rule: "parentNet", objects: [net.name, parent]))
                    break
                }
                root = parent
            }
            var kept: Set<Terminal> = []
            for terminal in net.terminals {
                try budget.spend()
                if case .pin(let instance, _) = terminal, bufferPins[instance] != nil {
                    bufferPins[instance]?.insert(terminal)
                } else if !kept.insert(terminal).inserted {
                    log.add(.init(rule: "repeatedTerminal", objects: [net.name, Self.describe(terminal)]))
                }
            }
            contracted[root, default: []].formUnion(kept)
        }
        let golden = design.terminals()
        for name in Set(golden.keys).union(contracted.keys).sorted() {
            log.checkedObjects += 1
            let expected = golden[name] ?? [], actual = contracted[name] ?? []
            for terminal in expected.subtracting(actual).sorted() {
                log.add(.init(rule: "missingConnection", objects: [name, Self.describe(terminal)]))
            }
            for terminal in actual.subtracting(expected).sorted() {
                log.add(.init(rule: "addedConnection", objects: [name, Self.describe(terminal)]))
            }
        }
        try checkBuffers(bufferPins, nets: nets, &log)
        return log.outcome(.designCorrespondence, scope: "Instances, masters, ports and signal connections after contraction",
                           source: "mapped design")
    }

    /// A buffer joins its input net to an output net whose parent is that input net.
    private func checkBuffers(_ pins: [String: Set<Terminal>], nets: [String: PhysicalState.Net],
                              _ log: inout ViolationLog) throws {
        guard !pins.isEmpty else { return }
        var netOf: [Terminal: String] = [:]
        for net in state.nets { for terminal in net.terminals { netOf[terminal] = net.name } }
        let masters = Dictionary(state.instances.map { ($0.name, $0.master) }, uniquingKeysWith: { first, _ in first })
        let parents = nets.compactMapValues(\.parent)
        var driven: Set<String> = []
        for name in pins.keys.sorted() {
            try budget.spend()
            let master = masters[name].flatMap { rules.masters[$0] }
            func attached(_ direction: PortDirection) -> [String] {
                (master?.pins ?? []).filter { $0.direction == direction && ($0.use == .signal || $0.use == .clock) }
                    .compactMap { netOf[.pin(instance: name, pin: $0.name)] }
            }
            let inputs = attached(.input), outputs = attached(.output)
            guard inputs.count == 1, outputs.count == 1, parents[outputs[0]] == inputs[0] else {
                log.add(.init(rule: "bufferConnection", objects: [name] + inputs + outputs))
                continue
            }
            driven.insert(outputs[0])
        }
        for net in state.nets where net.parent != nil && !driven.contains(net.name) {
            log.add(.init(rule: "parentWithoutBuffer", objects: [net.name]))
        }
    }

    static func describe(_ terminal: Terminal) -> String {
        switch terminal {
        case .port(let name): "port \(name)"
        case .pin(let instance, let pin): "\(instance)/\(pin)"
        }
    }

    // MARK: Placement

    func containmentOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        func inside(_ rect: Rect, _ outer: Rect, _ object: String, _ rule: String, _ layer: String? = nil) {
            log.checkedObjects += 1
            if !outer.contains(rect) { log.add(.init(rule: rule, objects: [object], layer: layer, region: rect)) }
        }
        inside(state.core, state.die, "core", "insideDie")
        for row in state.rows {
            guard let site = rules.sites[row.site] else {
                log.add(.init(rule: "knownSite", objects: [row.name, row.site]))
                continue
            }
            inside(Rect(row.origin.x, row.origin.y, row.origin.x + site.width * row.count, row.origin.y + site.height),
                   state.core, row.name, "insideCore")
        }
        var regions: [String: PhysicalState.Region] = [:]
        for region in state.regions { for instance in region.instances { regions[instance] = region } }
        for instance in state.instances {
            try budget.spend()
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            let outline = ConductorSet.outline(of: master, at: pose)
            inside(outline, master.kind == .pad ? state.die : state.core, instance.name, "insideCore")
            if let region = regions[instance.name], !ConductorChecks.isCovered(outline, by: region.rects) {
                log.add(.init(rule: "insideRegion", objects: [instance.name, region.name], region: outline))
            }
        }
        for port in state.ports { for shape in port.shapes { inside(shape.rect, state.die, port.name, "insideDie", shape.layer) } }
        for net in state.nets {
            for wire in net.wires { inside(wire.rect, state.die, net.name, "insideDie", wire.layer) }
            for patch in net.patches { inside(patch.rect, state.die, net.name, "insideDie", patch.layer) }
        }
        for net in state.supplyNets {
            for shape in net.shapes { inside(shape.rect, state.die, net.name, "insideDie", shape.layer) }
        }
        for shape in state.fill { inside(shape.rect, state.die, "fill", "insideDie", shape.layer) }
        return log.outcome(.containment, scope: "Core, rows, placed instances, ports, metal and fill", source: "state")
    }

    func legalityOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        var outlines: [Rect] = [], names: [String] = []
        let rows = SpatialIndex(state.rows.map { row in
            let site = rules.sites[row.site]
            return Rect(row.origin.x, row.origin.y, row.origin.x + (site?.width ?? 0) * row.count,
                        row.origin.y + (site?.height ?? 0))
        })
        let blockages = SpatialIndex(state.blockages.filter { $0.layer == nil }.map(\.rect))
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try budget.spend()
            log.checkedObjects += 1
            let outline = ConductorSet.outline(of: master, at: pose)
            outlines.append(outline)
            names.append(instance.name)
            if !master.permits(pose.orientation) {
                log.add(.init(rule: "symmetry", objects: [instance.name, instance.master, pose.orientation.rawValue]))
            }
            for index in blockages.indices(touching: outline) where blockages.rects[index].overlaps(outline) {
                log.add(.init(rule: "placementBlockage", objects: [instance.name], region: blockages.rects[index]))
            }
            guard master.kind != .block, master.kind != .pad else { continue }
            guard let site = master.site.flatMap({ rules.sites[$0] }) else {
                log.add(.init(rule: "knownSite", objects: [instance.name, instance.master]))
                continue
            }
            let isLegal = rows.indices(touching: outline).contains { index in
                let row = state.rows[index]
                return row.site == site.name && rows.rects[index].contains(outline) && outline.y0 == row.origin.y
                    && (outline.x0 - row.origin.x) % site.width == 0
                    && (pose.orientation == row.orientation || pose.orientation == row.orientation.mirroredAboutY)
            }
            if !isLegal {
                log.add(.init(rule: "rowAndSite", objects: [instance.name, pose.orientation.rawValue], region: outline))
            }
        }
        let index = SpatialIndex(outlines)
        for (first, outline) in outlines.enumerated() {
            let near = index.indices(touching: outline)
            try budget.spend(near.count)
            for second in near where second > first && outline.overlaps(outlines[second]) {
                log.add(.init(rule: "overlap", objects: [names[first], names[second]], region: outline.intersection(outlines[second])))
            }
        }
        return log.outcome(.cellLegality, scope: "Placed instances", source: "MACRO SITE, SIZE, SYMMETRY",
                           absent: "No instance is placed.")
    }

    func tapOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        guard let rule = state.tapRule else {
            return log.outcome(.tapDistance, scope: "Rows", source: "floorplan request",
                               absent: "The floorplan request states no well tap rule.")
        }
        let taps = SpatialIndex(state.instances.compactMap { instance in
            guard instance.master == rule.master, let pose = instance.pose, let master = rules.masters[instance.master]
            else { return nil }
            return ConductorSet.outline(of: master, at: pose)
        })
        for row in state.rows {
            try budget.spend()
            guard let site = rules.sites[row.site] else { continue }
            log.checkedObjects += 1
            let extent = Rect(row.origin.x, row.origin.y, row.origin.x + site.width * row.count, row.origin.y + site.height)
            var covered = extent.x0
            for tap in taps.indices(touching: extent).map({ taps.rects[$0] }).filter({ extent.contains($0) }).sorted() {
                if tap.x0 - rule.distance > covered { break }
                covered = max(covered, tap.x1 + rule.distance)
            }
            if covered < extent.x1 {
                log.add(.init(rule: "tapDistance", objects: [row.name],
                              region: Rect(covered, extent.y0, extent.x1, extent.y1), required: rule.distance))
            }
        }
        return log.outcome(.tapDistance, scope: "Every point of every row", source: "floorplan request")
    }

    // MARK: Preservation

    func preservationOutcome(base: PhysicalState?, changed: Set<StatePart>) -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        guard let base else {
            return log.outcome(.preservation, scope: "Parts outside the operation", source: "base revision",
                               absent: "The operation has no base revision.")
        }
        func same<Value: Equatable>(_ part: StatePart, _ name: String, _ first: Value, _ second: Value) {
            guard !changed.contains(part) else { return }
            log.checkedObjects += 1
            if first != second { log.add(.init(rule: "preserved", objects: [name])) }
        }
        same(.frame, "design", base.designName, state.designName)
        same(.frame, "database units", base.databaseUnitsPerMicron, state.databaseUnitsPerMicron)
        same(.frame, "die", base.die, state.die)
        same(.frame, "core", base.core, state.core)
        same(.frame, "rows", base.rows, state.rows)
        same(.frame, "tracks", base.tracks, state.tracks)
        same(.frame, "routing cells", base.routingCells, state.routingCells)
        same(.frame, "regions", base.regions, state.regions)
        same(.frame, "blockages", base.blockages, state.blockages)
        same(.frame, "tap rule", base.tapRule, state.tapRule)
        same(.instances, "instances", base.instances, state.instances)
        same(.ports, "ports", base.ports, state.ports)
        same(.nets, "nets", base.nets, state.nets)
        same(.supply, "domains", base.domains, state.domains)
        same(.supply, "supply nets", base.supplyNets, state.supplyNets)
        same(.viaDefinitions, "via definitions", base.viaDefinitions, state.viaDefinitions)
        same(.fill, "fill", base.fill, state.fill)
        return log.outcome(.preservation, scope: "Parts outside the operation", source: "base revision")
    }
}
