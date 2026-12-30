import PhysicalDesignModel

/// Improves a legal placement by local changes that keep it legal.
struct DetailedPlacer {
    private(set) var layout: PlacementLayout
    private let budget: ExecutionBudget
    /// The cells that a mirrored orientation is allowed for.
    private let canMirror: [Bool]
    /// The segments at each height, in ascending position.
    private let heights: [Int64]
    private let lines: [[Int]]
    /// The routing capacity when congestion is part of the objective.
    private let congestion: CongestionMap?

    init(_ layout: PlacementLayout, canMirror: [Bool], congestion: CongestionMap?, budget: ExecutionBudget) {
        self.congestion = congestion
        self.layout = layout
        self.canMirror = canMirror
        self.budget = budget
        var groups: [Int64: [Int]] = [:]
        for (index, segment) in layout.problem.segments.enumerated() { groups[segment.y0, default: []].append(index) }
        heights = groups.keys.sorted()
        lines = heights.map { (groups[$0] ?? []).sorted { layout.problem.segments[$0].x0 < layout.problem.segments[$1].x0 } }
    }

    /// Moves cells out of crowded tiles, then improves until a pass gains less than one part in a thousand.
    mutating func improve() throws {
        try spreadCrowdedTiles()
        if var congestion {
            let pins = layout.pins
            try congestion.setDemand(starts: layout.problem.netStarts, x: pins.x, y: pins.y, budget: budget)
            layout.hold(congestion)
        }
        var length = layout.wirelength
        while true {
            try relocate()
            let a = layout.wirelength
            try matchSets()
            let b = layout.wirelength
            try reorder()
            let c = layout.wirelength
            try slide()
            let next = layout.wirelength
            // Equality ends the passes of a design without wires.
            if (length - next) * 1000 <= length { break }
            length = next
        }
    }

    // MARK: - Density

    private mutating func spreadCrowdedTiles() throws {
        while true {
            let crowded = layout.crowdedTiles
            guard !crowded.isEmpty else { return }
            var isProgress = false
            for tile in crowded where layout.excess(of: tile) > 0 {
                let rect = layout.tileRect(tile)
                var moves: [(cost: Double, move: PlacementLayout.Move)] = []
                for (line, y) in heights.enumerated() where y < rect.y1 && y + layout.problem.rowHeight > rect.y0 {
                    for segment in lines[line] {
                        for cell in layout.rows[segment].map(Int.init) where layout.outline(cell, segment, layout.sites[cell]).overlaps(rect) {
                            guard let move = try nearestRoom(for: cell, leaving: rect) else { continue }
                            moves.append((Double(try layout.change([move])) / Double(layout.problem.widths[cell]), move))
                        }
                    }
                }
                moves.sort { ($0.cost, $0.move.cell) < ($1.cost, $1.move.cell) }
                for (_, move) in moves {
                    guard layout.excess(of: tile) > 0 else { break }
                    // An earlier move can have taken the room.
                    guard layout.isFree(move), layout.keepsDensity([move]) else { continue }
                    layout.apply([move])
                    isProgress = true
                }
            }
            guard isProgress else {
                throw Refusal(.exhaustedLimit, code: "placement_density", subject: "parameters.density",
                              "A tile stays above the limit, and no free sites elsewhere hold one of its cells.")
            }
        }
    }

