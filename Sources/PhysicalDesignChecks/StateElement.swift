import PhysicalDesignModel

/// One geometric object of a state at its place in the design.
struct StateElement {
    enum Kind {
        case core, row, tracks, routingCells, region, blockage, instance, domain
        /// Metal and cuts that belong to the implementation.
        case metal, cut
        /// Shapes that describe metal of another owner or an intention.
        case supplySource
    }

    let kind: Kind
    let object: String
    let layer: String?
    let rect: Rect
}

extension PhysicalState {
    /// Calls `body` with every geometric object of the state.
    ///
    /// Objects whose site, master or via definition is unknown have no geometry. The
    /// structure check reports them.
    func forEachElement(_ rules: ProcessRules, _ body: (StateElement) throws -> Void) rethrows {
        func add(_ kind: StateElement.Kind, _ object: String, _ layer: String?, _ rect: Rect) throws {
            try body(StateElement(kind: kind, object: object, layer: layer, rect: rect))
        }
        try add(.core, "core", nil, core)
        for row in rows {
            if let rect = row.extent(rules) { try add(.row, row.name, nil, rect) }
        }
        func lines(_ axis: Tracks.Axis, _ start: Int64, _ step: Int64, _ count: Int64) -> Rect {
            let end = start + step * (count - 1)
            return axis == .x ? Rect(start, die.y0, end, die.y1) : Rect(die.x0, start, die.x1, end)
        }
        for tracks in tracks { try add(.tracks, "tracks", tracks.layer, lines(tracks.axis, tracks.start, tracks.step, tracks.count)) }
        for cells in routingCells { try add(.routingCells, "routing cells", nil, lines(cells.axis, cells.start, cells.step, cells.count)) }
        for region in regions { for rect in region.rects { try add(.region, region.name, nil, rect) } }
        for blockage in blockages { try add(.blockage, "blockage", blockage.layer, blockage.rect) }
        for instance in instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try add(.instance, instance.name, nil, master.outline(at: pose))
        }
        for port in ports { for shape in port.shapes { try add(.metal, port.name, shape.layer, shape.rect) } }
        let definitions = Dictionary(viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func add(_ vias: [Via], _ net: String) throws {
            for via in vias {
                guard let definition = definitions[via.definition] ?? rules.vias[via.definition] else { continue }
                try add(.metal, net, definition.lower.layer, definition.lower.rect.offset(by: via.at))
                try add(.metal, net, definition.upper.layer, definition.upper.rect.offset(by: via.at))
                for cut in definition.cuts { try add(.cut, net, definition.cutLayer, cut.offset(by: via.at)) }
            }
        }
        for net in nets {
            for wire in net.wires { try add(.metal, net.name, wire.layer, wire.rect) }
            for patch in net.patches { try add(.metal, net.name, patch.layer, patch.rect) }
            try add(net.vias, net.name)
        }
        for domain in domains { try add(.domain, domain.name, nil, domain.region) }
        for net in supplyNets {
            for source in net.sources { try add(.supplySource, net.name, source.layer, source.rect) }
            for shape in net.shapes { try add(.metal, net.name, shape.layer, shape.rect) }
            try add(net.vias, net.name)
            for shield in net.shields {
                for shape in shield.shapes { try add(.metal, net.name, shape.layer, shape.rect) }
                try add(shield.vias, net.name)
            }
        }
        for shape in fill { try add(.metal, "fill", shape.layer, shape.rect) }
    }
}
