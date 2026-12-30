import PhysicalDesignModel

/// Legal positions of the cells of a problem, with the exact weighted wirelength of any change.
///
/// Positions of pins are twice the database units, so that the center of a pin is an integer.
struct PlacementLayout {
    struct Move {
        var cell: Int
        var segment: Int
        /// The first site in the segment.
        var site: Int64
        var isMirrored: Bool
    }

    struct Box {
        var x0 = Int64.max, x1 = Int64.min, y0 = Int64.max, y1 = Int64.min

        mutating func add(_ x: Int64, _ y: Int64) {
            x0 = min(x0, x)
            x1 = max(x1, x)
            y0 = min(y0, y)
            y1 = max(y1, y)
        }

        var halfPerimeter: Int64 { x0 > x1 ? 0 : x1 - x0 + y1 - y0 }
    }

    let problem: PlacementProblem
    let budget: ExecutionBudget
    /// An importance for each net.
    let weights: [Int64]
    /// Whether the orientation of each segment turns a cell over in x and in y.
    private let turns: [(x: Bool, y: Bool)]
    private let tiles: TileGrid
    private let tileLimits: [Int64]
    private var tileAreas: [Int64]
    /// Tiles whose cells may not cover more than they did, because their wires are congested.
    private var held: (tiles: TileGrid, limits: [Int64], areas: [Int64])?

    private(set) var segments: [Int]
    private(set) var sites: [Int64]
    private(set) var isMirrored: [Bool]
    /// The cells of each segment in ascending position.
    private(set) var rows: [[Int32]]
    private var pinX: [Int64]
    private var pinY: [Int64]
    private(set) var boxes: [Box] = []
    private var stamps: [Int]
    private var stamp = 0
    private var touched: [Int] = []

    init(_ problem: PlacementProblem, _ placement: RowLegalizer.Placement, orientations: [Orientation], core: Rect, density: DensityLimit,
         weights: [Int64], budget: ExecutionBudget) throws {
        self.problem = problem
        self.budget = budget
        self.weights = weights
        turns = problem.segments.map { segment in
            let orientation = orientations[segment.row]
            return ([.s, .fn].contains(orientation), [.s, .fs].contains(orientation))
        }
        tiles = TileGrid(area: core, side: density.tile)
        var free = [Int64](repeating: 0, count: tiles.count)
        for segment in problem.segments {
            let rect = Rect(segment.x0, segment.y0, segment.x0 + segment.count * problem.siteWidth, segment.y0 + problem.rowHeight)
            tiles.forEachTile(overlapping: rect) { free[$0] += $1 }
        }
        tileLimits = free.map(density.allowedArea)
        tileAreas = [Int64](repeating: 0, count: tiles.count)
        segments = placement.segment.map(Int.init)
        sites = placement.site
        isMirrored = [Bool](repeating: false, count: segments.count)
        rows = [[Int32]](repeating: [], count: problem.segments.count)
        pinX = problem.pinX
        pinY = problem.pinY
        stamps = [Int](repeating: 0, count: problem.netCount)
        for cell in segments.indices { rows[segments[cell]].append(Int32(cell)) }
        for segment in rows.indices { rows[segment].sort { sites[Int($0)] < sites[Int($1)] } }
        for cell in segments.indices {
            try budget.spend()
            writePins(Move(cell: cell, segment: segments[cell], site: sites[cell], isMirrored: false))
            tiles.forEachTile(overlapping: outline(cell, segments[cell], sites[cell])) { tileAreas[$0] += $1 }
        }
        boxes = (0..<problem.netCount).map { scan($0) }
    }

    /// The weighted sum of the half perimeters, in half database units.
    var wirelength: Int64 { boxes.indices.reduce(0) { $0 + weights[$1] * boxes[$1].halfPerimeter } }

    func outline(_ cell: Int, _ segment: Int, _ site: Int64) -> Rect {
        let place = problem.segments[segment], x = place.x0 + site * problem.siteWidth
        return Rect(x, place.y0, x + problem.widths[cell] * problem.siteWidth, place.y0 + problem.rowHeight)
    }

