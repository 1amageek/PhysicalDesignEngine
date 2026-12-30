import PhysicalDesignModel

/// A placement in flat arrays. Cells, nets and segments keep the order of the state.
struct PlacementProblem {
    /// Consecutive free sites of one row that belong to one region or to none.
    struct Segment {
        var row: Int
        var x0: Int64
        var y0: Int64
        var count: Int64
        /// Zero outside every region, otherwise the number of the region plus one.
        var group: Int
    }

    let siteWidth: Int64
    let rowHeight: Int64
    /// The index in the state of each movable cell.
    var instances: [Int] = []
    /// Widths in sites.
    var widths: [Int64] = []
    var groups: [Int] = []
    var segments: [Segment] = []
    let groupCount: Int

    /// The pins of net `n` are `netStarts[n]..<netStarts[n + 1]`.
    var netStarts: [Int] = [0]
    /// The cell of each pin, or -1 for a pin that does not move.
    var pinCells: [Int32] = []
    /// Twice the distance of the pin center from the lower left corner of the cell in orientation N,
    /// or twice the position of a pin that does not move.
    var pinX: [Int64] = []
    var pinY: [Int64] = []
    /// The pins of cell `c` are `cellPins[cellStarts[c]..<cellStarts[c + 1]]`.
    var cellStarts: [Int] = []
    var cellPins: [Int32] = []
    var pinNets: [Int32] = []

    var netCount: Int { netStarts.count - 1 }

    init(_ state: PhysicalState, movable: Set<String>, rules: ProcessRules, budget: ExecutionBudget) throws {
        var numbers: [String: Int] = [:]
        numbers.reserveCapacity(state.instances.count)
        var outlines: [Rect] = []
        var regions: [String: Int] = [:]
        for (number, region) in state.regions.enumerated() {
            for name in region.instances { regions[name] = number + 1 }
        }
        var sites: Set<String> = []
        for (index, instance) in state.instances.enumerated() {
            try budget.spend()
            guard let master = rules.masters[instance.master] else { continue }
            if movable.contains(instance.name) {
                guard let name = master.site, let site = rules.sites[name], master.height == site.height, master.width % site.width == 0 else {
                    throw Refusal(.unsupportedStatement, code: "cell_height", subject: instance.master,
                                  "The cell does not fill sites of one row.")
                }
                sites.insert(name)
                numbers[instance.name] = instances.count
                instances.append(index)
                widths.append(master.width / site.width)
                groups.append(regions[instance.name] ?? 0)
            } else if let pose = instance.pose {
                outlines.append(master.outline(at: pose))
            }
        }
        guard sites.count <= 1 else {
            throw Refusal(.unsupportedStatement, code: "several_sites", subject: sites.sorted().joined(separator: ", "),
                          "The movable cells use rows of several sites.")
        }
        let site = sites.first.flatMap { rules.sites[$0] } ?? state.rows.first.flatMap { rules.sites[$0.site] }
        siteWidth = site?.width ?? 1
        rowHeight = site?.height ?? 1
        groupCount = state.regions.count + 1
        try addSegments(state, site: site, obstacles: outlines, budget)
        try addNets(state, numbers, rules, budget)
    }

