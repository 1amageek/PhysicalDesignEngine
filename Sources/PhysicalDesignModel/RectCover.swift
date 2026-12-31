/// Relations between a rectangle and a union of rectangles.
public enum RectCover {
    /// Returns whether the union of closed rectangles contains a rectangle, which can be a line or a point.
    public static func contains(_ rect: Rect, in cover: [Rect]) -> Bool {
        if rect.width == 0 || rect.height == 0 { return containsLine(rect, in: cover) }
        var remaining = [rect]
        for piece in cover where piece.overlaps(rect) {
            var next: [Rect] = []
            for part in remaining {
                guard part.overlaps(piece), let shared = part.intersection(piece) else {
                    next.append(part)
                    continue
                }
                if part.x0 < shared.x0 { next.append(Rect(part.x0, part.y0, shared.x0, part.y1)) }
                if shared.x1 < part.x1 { next.append(Rect(shared.x1, part.y0, part.x1, part.y1)) }
                if part.y0 < shared.y0 { next.append(Rect(shared.x0, part.y0, shared.x1, shared.y0)) }
                if shared.y1 < part.y1 { next.append(Rect(shared.x0, shared.y1, shared.x1, part.y1)) }
            }
            remaining = next
            if remaining.isEmpty { return true }
        }
        return remaining.isEmpty
    }

    private static func containsLine(_ line: Rect, in cover: [Rect]) -> Bool {
        let isVertical = line.width == 0
        let parts = cover.compactMap { $0.intersection(line) }.map { isVertical ? ($0.y0, $0.y1) : ($0.x0, $0.x1) }.sorted { $0 < $1 }
        var reached = isVertical ? line.y0 : line.x0
        let end = isVertical ? line.y1 : line.x1
        guard let first = parts.first, first.0 <= reached else { return false }
        for part in parts {
            if part.0 > reached { return false }
            reached = max(reached, part.1)
        }
        return reached >= end
    }

    /// The region that separates two rectangles.
    public static func region(between first: Rect, _ second: Rect) -> Rect {
        let x = first.x1 < second.x0 ? (first.x1, second.x0) : second.x1 < first.x0 ? (second.x1, first.x0)
            : (max(first.x0, second.x0), min(first.x1, second.x1))
        let y = first.y1 < second.y0 ? (first.y1, second.y0) : second.y1 < first.y0 ? (second.y1, first.y0)
            : (max(first.y0, second.y0), min(first.y1, second.y1))
        return Rect(x.0, y.0, x.1, y.1)
    }

    /// Returns whether metal fills the space between two rectangles or bends around a concave corner of it.
    ///
    /// The second case applies to rectangles that face each other with their corners. The space is
    /// then a pocket whose two edges meet, so no two edges of the metal face each other across it.
    ///
    /// - Parameter metal: The metal near the space, which contains both rectangles.
    public static func joins(_ first: Rect, _ second: Rect, metal: [Rect]) -> Bool {
        let space = region(between: first, second)
        if contains(space, in: metal) { return true }
        guard max(first.x0, second.x0) >= min(first.x1, second.x1), max(first.y0, second.y0) >= min(first.y1, second.y1) else { return false }
        let left = Rect(space.x0, space.y0, space.x0, space.y1), right = Rect(space.x1, space.y0, space.x1, space.y1)
        let bottom = Rect(space.x0, space.y0, space.x1, space.y0), top = Rect(space.x0, space.y1, space.x1, space.y1)
        // The corners of the rectangles are opposite corners of the space.
        let isRising = (first.x0 <= second.x0) == (first.y0 <= second.y0)
        return (isRising ? [[left, top], [bottom, right]] : [[left, bottom], [top, right]])
            .contains { path in path.allSatisfy { contains($0, in: metal) } }
    }

    /// Returns the smallest distance through a maximal rectangle between two opposite edges of its metal, rounded down.
    ///
    /// Edges that do not face each other are measured between their ends. Any two edges that are
    /// closer than a limit bound a maximal rectangle that is narrower than the limit.
    public static func width(across rect: Rect, in metal: [Rect]) -> Int64? {
        /// The parts of a side with no metal behind them.
        func edges(_ low: Int64, _ high: Int64, _ behind: [(Int64, Int64)]) -> [(low: Int64, high: Int64)] {
            var result: [(low: Int64, high: Int64)] = [], start = low
            for part in behind.sorted(by: { $0 < $1 }) where part.1 > start {
                if part.0 > start { result.append((start, min(part.0, high))) }
                start = max(start, part.1)
                if start >= high { return result }
            }
            result.append((start, high))
            return result
        }
        func distance(_ extent: Int64, _ first: [(low: Int64, high: Int64)], _ second: [(low: Int64, high: Int64)]) -> Int64? {
            var best: Int64?
            for one in first {
                for other in second {
                    let offset = max(0, one.low - other.high, other.low - one.high)
                    best = min(best ?? .max, extent * extent + offset * offset)
                }
            }
            return best
        }
        let across = metal.filter { $0.y0 < rect.y1 && $0.y1 > rect.y0 }, along = metal.filter { $0.x0 < rect.x1 && $0.x1 > rect.x0 }
        let horizontal = distance(rect.width, edges(rect.y0, rect.y1, across.filter { $0.x0 < rect.x0 && $0.x1 >= rect.x0 }.map { ($0.y0, $0.y1) }),
                                  edges(rect.y0, rect.y1, across.filter { $0.x0 <= rect.x1 && $0.x1 > rect.x1 }.map { ($0.y0, $0.y1) }))
        let vertical = distance(rect.height, edges(rect.x0, rect.x1, along.filter { $0.y0 < rect.y0 && $0.y1 >= rect.y0 }.map { ($0.x0, $0.x1) }),
                                edges(rect.x0, rect.x1, along.filter { $0.y0 <= rect.y1 && $0.y1 > rect.y1 }.map { ($0.x0, $0.x1) }))
        guard let square = [horizontal, vertical].compactMap({ $0 }).min() else { return nil }
        var root = Int64(Double(square).squareRoot())
        while root * root > square { root -= 1 }
        while (root + 1) * (root + 1) <= square { root += 1 }
        return root
    }
}
