import PhysicalDesignModel

/// The union of touching rectangles of one net on one layer.
struct MergedMetal {
    /// Every rectangle inside the union that cannot be enlarged.
    let maximalRects: [Rect]
    let area: Int64
    /// The length of all edges, including those of holes.
    let perimeter: Int64
    /// Areas of the holes in the union, with their bounding boxes.
    let holes: [(area: Int64, box: Rect)]

    /// Keeps drawn shapes whose union has no rule of its own.
    init(drawn rects: [Rect]) {
        maximalRects = rects
        area = 0
        perimeter = 0
        holes = []
    }

    init(_ rects: [Rect], budget: ExecutionBudget) throws {
        if rects.count == 1 {
            maximalRects = rects
            area = rects[0].area
            perimeter = 2 * (rects[0].width + rects[0].height)
            holes = []
            return
        }
        let xs = Set(rects.flatMap { [$0.x0, $0.x1] }).sorted()
        let ys = Set(rects.flatMap { [$0.y0, $0.y1] }).sorted()
        let columns = xs.count - 1, lines = ys.count - 1
        guard columns > 0, lines > 0 else {
            maximalRects = []
            area = 0
            perimeter = 0
            holes = []
            return
        }
        try budget.spend(columns * lines)
        let xIndex = Dictionary(uniqueKeysWithValues: xs.enumerated().map { ($1, $0) })
        let yIndex = Dictionary(uniqueKeysWithValues: ys.enumerated().map { ($1, $0) })
        var filled = [Bool](repeating: false, count: columns * lines)
        for rect in rects {
            guard let left = xIndex[rect.x0], let right = xIndex[rect.x1],
                  let bottom = yIndex[rect.y0], let top = yIndex[rect.y1] else { continue }
            for line in bottom..<top {
                for column in left..<right { filled[line * columns + column] = true }
            }
        }
        var total: Int64 = 0, edges: Int64 = 0
        for line in 0..<lines {
            for column in 0..<columns where filled[line * columns + column] {
                let width = xs[column + 1] - xs[column], height = ys[line + 1] - ys[line]
                total += width * height
                if column == 0 || !filled[line * columns + column - 1] { edges += height }
                if column == columns - 1 || !filled[line * columns + column + 1] { edges += height }
                if line == 0 || !filled[(line - 1) * columns + column] { edges += width }
                if line == lines - 1 || !filled[(line + 1) * columns + column] { edges += width }
            }
        }
        area = total
        perimeter = edges
        maximalRects = Self.maximal(filled, xs: xs, ys: ys)
        holes = Self.holes(filled, xs: xs, ys: ys)
    }

    /// Enumerates maximal rectangles with a stack over column heights for each top line.
    private static func maximal(_ filled: [Bool], xs: [Int64], ys: [Int64]) -> [Rect] {
        let columns = xs.count - 1, lines = ys.count - 1
        var heights = [Int](repeating: 0, count: columns)
        var result: [Rect] = []
        for line in 0..<lines {
            // Prefix counts of the next line decide whether a rectangle can still grow upwards.
            var above = [Int](repeating: 0, count: columns + 1)
            for column in 0..<columns {
                heights[column] = filled[line * columns + column] ? heights[column] + 1 : 0
                let next = line + 1 < lines && filled[(line + 1) * columns + column]
                above[column + 1] = above[column] + (next ? 1 : 0)
            }
            var stack: [(start: Int, height: Int)] = []
            for column in 0...columns {
                let height = column < columns ? heights[column] : 0
                var start = column
                while let last = stack.last, last.height >= height {
                    stack.removeLast()
                    if last.height > height, above[column] - above[last.start] < column - last.start {
                        result.append(Rect(xs[last.start], ys[line + 1 - last.height], xs[column], ys[line + 1]))
                    }
                    start = last.start
                }
                if height > 0 { stack.append((start, height)) }
            }
        }
        return result
    }

    private static func holes(_ filled: [Bool], xs: [Int64], ys: [Int64]) -> [(area: Int64, box: Rect)] {
        let columns = xs.count - 1, lines = ys.count - 1
        var seen = filled
        var result: [(area: Int64, box: Rect)] = []
        for start in seen.indices where !seen[start] {
            var stack = [start]
            seen[start] = true
            var isOpen = false
            var area: Int64 = 0
            var box: Rect?
            while let cell = stack.popLast() {
                let line = cell / columns, column = cell % columns
                let rect = Rect(xs[column], ys[line], xs[column + 1], ys[line + 1])
                area += rect.area
                box = box?.union(rect) ?? rect
                if line == 0 || column == 0 || line == lines - 1 || column == columns - 1 { isOpen = true }
                if line > 0, !seen[cell - columns] { seen[cell - columns] = true; stack.append(cell - columns) }
                if line < lines - 1, !seen[cell + columns] { seen[cell + columns] = true; stack.append(cell + columns) }
                if column > 0, !seen[cell - 1] { seen[cell - 1] = true; stack.append(cell - 1) }
                if column < columns - 1, !seen[cell + 1] { seen[cell + 1] = true; stack.append(cell + 1) }
            }
            if !isOpen, let box { result.append((area, box)) }
        }
        return result
    }
}
