extension PhysicalState {
    /// Calls `body` with every number of the state and the name of the object that holds it.
    ///
    /// A test compares this enumeration with the stored properties of the state.
    public func forEachNumber(_ body: (_ value: Int64, _ object: String) throws -> Void) rethrows {
        func rect(_ rect: Rect, _ object: String) throws {
            try body(rect.x0, object)
            try body(rect.y0, object)
            try body(rect.x1, object)
            try body(rect.y1, object)
        }
        func point(_ point: Point, _ object: String) throws {
            try body(point.x, object)
            try body(point.y, object)
        }
        try body(databaseUnitsPerMicron, "database units")
        try rect(die, "die")
        try rect(core, "core")
        for row in rows {
            try point(row.origin, row.name)
            try body(row.count, row.name)
        }
        for tracks in tracks { for value in [tracks.start, tracks.step, tracks.count] { try body(value, "tracks \(tracks.layer)") } }
        for cells in routingCells { for value in [cells.start, cells.step, cells.count] { try body(value, "routing cells") } }
        for region in regions { for shape in region.rects { try rect(shape, region.name) } }
        for blockage in blockages { try rect(blockage.rect, "blockage") }
        if let tapRule { try body(tapRule.distance, "tap rule") }
        for instance in instances { if let pose = instance.pose { try point(pose.at, instance.name) } }
        for port in ports { for shape in port.shapes { try rect(shape.rect, port.name) } }
        for net in nets {
            for wire in net.wires {
                try point(wire.from, net.name)
                try point(wire.to, net.name)
                for value in [wire.width, wire.fromExtension, wire.toExtension] { try body(value, net.name) }
            }
            for patch in net.patches { try rect(patch.rect, net.name) }
            for via in net.vias { try point(via.at, net.name) }
        }
        for rule in wireRules { for layer in rule.layers { for value in [layer.width, layer.spacing] { try body(value, rule.name) } } }
        for domain in domains { try rect(domain.region, domain.name) }
        for net in supplyNets {
            for source in net.sources { try rect(source.rect, net.name) }
            for shape in net.shapes { try rect(shape.rect, net.name) }
            for via in net.vias { try point(via.at, net.name) }
            for shield in net.shields {
                for shape in shield.shapes { try rect(shape.rect, net.name) }
                for via in shield.vias { try point(via.at, net.name) }
            }
        }
        for via in viaDefinitions {
            try rect(via.lower.rect, via.name)
            try rect(via.upper.rect, via.name)
            for cut in via.cuts { try rect(cut, via.name) }
        }
        for shape in fill { try rect(shape.rect, "fill") }
    }
}
