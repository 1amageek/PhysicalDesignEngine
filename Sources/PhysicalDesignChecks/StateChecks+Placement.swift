import PhysicalDesignModel

extension StateChecks {
    func containmentOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        let pads = Set(rules.masters.values.lazy.filter { $0.kind == .pad }.map(\.name))
        var inDie: Set<String> = []
        for instance in state.instances where pads.contains(instance.master) { inDie.insert(instance.name) }
        try state.forEachElement(rules) { element in
            try budget.spend()
            log.checkedObjects += 1
            let isInCore = element.kind == .row || (element.kind == .instance && !inDie.contains(element.object))
            if !(isInCore ? state.core : state.die).contains(element.rect) {
                log.add(.init(rule: isInCore ? "insideCore" : "insideDie", objects: [element.object], layer: element.layer, region: element.rect))
            }
        }
        try addRegionViolations(to: &log)
        return log.outcome(.containment, scope: "Every object of the state; cells of regions", source: "state")
    }

    /// Reports cells outside their region and other cells inside a region.
    private func addRegionViolations(to log: inout ViolationLog) throws {
        guard !state.regions.isEmpty else { return }
        var members: [String: Set<Int>] = [:], owners: [Int] = []
        var index = SpatialIndex()
        for (number, region) in state.regions.enumerated() {
            try budget.spend(region.instances.count + region.rects.count)
            for instance in region.instances { members[instance, default: []].insert(number) }
            for rect in region.rects {
                index.insert(rect)
                owners.append(number)
            }
        }
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            let outline = master.outline(at: pose), near = index.indices(touching: outline)
            try budget.spend(near.count + 1)
            let own = members[instance.name] ?? []
            for number in own.sorted() where !RectCover.contains(outline, in: near.filter { owners[$0] == number }.map { index.rects[$0] }) {
                log.add(.init(rule: "insideRegion", objects: [instance.name, state.regions[number].name], region: outline))
            }
            let entered = Set(near.filter { index.rects[$0].overlaps(outline) }.map { owners[$0] })
            for number in entered.subtracting(own).sorted() {
                log.add(.init(rule: "foreignInstance", objects: [instance.name, state.regions[number].name], region: outline))
            }
        }
    }

    /// - Parameter placement: The scope of the request when the revision is a placement.
    func legalityOutcome(_ placement: PlacementScope?) throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        if let placement { try addUnplaced(placement, to: &log) }
        var outlines: [Rect] = [], names: [String] = []
        try budget.spend(state.rows.count + state.blockages.count)
        let known = state.rows.compactMap { row in row.extent(rules).map { (row: row, extent: $0) } }
        let rows = SpatialIndex(known.map(\.extent))
        let blockages = SpatialIndex(state.blockages.filter { $0.layer == nil }.map(\.rect))
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try budget.spend()
            log.checkedObjects += 1
            let outline = master.outline(at: pose)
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
                let row = known[index].row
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
        let scope = "Every point of every row that a cell can cover"
        guard let rule = state.tapRule else {
            return log.outcome(.tapDistance, scope: scope, source: "floorplan request",
                               absent: "The floorplan request states no well tap rule.")
        }
        try budget.spend(state.instances.count + state.blockages.count)
        let taps = SpatialIndex(state.instances.compactMap { instance in
            guard instance.master == rule.master, let pose = instance.pose, let master = rules.masters[instance.master] else { return nil }
            return master.outline(at: pose)
        })
        let blockages = SpatialIndex(state.blockages.filter { $0.layer == nil }.map(\.rect))
        for row in state.rows {
            guard let extent = row.extent(rules), let site = rules.sites[row.site], extent.width > 0 else { continue }
            log.checkedObjects += 1
            let own = taps.indices(touching: extent).map { taps.rects[$0] }.filter { extent.contains($0) }.sorted()
            let blocking = blockages.indices(touching: extent).map { blockages.rects[$0] }
            try budget.spend(own.count + blocking.count + 1)
            var next = 0
            for range in PhysicalState.freeSites(of: extent, siteWidth: site.width, blockages: blocking) {
                let end = extent.x0 + range.upperBound * site.width
                var start = extent.x0 + range.lowerBound * site.width
                while start < end {
                    while next < own.count, own[next].x1 + rule.distance <= start { next += 1 }
                    let covered = next < own.count ? own[next].x0 - rule.distance : end
                    if covered > start {
                        log.add(.init(rule: "tapDistance", objects: [row.name], region: Rect(start, extent.y0, min(covered, end), extent.y1),
                                      required: rule.distance))
                    }
                    start = next < own.count ? own[next].x1 + rule.distance : end
                }
            }
        }
        return log.outcome(.tapDistance, scope: scope, source: "floorplan request")
    }
}