    /// Returns the closest free place that takes a cell within the density limit and covers less of a crowded tile.
    ///
    /// Each such move lowers the excess, so the moves come to an end.
    private func nearestRoom(for cell: Int, leaving tile: Rect) throws -> PlacementLayout.Move? {
        let problem = layout.problem, home = layout.current(cell), start = layout.outline(cell, home.segment, home.site)
        let width = problem.widths[cell], covered = start.intersection(tile)?.area ?? 0
        var best: (distance: Int64, move: PlacementLayout.Move)?
        var work = 0
        /// Tries the free sites before the cell at `index` and returns whether a farther gap can still be closer than the best.
        func consider(_ segment: Int, _ index: Int, _ wish: Int64, _ dy: Int64) -> Bool {
            work += 1
            let gap = layout.gap(around: index, in: segment, skipping: 0)
            let x0 = problem.segments[segment].x0
            let near = dy + max(0, gap.lowerBound - wish, wish - gap.upperBound) * problem.siteWidth
            if let best, near >= best.distance { return false }
            guard gap.upperBound - gap.lowerBound >= width else { return true }
            let sites = [min(max(wish, gap.lowerBound), gap.upperBound - width), gap.lowerBound, gap.upperBound - width]
            for site in sites {
                let distance = dy + abs(x0 + site * problem.siteWidth - start.x0)
                let move = PlacementLayout.Move(cell: cell, segment: segment, site: site, isMirrored: home.isMirrored)
                if best.map({ distance < $0.distance }) ?? true, (layout.outline(cell, segment, site).intersection(tile)?.area ?? 0) < covered,
                   layout.keepsDensity([move]) { best = (distance, move) }
            }
            return true
        }
        let middle = heights.partitioningIndex { $0 >= start.y0 }
        for step in 0..<(2 * heights.count) {
            let line = step % 2 == 0 ? middle + step / 2 : middle - 1 - step / 2
            guard heights.indices.contains(line) else { continue }
            let dy = abs(heights[line] - start.y0)
            if let best, dy >= best.distance { break }
            for segment in lines[line] where problem.segments[segment].group == problem.groups[cell] {
                let wish = (start.x0 - problem.segments[segment].x0) / problem.siteWidth
                let center = layout.index(in: segment, at: wish)
                var index = center
                while index >= 0, consider(segment, index, wish, dy) { index -= 1 }
                index = center + 1
                while index <= layout.rows[segment].count, consider(segment, index, wish, dy) { index += 1 }
            }
        }
        try budget.spend(work + 1)
        return best?.move
    }

    // MARK: - Moves between rows

    /// Returns the area in which the lower left corner of a cell has the least wirelength.
    private mutating func bestArea(of cell: Int) throws -> Rect? {
        let problem = layout.problem
        var xs: [(Int64, Int64)] = [], ys: [(Int64, Int64)] = [], work = 1
        let half = problem.widths[cell] * problem.siteWidth, high = problem.rowHeight
        var last: Int32 = -1
        for number in problem.cellStarts[cell]..<problem.cellStarts[cell + 1] {
            let pin = Int(problem.cellPins[number]), net = problem.pinNets[pin]
            guard net != last else { continue }
            last = net
            // Nets this large are nearly insensitive to one cell.
            let count = problem.netStarts[Int(net) + 1] - problem.netStarts[Int(net)]
            guard count > 1, count <= 256 else { continue }
            work += count
            let box = layout.box(of: Int(net), without: cell), weight = layout.weights[Int(net)]
            guard box.x0 <= box.x1 else { continue }
            xs += [(box.x0 - half, weight), (box.x1 - half, weight)]
            ys += [(box.y0 - high, weight), (box.y1 - high, weight)]
        }
        try budget.spend(work)
        guard !xs.isEmpty else { return nil }
        func median(_ values: inout [(Int64, Int64)]) -> (Int64, Int64) {
            values.sort { $0 < $1 }
            let total = values.reduce(0) { $0 + $1.1 }
            var sum: Int64 = 0, low: Int64?
            for (value, weight) in values {
                sum += weight
                if low == nil, 2 * sum >= total { low = value }
                if 2 * sum > total { return (low ?? value, value) }
            }
            return (low ?? values[0].0, values[values.count - 1].0)
        }
        let x = median(&xs), y = median(&ys)
        return Rect(x.0 / 2, y.0 / 2, x.1 / 2, y.1 / 2)
    }