    func current(_ cell: Int) -> Move { Move(cell: cell, segment: segments[cell], site: sites[cell], isMirrored: isMirrored[cell]) }

    /// The index of a cell in its row.
    func index(of cell: Int) -> Int { index(in: segments[cell], at: sites[cell]) }

    /// The index of the first cell of a segment that does not begin before a site.
    func index(in segment: Int, at site: Int64) -> Int { rows[segment].partitioningIndex { sites[Int($0)] >= site } }

    /// The free sites around the position `index` of a row, without the cell there.
    func gap(around index: Int, in segment: Int, skipping count: Int = 1) -> Range<Int64> {
        let row = rows[segment]
        let start = index > 0 ? sites[Int(row[index - 1])] + problem.widths[Int(row[index - 1])] : 0
        let end = index + count < row.count ? sites[Int(row[index + count])] : problem.segments[segment].count
        return start..<max(start, end)
    }

    /// Returns whether no cell occupies the sites of a move.
    func isFree(_ move: Move) -> Bool {
        let gap = gap(around: index(in: move.segment, at: move.site), in: move.segment, skipping: 0)
        return gap.lowerBound <= move.site && move.site + problem.widths[move.cell] <= gap.upperBound
    }

    private func scan(_ net: Int) -> Box {
        var box = Box()
        for pin in problem.netStarts[net]..<problem.netStarts[net + 1] { box.add(pinX[pin], pinY[pin]) }
        return box
    }

    /// The box around the pins of a net that do not belong to a cell.
    func box(of net: Int, without cell: Int) -> Box {
        var box = Box()
        for pin in problem.netStarts[net]..<problem.netStarts[net + 1] where problem.pinCells[pin] != Int32(cell) { box.add(pinX[pin], pinY[pin]) }
        return box
    }

    private mutating func writePins(_ move: Move) {
        let place = problem.segments[move.segment], turn = turns[move.segment], cell = move.cell
        let left = 2 * (place.x0 + move.site * problem.siteWidth), low = 2 * place.y0
        let width = 2 * problem.widths[cell] * problem.siteWidth, height = 2 * problem.rowHeight
        for number in problem.cellStarts[cell]..<problem.cellStarts[cell + 1] {
            let pin = Int(problem.cellPins[number])
            pinX[pin] = left + (turn.x != move.isMirrored ? width - problem.pinX[pin] : problem.pinX[pin])
            pinY[pin] = low + (turn.y ? height - problem.pinY[pin] : problem.pinY[pin])
        }
    }

    /// Returns the change of the weighted wirelength when cells move together.
    mutating func change(_ moves: [Move]) throws -> Int64 {
        stamp += 1
        touched.removeAll(keepingCapacity: true)
        var work = 0
        let before = moves.map { current($0.cell) }
        for move in moves {
            for number in problem.cellStarts[move.cell]..<problem.cellStarts[move.cell + 1] {
                let net = Int(problem.pinNets[Int(problem.cellPins[number])])
                if stamps[net] != stamp {
                    stamps[net] = stamp
                    touched.append(net)
                }
            }
        }
        // A large net keeps its box unless a pin that moves lies on it.
        var boundary: [Bool] = []
        for net in touched {
            let range = problem.netStarts[net]..<problem.netStarts[net + 1]
            boundary.append(range.count <= 16)
        }
        for (order, net) in touched.enumerated() where !boundary[order] {
            let box = boxes[net]
            search: for move in moves {
                for number in problem.cellStarts[move.cell]..<problem.cellStarts[move.cell + 1] {
                    let pin = Int(problem.cellPins[number])
                    if Int(problem.pinNets[pin]) == net, pinX[pin] == box.x0 || pinX[pin] == box.x1 || pinY[pin] == box.y0 || pinY[pin] == box.y1 {
                        boundary[order] = true
                        break search
                    }
                }
            }
        }
        for move in moves { writePins(move) }
        var total: Int64 = 0
        for (order, net) in touched.enumerated() {
            var box: Box
            if boundary[order] {
                box = scan(net)
                work += problem.netStarts[net + 1] - problem.netStarts[net]
            } else {
                box = boxes[net]
                for move in moves {
                    for number in problem.cellStarts[move.cell]..<problem.cellStarts[move.cell + 1] {
                        let pin = Int(problem.cellPins[number])
                        if Int(problem.pinNets[pin]) == net { box.add(pinX[pin], pinY[pin]) }
                    }
                }
            }
            total += weights[net] * (box.halfPerimeter - boxes[net].halfPerimeter)
        }
        for move in before { writePins(move) }
        try budget.spend(work + touched.count + 1)
        return total
    }

