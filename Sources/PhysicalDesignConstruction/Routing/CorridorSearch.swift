import PhysicalDesignModel

/// Finds the tiles through which a long connection is likely to be cheapest.
///
/// It reads the track use that `TileUse` keeps, so it holds no estimate of its own. The tiles only bound the path
/// search, which alone decides the wires.
struct CorridorSearch {
    /// The tiles that a path search can enter.
    struct Corridor {
        let grid: TileGrid
        fileprivate let isOpen: [Bool]

        func contains(_ point: Point) -> Bool { isOpen[grid.line(at: point.y) * grid.columns + grid.column(at: point.x)] }
    }

    private var costs: [Int64]
    private var origins: [Int32]
    private var stamps: [Int32]
    private var stamp: Int32 = 0
    private var queue = MinimumHeap()

    init(tiles: TileUse) {
        let count = tiles.tiles.count * tiles.layers.count
        costs = Array(repeating: 0, count: count)
        origins = Array(repeating: -1, count: count)
        stamps = Array(repeating: 0, count: count)
    }

    /// Returns the tiles around the cheapest way between two sets of places.
    ///
    /// - Parameters:
    ///   - window: The area that the way cannot leave.
    ///   - reach: How many tiles beside the way belong to the corridor.
    /// - Returns: The corridor, or `nil` when it would not make the window much smaller.
    mutating func corridor(from starts: [Point], to targets: [Point], window: Rect, reach: Int, tiles: TileUse, viaPrice: Int64,
                           meter: inout ExecutionBudget.Meter) throws -> Corridor? {
        let grid = tiles.tiles, count = grid.count
        var columns = grid.column(at: window.x0)...grid.column(at: window.x1), lines = grid.line(at: window.y0)...grid.line(at: window.y1)
        // The way crosses at least this many tiles, each with its neighbors.
        guard !starts.isEmpty, !targets.isEmpty, columns.count * lines.count > 2 * (2 * reach + 1) * max(columns.count, lines.count) else { return nil }
        if RoutingTrace.isWide { (columns, lines) = (0...grid.columns - 1, 0...grid.lines - 1) }
        func tile(_ point: Point) -> (column: Int, line: Int) { (grid.column(at: point.x), grid.line(at: point.y)) }
        let ends = targets.map(tile), goal = Set(ends.map { $0.line * grid.columns + $0.column })
        let low = (column: ends.map(\.column).min() ?? 0, line: ends.map(\.line).min() ?? 0), high = (column: ends.map(\.column).max() ?? 0, line: ends.map(\.line).max() ?? 0)
        stamp += 1
        queue.removeAll()
        func enter(_ layer: Int, _ column: Int, _ line: Int, _ cost: Int64, from origin: Int32) {
            let node = layer * count + line * grid.columns + column
            guard stamps[node] != stamp || costs[node] > cost else { return }
            (stamps[node], costs[node], origins[node]) = (stamp, cost, origin)
            let rest = Int64(max(0, low.column - column, column - high.column) + max(0, low.line - line, line - high.line)) * grid.side
            queue.push(.init(total: cost + rest, rest: rest, node: Int32(node)))
        }
        for start in Set(starts.map { tile($0).line * grid.columns + tile($0).column }).sorted() { enter(0, start % grid.columns, start / grid.columns, 0, from: -1) }
        var end = -1, visited = 0
        while let entry = queue.pop() {
            let node = Int(entry.node), layer = node / count, place = node % count, column = place % grid.columns, line = place / grid.columns
            visited += 1
            if goal.contains(place) { end = node; break }
            let cost = costs[node]
            func step(_ column: Int, _ line: Int) {
                guard columns.contains(column), lines.contains(line) else { return }
                enter(layer, column, line, cost + tiles.price(layer, from: place, to: line * grid.columns + column), from: Int32(node))
            }
            if tiles.layers[layer].isHorizontal {
                step(column - 1, line)
                step(column + 1, line)
            } else {
                step(column, line - 1)
                step(column, line + 1)
            }
            if layer > 0 { enter(layer - 1, column, line, cost + viaPrice, from: Int32(node)) }
            if layer + 1 < tiles.layers.count { enter(layer + 1, column, line, cost + viaPrice, from: Int32(node)) }
        }
        try meter.spend(visited + 1)
        guard end >= 0 else { return nil }
        var isOpen = Array(repeating: false, count: count)
        while end >= 0 {
            let place = end % count, column = place % grid.columns, line = place / grid.columns
            for line in max(0, line - reach)...min(grid.lines - 1, line + reach) {
                for column in max(0, column - reach)...min(grid.columns - 1, column + reach) { isOpen[line * grid.columns + column] = true }
            }
            end = Int(origins[end])
        }
        return Corridor(grid: grid, isOpen: isOpen)
    }
}