    private mutating func relocate() throws {
        let problem = layout.problem
        for cell in problem.widths.indices {
            guard let goal = try bestArea(of: cell) else { continue }
            let home = layout.current(cell), here = layout.outline(cell, home.segment, home.site)
            if goal.expanded(x: problem.siteWidth, y: problem.rowHeight / 2).contains(Rect(here.x0, here.y0, here.x0, here.y0)) { continue }
            let target = Point(min(max(here.x0, goal.x0), goal.x1), min(max(here.y0, goal.y0), goal.y1))
            let middle = heights.partitioningIndex { $0 + problem.rowHeight / 2 >= target.y }
            var best: (change: Int64, moves: [PlacementLayout.Move])?
            for line in max(0, middle - 2)..<max(max(0, middle - 2), min(heights.count, middle + 3)) {
                let near = lines[line].min { distance($0, target.x) < distance($1, target.x) }
                guard let segment = near, problem.segments[segment].group == problem.groups[cell] else { continue }
                let wish = (target.x - problem.segments[segment].x0) / problem.siteWidth
                let center = layout.index(in: segment, at: wish)
                for index in max(0, center - 4)...min(layout.rows[segment].count, center + 4) {
                    // The candidates are values, so that no closure holds the layout while it changes.
                    let other = index < layout.rows[segment].count ? Int(layout.rows[segment][index]) : cell
                    for moves in [insertion(of: cell, segment, index, wish), exchange(of: cell, other)] {
                        guard let moves else { continue }
                        let change = try layout.change(moves)
                        if change < (best?.change ?? 0), layout.keepsDensity(moves) { best = (change, moves) }
                    }
                }
            }
            if let best { layout.apply(best.moves) }
        }
    }

    private func distance(_ segment: Int, _ x: Int64) -> Int64 {
        let place = layout.problem.segments[segment]
        return max(0, place.x0 - x, x - place.x0 - place.count * layout.problem.siteWidth)
    }

    /// Returns the move of a cell into the free sites before the cell at `index`.
    private func insertion(of cell: Int, _ segment: Int, _ index: Int, _ wish: Int64) -> [PlacementLayout.Move]? {
        let gap = layout.gap(around: index, in: segment, skipping: 0), width = layout.problem.widths[cell]
        guard gap.upperBound - gap.lowerBound >= width else { return nil }
        let site = min(max(wish, gap.lowerBound), gap.upperBound - width)
        return [.init(cell: cell, segment: segment, site: site, isMirrored: layout.isMirrored[cell])]
    }

    /// Returns the exchange of two cells when each fits between the neighbors of the other.
    private func exchange(of a: Int, _ b: Int) -> [PlacementLayout.Move]? {
        let problem = layout.problem
        guard a != b, problem.groups[a] == problem.groups[b] else { return nil }
        let first = layout.current(a), second = layout.current(b)
        let i = layout.index(of: a), j = layout.index(of: b)
        // Neighbors are exchanged by the reordering.
        if first.segment == second.segment, abs(i - j) == 1 { return nil }
        let home = layout.gap(around: i, in: first.segment), other = layout.gap(around: j, in: second.segment)
        guard home.upperBound - home.lowerBound >= problem.widths[b], other.upperBound - other.lowerBound >= problem.widths[a] else { return nil }
        func fit(_ gap: Range<Int64>, _ center: Int64, _ width: Int64) -> Int64 {
            min(max(center - width / 2, gap.lowerBound), gap.upperBound - width)
        }
        return [.init(cell: a, segment: second.segment, site: fit(other, second.site + problem.widths[b] / 2, problem.widths[a]), isMirrored: first.isMirrored),
                .init(cell: b, segment: first.segment, site: fit(home, first.site + problem.widths[a] / 2, problem.widths[b]), isMirrored: second.isMirrored)]
    }

    // MARK: - Assignment

