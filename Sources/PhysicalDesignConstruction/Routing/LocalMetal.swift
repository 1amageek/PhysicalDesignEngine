import PhysicalDesignModel

/// The union of a few rectangles of one net on one layer, as cells between their edges.
struct LocalMetal {
    private let xs: [Int64]
    private let ys: [Int64]
    private var cells: [Bool]
    private let columns: Int
    private let lines: Int

    init(_ rects: [Rect]) {
        xs = Array(Set(rects.flatMap { [$0.x0, $0.x1] })).sorted()
        ys = Array(Set(rects.flatMap { [$0.y0, $0.y1] })).sorted()
        columns = max(0, xs.count - 1)
        lines = max(0, ys.count - 1)
        cells = Array(repeating: false, count: columns * lines)
        for rect in rects where rect.area > 0 {
            for line in ys.firstIndex(atLeast: rect.y0)..<ys.firstIndex(atLeast: rect.y1) {
                for column in xs.firstIndex(atLeast: rect.x0)..<xs.firstIndex(atLeast: rect.x1) { cells[line * columns + column] = true }
            }
        }
    }

    var area: Int64 {
        var sum: Int64 = 0
        for line in 0..<lines {
            for column in 0..<columns where cells[line * columns + column] {
                sum += (xs[column + 1] - xs[column]) * (ys[line + 1] - ys[line])
            }
        }
        return sum
    }

    /// The length of all edges of the metal.
    var perimeter: Int64 {
        func isSet(_ column: Int, _ line: Int) -> Bool { column >= 0 && line >= 0 && column < columns && line < lines && cells[line * columns + column] }
        var sum: Int64 = 0
        for line in 0..<lines {
            for column in 0..<columns where isSet(column, line) {
                let width = xs[column + 1] - xs[column], height = ys[line + 1] - ys[line]
                sum += (isSet(column - 1, line) ? 0 : height) + (isSet(column + 1, line) ? 0 : height)
                    + (isSet(column, line - 1) ? 0 : width) + (isSet(column, line + 1) ? 0 : width)
            }
        }
        return sum
    }

    /// The largest rectangles that the metal contains.
    ///
    /// - Complexity: O(*n*³) in the number of rectangles.
    var maximalRects: [Rect] {
        var found: [Rect] = []
        for bottom in 0..<lines {
            var open = Array(repeating: true, count: columns)
            for top in bottom..<lines {
                for column in 0..<columns where !cells[top * columns + column] { open[column] = false }
                forEachRun(columns, { open[$0] }) { low, high in
                    let canGrowDown = bottom > 0 && (low...high).allSatisfy { cells[(bottom - 1) * columns + $0] }
                    let canGrowUp = top + 1 < lines && (low...high).allSatisfy { cells[(top + 1) * columns + $0] }
                    if !canGrowDown, !canGrowUp { found.append(Rect(xs[low], ys[bottom], xs[high + 1], ys[top + 1])) }
                }
            }
        }
        return found
    }

    /// The holes that the metal encloses, with their areas.
    var holes: [(box: Rect, area: Int64)] {
        var seen = cells, found: [(box: Rect, area: Int64)] = []
        for start in cells.indices where !seen[start] {
            var open = [start], isEnclosed = true, area: Int64 = 0, box: Rect?
            seen[start] = true
            while let cell = open.popLast() {
                let line = cell / columns, column = cell % columns
                let rect = Rect(xs[column], ys[line], xs[column + 1], ys[line + 1])
                area += rect.area
                box = box?.union(rect) ?? rect
                for (x, y) in [(column - 1, line), (column + 1, line), (column, line - 1), (column, line + 1)] {
                    guard x >= 0, y >= 0, x < columns, y < lines else { isEnclosed = false; continue }
                    if !seen[y * columns + x] {
                        seen[y * columns + x] = true
                        open.append(y * columns + x)
                    }
                }
            }
            if isEnclosed, let box { found.append((box, area)) }
        }
        return found
    }

    private func forEachRun(_ count: Int, _ isSet: (Int) -> Bool, _ body: (Int, Int) -> Void) {
        var start = -1
        for index in 0...count {
            if index < count, isSet(index) {
                if start < 0 { start = index }
            } else if start >= 0 {
                body(start, index - 1)
                start = -1
            }
        }
    }
}