    private mutating func addSegments(_ state: PhysicalState, site: ProcessRules.Site?, obstacles: [Rect], _ budget: ExecutionBudget) throws {
        guard let site else { return }
        let blocked = SpatialIndex(obstacles + state.blockages.filter { $0.layer == nil }.map(\.rect))
        for (number, row) in state.rows.enumerated() where row.site == site.name {
            let extent = Rect(row.origin.x, row.origin.y, row.origin.x + row.count * site.width, row.origin.y + site.height)
            let near = blocked.indices(touching: extent).map { blocked.rects[$0] }
            try budget.spend(near.count + 1)
            let inside = state.regions.enumerated().compactMap { index, region in
                region.rects.contains { $0.overlaps(extent) } ? (number: index, rects: region.rects) : nil
            }
            let columns = RowColumns(extent: extent, siteWidth: site.width, blockages: near, regions: inside)
            for range in columns.free {
                guard !inside.isEmpty else {
                    segments.append(.init(row: number, x0: extent.x0 + range.lowerBound * site.width, y0: extent.y0,
                                          count: Int64(range.count), group: 0))
                    continue
                }
                var start = range.lowerBound, group: Int?
                func close(_ end: Int64) {
                    if let group, end > start {
                        segments.append(.init(row: number, x0: extent.x0 + start * site.width, y0: extent.y0, count: end - start, group: group))
                    }
                }
                for column in range {
                    try budget.spend()
                    let next: Int? = switch columns.placement(at: column, width: 1) {
                    case .blocked: nil
                    case .free(let region): region.map { $0 + 1 } ?? 0
                    }
                    if next != group {
                        close(column)
                        (start, group) = (column, next)
                    }
                }
                close(range.upperBound)
            }
        }
    }

    private mutating func addNets(_ state: PhysicalState, _ numbers: [String: Int], _ rules: ProcessRules, _ budget: ExecutionBudget) throws {
        var centers: [String: [String: Point]] = [:]
        /// Returns twice the center of the box around the shapes of a pin.
        func center(_ master: ProcessRules.Master, _ pin: String) throws -> Point {
            if centers[master.name] == nil {
                var pins: [String: Point] = [:]
                for pin in master.pins {
                    guard let box = Self.box(pin.shapes) else { continue }
                    pins[pin.name] = Point(box.x0 + box.x1, box.y0 + box.y1)
                }
                centers[master.name] = pins
            }
            guard let point = centers[master.name]?[pin] else {
                throw Refusal(.unsupportedStatement, code: "pin_without_shape", subject: "\(master.name)/\(pin)", "The pin has no metal.")
            }
            return point
        }
        var fixed: [String: PhysicalState.Instance] = [:]
        for instance in state.instances where numbers[instance.name] == nil { fixed[instance.name] = instance }
        let ports = Dictionary(state.ports.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for net in state.nets {
            try budget.spend(net.terminals.count)
            for terminal in net.terminals {
                switch terminal {
                case .port(let name):
                    guard let box = Self.box(ports[name]?.shapes ?? []) else { continue }
                    add(-1, Point(box.x0 + box.x1, box.y0 + box.y1), net: netCount)
                case .pin(let name, let pin):
                    if let cell = numbers[name], let master = rules.masters[state.instances[instances[cell]].master] {
                        add(Int32(cell), try center(master, pin), net: netCount)
                    } else if let instance = fixed[name], let pose = instance.pose, let master = rules.masters[instance.master] {
                        let local = try center(master, pin)
                        let turned = pose.orientation.apply(local, width: 2 * master.width, height: 2 * master.height)
                        add(-1, Point(turned.x + 2 * pose.at.x, turned.y + 2 * pose.at.y), net: netCount)
                    }
                }
            }
            netStarts.append(pinCells.count)
        }
        var counts = [Int](repeating: 0, count: instances.count + 1)
        for cell in pinCells where cell >= 0 { counts[Int(cell) + 1] += 1 }
        for index in instances.indices { counts[index + 1] += counts[index] }
        cellStarts = counts
        cellPins = [Int32](repeating: 0, count: counts.last ?? 0)
        for (pin, cell) in pinCells.enumerated() where cell >= 0 {
            cellPins[counts[Int(cell)]] = Int32(pin)
            counts[Int(cell)] += 1
        }
    }

    private mutating func add(_ cell: Int32, _ point: Point, net: Int) {
        pinCells.append(cell)
        pinX.append(point.x)
        pinY.append(point.y)
        pinNets.append(Int32(net))
    }

    static func box(_ shapes: [LayerRect]) -> Rect? {
        guard let first = shapes.first else { return nil }
        return shapes.dropFirst().reduce(first.rect) { $0.union($1.rect) }
    }
}