    /// Reassigns the places of cells of one width that share no net.
    private mutating func matchSets() throws {
        let problem = layout.problem, side = 24
        var byWidth: [Int64: [Int]] = [:]
        for cell in problem.widths.indices { byWidth[problem.widths[cell], default: []].append(cell) }
        var marks = [Int](repeating: -1, count: problem.netCount), number = 0
        for width in byWidth.keys.sorted() {
            // Neighbors in this order are close to each other.
            let step = 6 * problem.rowHeight
            let cells = (byWidth[width] ?? []).map { cell -> (Int64, Int64, Int) in
                let rect = layout.outline(cell, layout.segments[cell], layout.sites[cell]), band = rect.y0 / step
                return (band, band % 2 == 0 ? rect.x0 : -rect.x0, cell)
            }.sorted { $0 < $1 }.map(\.2)
            var used = [Bool](repeating: false, count: cells.count)
            for start in cells.indices where !used[start] {
                var set: [Int] = []
                var index = start
                while index < cells.count, set.count < side, index < start + 4 * side {
                    defer { index += 1 }
                    let cell = cells[index]
                    guard !used[index], set.isEmpty || problem.groups[cell] == problem.groups[set[0]] else { continue }
                    let nets = problem.cellStarts[cell]..<problem.cellStarts[cell + 1]
                    guard !nets.contains(where: { marks[Int(problem.pinNets[Int(problem.cellPins[$0])])] == number }) else { continue }
                    for pin in nets { marks[Int(problem.pinNets[Int(problem.cellPins[pin])])] = number }
                    used[index] = true
                    set.append(cell)
                }
                number += 1
                guard set.count > 1 else { continue }
                var costs = [[Int64]](repeating: [Int64](repeating: 0, count: set.count), count: set.count)
                for (row, cell) in set.enumerated() {
                    for (column, other) in set.enumerated() where row != column {
                        costs[row][column] = try layout.change([.init(cell: cell, segment: layout.segments[other], site: layout.sites[other],
                                                                      isMirrored: layout.isMirrored[cell])])
                    }
                }
                try budget.spend(set.count * set.count * set.count)
                let assignment = Assignment.minimum(costs)
                let moves = set.indices.filter { assignment[$0] != $0 }.map { index in
                    PlacementLayout.Move(cell: set[index], segment: layout.segments[set[assignment[index]]], site: layout.sites[set[assignment[index]]],
                                         isMirrored: layout.isMirrored[set[index]])
                }
                // Cells of one width leave the density as it is.
                if !moves.isEmpty, try layout.change(moves) < 0 { layout.apply(moves) }
            }
        }
    }

    // MARK: - Changes inside a row

    /// Tries every order of three neighbors.
    private mutating func reorder() throws {
        let problem = layout.problem
        let orders = [[0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for segment in layout.rows.indices where layout.rows[segment].count > 1 {
            let count = min(3, layout.rows[segment].count)
            for index in 0...(layout.rows[segment].count - count) {
                let cells = layout.rows[segment][index..<(index + count)].map(Int.init)
                let room = layout.gap(around: index, in: segment, skipping: count)
                let spare = room.upperBound - room.lowerBound - cells.reduce(0) { $0 + problem.widths[$1] }
                let lead = layout.sites[cells[0]] - room.lowerBound
                var best: (change: Int64, moves: [PlacementLayout.Move])?
                for order in count == 3 ? orders : [[1, 0]] {
                    for shift in Set([0, min(lead, spare), spare]).sorted() {
                        var site = room.lowerBound + shift
                        let moves = order.map { number -> PlacementLayout.Move in
                            defer { site += problem.widths[cells[number]] }
                            return .init(cell: cells[number], segment: segment, site: site, isMirrored: layout.isMirrored[cells[number]])
                        }
                        let change = try layout.change(moves)
                        if change < (best?.change ?? 0), layout.keepsDensity(moves) { best = (change, moves) }
                    }
                }
                if let best { layout.apply(best.moves) }
            }
        }
    }

    /// Mirrors cells and moves them between their neighbors.
    private mutating func slide() throws {
        let problem = layout.problem
        for segment in layout.rows.indices {
            for index in layout.rows[segment].indices {
                let cell = Int(layout.rows[segment][index]), home = layout.current(cell)
                let room = layout.gap(around: index, in: segment), last = room.upperBound - problem.widths[cell]
                var sites = [home.site, room.lowerBound, last]
                if last > room.lowerBound, let goal = try bestArea(of: cell) {
                    let start = problem.segments[segment].x0
                    for x in [goal.x0, goal.x1] { sites.append(min(max((x - start) / problem.siteWidth, room.lowerBound), last)) }
                }
                var best: (change: Int64, move: PlacementLayout.Move)?
                for site in Set(sites).sorted() {
                    for mirrored in canMirror[cell] ? [false, true] : [home.isMirrored] where site != home.site || mirrored != home.isMirrored {
                        let move = PlacementLayout.Move(cell: cell, segment: segment, site: site, isMirrored: mirrored)
                        let change = try layout.change([move])
                        if change < (best?.change ?? 0), layout.keepsDensity([move]) { best = (change, move) }
                    }
                }
                if let best { layout.apply([best.move]) }
            }
        }
    }
}