    /// Returns whether every tile stays within its limit, or gets no fuller, when cells move.
    func keepsDensity(_ moves: [Move]) -> Bool {
        var changes: [(tile: Int, area: Int64)] = []
        func add(_ tile: Int, _ area: Int64) {
            if let index = changes.firstIndex(where: { $0.tile == tile }) { changes[index].area += area } else { changes.append((tile, area)) }
        }
        for move in moves {
            tiles.forEachTile(overlapping: outline(move.cell, segments[move.cell], sites[move.cell])) { add($0, -$1) }
            tiles.forEachTile(overlapping: outline(move.cell, move.segment, move.site)) { add($0, $1) }
        }
        guard changes.allSatisfy({ $0.area <= 0 || tileAreas[$0.tile] + $0.area <= tileLimits[$0.tile] }) else { return false }
        guard let held else { return true }
        changes.removeAll()
        for move in moves {
            held.tiles.forEachTile(overlapping: outline(move.cell, segments[move.cell], sites[move.cell])) { add($0, -$1) }
            held.tiles.forEachTile(overlapping: outline(move.cell, move.segment, move.site)) { add($0, $1) }
        }
        return changes.allSatisfy { $0.area <= 0 || held.areas[$0.tile] + $0.area <= held.limits[$0.tile] }
    }

    /// Applies moves that together leave the cells of every row disjoint.
    mutating func apply(_ moves: [Move]) {
        for move in moves {
            rows[segments[move.cell]].remove(at: index(of: move.cell))
            tiles.forEachTile(overlapping: outline(move.cell, segments[move.cell], sites[move.cell])) { tileAreas[$0] -= $1 }
            held?.tiles.forEachTile(overlapping: outline(move.cell, segments[move.cell], sites[move.cell])) { held?.areas[$0] -= $1 }
        }
        for move in moves {
            rows[move.segment].insert(Int32(move.cell), at: index(in: move.segment, at: move.site))
            (segments[move.cell], sites[move.cell], isMirrored[move.cell]) = (move.segment, move.site, move.isMirrored)
            tiles.forEachTile(overlapping: outline(move.cell, move.segment, move.site)) { tileAreas[$0] += $1 }
            held?.tiles.forEachTile(overlapping: outline(move.cell, move.segment, move.site)) { held?.areas[$0] += $1 }
            writePins(move)
        }
        stamp += 1
        for move in moves {
            for number in problem.cellStarts[move.cell]..<problem.cellStarts[move.cell + 1] {
                let net = Int(problem.pinNets[Int(problem.cellPins[number])])
                guard stamps[net] != stamp else { continue }
                stamps[net] = stamp
                boxes[net] = scan(net)
            }
        }
    }

    /// Keeps the cells in congested tiles from covering more than they do now.
    mutating func hold(_ map: CongestionMap) {
        var areas = [Int64](repeating: 0, count: map.tiles.count)
        for cell in segments.indices { map.tiles.forEachTile(overlapping: outline(cell, segments[cell], sites[cell])) { areas[$0] += $1 } }
        held = (map.tiles, areas.indices.map { map.use(of: $0) > 1 ? areas[$0] : .max / 2 }, areas)
    }

    /// The positions of all pins, at twice the database units.
    var pins: (x: [Int64], y: [Int64]) { (pinX, pinY) }

    /// The tiles whose cells cover more than the limit.
    var crowdedTiles: [Int] { tileAreas.indices.filter { tileAreas[$0] > tileLimits[$0] } }
    func excess(of tile: Int) -> Int64 { tileAreas[tile] - tileLimits[tile] }
    func tileRect(_ tile: Int) -> Rect { tiles.rect(column: tile % tiles.columns, line: tile / tiles.columns) }
}
