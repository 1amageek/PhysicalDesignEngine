import PhysicalDesignModel

/// The free sites of the rows for the cells that protect gates.
struct ProtectionSites {
    struct Place {
        let pose: PhysicalState.Instance.Pose
        /// The row and the column of the first site, which name the cell.
        let row: Int
        let column: Int64
        /// The region that contains the sites.
        let region: Int?
    }

    let master: ProcessRules.Master
    private let state: PhysicalState
    private let rules: ProcessRules
    private let width: Int64
    /// The rows that can hold the cell, with what blocks them.
    private var rows: [(number: Int, extent: Rect, regions: [(number: Int, rects: [Rect])])] = []
    private var blocked: SpatialIndex

    /// - Parameter state: The state whose instances and placement blockages take sites.
    init(_ master: ProcessRules.Master, state: PhysicalState, rules: ProcessRules, budget: ExecutionBudget) throws {
        self.master = master
        self.state = state
        self.rules = rules
        guard let name = master.site, let site = rules.sites[name], master.height == site.height, master.width % site.width == 0, master.protectionPin != nil else {
            throw Refusal.input("protection_master", field: "parameters.protection",
                                "\(master.name) is no antenna cell with one input that fills sites of one row.",
                                correction: "Name an antenna cell of the technology or omit the field.")
        }
        width = master.width / site.width
        try budget.spend(state.instances.count + state.rows.count)
        blocked = SpatialIndex(state.instances.compactMap { instance in instance.pose.flatMap { pose in rules.masters[instance.master]?.outline(at: pose) } }
            + state.blockages.filter { $0.layer == nil }.map(\.rect))
        for (number, row) in state.rows.enumerated() where row.site == name && master.permits(row.orientation) {
            guard let extent = row.extent(rules) else { continue }
            rows.append((number, extent, state.regions.enumerated().compactMap { index, region in
                region.rects.contains { $0.overlaps(extent) } ? (number: index, rects: region.rects) : nil
            }))
        }
    }

    /// Takes the free sites nearest to a point.
    ///
    /// The cell gets the supply of the domain at the point, because the net can carry no charge past another one.
    ///
    /// - Parameter reach: The largest distance between the point and the cell along each axis.
    /// - Returns: The place, or `nil` when no sites within reach are free.
    mutating func take(near point: Point, within reach: Int64, budget: ExecutionBudget) throws -> Place? {
        var best: (distance: Int64, place: Place, outline: Rect)?
        let domain = state.domain(at: point)?.name
        for row in rows where row.extent.y0 <= point.y + reach && row.extent.y1 >= point.y - reach {
            guard let site = rules.sites[state.rows[row.number].site] else { continue }
            let rise = max(0, row.extent.y0 - point.y, point.y - row.extent.y1)
            let strip = Rect(max(row.extent.x0, point.x - reach), row.extent.y0, min(row.extent.x1, point.x + reach), row.extent.y1)
            guard strip.x0 < strip.x1 else { continue }
            let columns = RowColumns(extent: row.extent, siteWidth: site.width, blockages: blocked.indices(touching: strip).map { blocked.rects[$0] }, regions: row.regions)
            let first = max(0, (strip.x0 - row.extent.x0) / site.width), last = (strip.x1 - row.extent.x0) / site.width - width
            try budget.spend(Int(max(0, last - first)) + 1)
            for column in stride(from: first, through: last, by: 1) {
                let outline = Rect(row.extent.x0 + column * site.width, row.extent.y0, row.extent.x0 + (column + width) * site.width, row.extent.y1)
                let distance = rise + max(0, outline.x0 - point.x, point.x - outline.x1)
                if let best, distance >= best.distance { continue }
                guard case .free(let region) = columns.placement(at: column, width: width), state.domain(at: outline.center)?.name == domain else { continue }
                let pose = PhysicalState.Instance.Pose(at: Point(outline.x0, outline.y0), orientation: state.rows[row.number].orientation)
                best = (distance, Place(pose: pose, row: row.number, column: column, region: region), outline)
            }
        }
        guard let best else { return nil }
        blocked.insert(best.outline)
        return best.place
    }
}
