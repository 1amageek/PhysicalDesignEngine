import PhysicalDesignModel

extension StateChecks {
    /// Compares the cell area of every tile with the row area that everything else leaves free.
    func densityOutcome(_ scope: PlacementScope?) throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        let name = "Cells that the placement can move, in each tile of the core", source = "placement request"
        guard let scope else {
            return log.outcome(.placementDensity, scope: name, source: source, absent: "The revision is no placement.")
        }
        let tiles = TileGrid(area: state.core, side: scope.density.tile)
        try budget.spend(tiles.count + state.instances.count)
        var cells = [Int64](repeating: 0, count: tiles.count), free = cells
        var obstacles = state.blockages.filter { $0.layer == nil }.map(\.rect)
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            let outline = master.outline(at: pose)
            if scope.allows(instance, rules) {
                tiles.forEachTile(overlapping: outline) { cells[$0] += $1 }
            } else {
                obstacles.append(outline)
            }
        }
        let index = SpatialIndex(obstacles)
        for row in state.rows {
            guard let extent = row.extent(rules), let site = rules.sites[row.site] else { continue }
            let blocking = index.indices(touching: extent).map { index.rects[$0] }
            try budget.spend(blocking.count + tiles.columns)
            for range in PhysicalState.freeSites(of: extent, siteWidth: site.width, blockages: blocking) {
                let rect = Rect(extent.x0 + range.lowerBound * site.width, extent.y0, extent.x0 + range.upperBound * site.width, extent.y1)
                tiles.forEachTile(overlapping: rect) { free[$0] += $1 }
            }
        }
        for tile in cells.indices where cells[tile] > 0 {
            log.checkedObjects += 1
            let allowed = scope.density.allowedArea(of: free[tile])
            guard cells[tile] > allowed else { continue }
            log.add(.init(rule: "placementDensity", objects: ["core"], region: tiles.rect(column: tile % tiles.columns, line: tile / tiles.columns),
                          measured: cells[tile], required: allowed))
        }
        return log.outcome(.placementDensity, scope: name, source: source, absent: "The placement has no movable cell.")
    }

    /// Reports movable instances without a place.
    func addUnplaced(_ scope: PlacementScope, to log: inout ViolationLog) throws {
        for instance in state.instances where instance.pose == nil && scope.allows(instance, rules) {
            try budget.spend()
            log.checkedObjects += 1
            log.add(.init(rule: "placed", objects: [instance.name]))
        }
    }

    /// Returns the names of the movable instances that have another place than in the base.
    func movedInstances(from base: PhysicalState, _ scope: PlacementScope) -> Set<String> {
        let poses = Dictionary(state.instances.map { ($0.name, $0.pose) }, uniquingKeysWith: { first, _ in first })
        return Set(base.instances.lazy.filter { scope.allows($0, rules) && poses[$0.name] != $0.pose }.map(\.name))
    }

    /// Reports changes of instances and nets other than new places of movable instances.
    ///
    /// - Parameter base: The base without the metal and the protection cells of the nets whose pins moved.
    func addPlacementChanges(from base: PhysicalState, _ scope: PlacementScope, to log: inout ViolationLog) throws {
        log.checkedObjects += 2
        if base.instances.count != state.instances.count { log.add(.init(rule: "preserved", objects: ["instances"])) }
        for (old, new) in zip(base.instances, state.instances) {
            try budget.spend()
            guard old != new else { continue }
            var expected = old
            if scope.allows(old, rules) { expected.pose = new.pose }
            if expected != new { log.add(.init(rule: "preserved", objects: [old.name])) }
        }
        if base.nets.count != state.nets.count { log.add(.init(rule: "preserved", objects: ["nets"])) }
        for (old, new) in zip(base.nets, state.nets) {
            try budget.spend(old.terminals.count + 1)
            if new != old { log.add(.init(rule: "preserved", objects: [old.name])) }
        }
    }
}
