import PhysicalDesignModel

/// Derives the maximal rectangles, the area and the boundary of a union of rectangles.
///
/// A line moves upwards over the rectangles. It keeps the cross-section of the union as
/// segments, each with the height at which its metal starts. A rectangle is maximal when its
/// metal ends at the line, its sides cannot move outwards, and it reaches down to the highest
/// start among its segments. Only segments next to a change are visited.
struct MetalSweep {
    private struct Segment {
        /// The left end. The segment reaches to the next one.
        var x: Int64
        /// The number of rectangles that cover the segment.
        var count: Int32
        /// The height at which the metal starts, or `none` without metal.
        var start: Int64
        /// The height at which the vertical edge at `x` starts, or `none` without an edge.
        var edge: Int64
        var isMetalLeft: Bool

        var isFilled: Bool { start != MetalSweep.none }
    }

    /// A directed part of the boundary with metal on its left side.
    private struct Edge {
        let from: Point
        let to: Point
    }

    private static let none = Int64.max

    private let budget: ExecutionBudget
    private var section = [Segment(x: .min, count: 0, start: none, edge: none, isMetalLeft: false)]
    private var edges: [Edge] = []
    private(set) var maximalRects: [Rect] = []
    private(set) var area: Int64 = 0
    private(set) var perimeter: Int64 = 0

    init(budget: ExecutionBudget) { self.budget = budget }

    mutating func run(_ rects: [Rect]) throws {
        try budget.spend(rects.count)
        // The order in x adds new segments near the end of the section, where few others move.
        let starts = rects.sorted { ($0.y0, $0.x0) < ($1.y0, $1.x0) }, ends = rects.sorted { ($0.y1, $0.x0) < ($1.y1, $1.x0) }
        var nextStart = 0, nextEnd = 0
        while nextEnd < ends.count {
            let y = nextStart < starts.count ? min(starts[nextStart].y0, ends[nextEnd].y1) : ends[nextEnd].y1
            var touched: [(low: Int64, high: Int64)] = []
            while nextStart < starts.count, starts[nextStart].y0 == y {
                try cover(starts[nextStart], 1)
                touched.append((starts[nextStart].x0, starts[nextStart].x1))
                nextStart += 1
            }
            while nextEnd < ends.count, ends[nextEnd].y1 == y {
                try cover(ends[nextEnd], -1)
                touched.append((ends[nextEnd].x0, ends[nextEnd].x1))
                nextEnd += 1
            }
            touched.sort { $0 < $1 }
            var ranges: [(low: Int64, high: Int64)] = []
            for part in touched {
                if let last = ranges.last, part.low <= last.high {
                    ranges[ranges.count - 1].high = max(last.high, part.high)
                } else {
                    ranges.append(part)
                }
            }
            // A rectangle can end in several ranges, so all of them see the section before the change.
            try collect(ranges, y)
            for range in ranges { try change(range, y) }
        }
    }

    // MARK: Section

    /// Returns the last segment that starts at or before `x`.
    private func segment(at x: Int64) -> Int {
        var low = 0, high = section.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if section[middle].x <= x { low = middle } else { high = middle }
        }
        return low
    }

    private mutating func split(at x: Int64) -> Int {
        let index = segment(at: x)
        guard section[index].x != x else { return index }
        var part = section[index]
        part.x = x
        part.edge = Self.none
        section.insert(part, at: index + 1)
        return index + 1
    }

    private mutating func cover(_ rect: Rect, _ change: Int32) throws {
        let first = split(at: rect.x0), last = split(at: rect.x1)
        try budget.spend(last - first)
        for index in first..<last { section[index].count += change }
    }

    /// Adds the maximal rectangles that contain metal which ends in one of the ranges at `y`.
    ///
    /// Every run of adjacent segments with metal is visited once, however many of them end.
    private mutating func collect(_ ranges: [(low: Int64, high: Int64)], _ y: Int64) throws {
        var visited = 0
        for range in ranges {
            var index = max(visited, segment(at: range.low))
            let last = segment(at: range.high)
            while index < last {
                guard section[index].isFilled, section[index].count == 0 else {
                    index += 1
                    continue
                }
                // The first and the last segment never hold metal.
                var low = index, high = index + 1
                while section[low - 1].isFilled { low -= 1 }
                while section[high].isFilled { high += 1 }
                try budget.spend(high - low)
                addMaximalRects(low..<high, y)
                index = high
                visited = high
            }
        }
    }

    /// Adds the maximal rectangles of a run that end at `y`.
    ///
    /// The open rectangles start at decreasing heights from left to right. A segment that
    /// starts higher than an open rectangle ends it on the right.
    private mutating func addMaximalRects(_ run: Range<Int>, _ y: Int64) {
        var open: [(start: Int64, left: Int, endingBefore: Int)] = [], ending = 0
        for index in run.lowerBound...run.upperBound {
            // The segment after the run holds no metal, so its start is above every other one.
            let start = section[index].start
            var left = index, endingBefore = ending
            while let last = open.last, last.start < start {
                open.removeLast()
                if ending > last.endingBefore { maximalRects.append(Rect(section[last.left].x, last.start, section[index].x, y)) }
                (left, endingBefore) = (last.left, last.endingBefore)
            }
            if open.last?.start != start { open.append((start, left, endingBefore)) }
            if section[index].count == 0 { ending += 1 }
        }
    }

    /// Applies the new coverage to the metal of a range.
    private mutating func change(_ range: (low: Int64, high: Int64), _ y: Int64) throws {
        let first = segment(at: range.low), last = segment(at: range.high)
        try budget.spend(last - first + 1)
        for index in first..<last {
            let low = section[index].x, high = section[index + 1].x, isCovered = section[index].count > 0
            guard section[index].isFilled != isCovered else { continue }
            perimeter += high - low
            if isCovered {
                edges.append(Edge(from: Point(low, y), to: Point(high, y)))
                section[index].start = y
            } else {
                edges.append(Edge(from: Point(high, y), to: Point(low, y)))
                area += (high - low) * (y - section[index].start)
                section[index].start = Self.none
            }
        }
        for index in first...last {
            let isMetalLeft = section[index - 1].isFilled, isEdge = isMetalLeft != section[index].isFilled
            let segment = section[index]
            if isEdge, segment.edge != Self.none, segment.isMetalLeft == isMetalLeft { continue }
            if segment.edge != Self.none {
                perimeter += y - segment.edge
                let low = Point(segment.x, segment.edge), high = Point(segment.x, y)
                edges.append(segment.isMetalLeft ? Edge(from: low, to: high) : Edge(from: high, to: low))
            }
            section[index].edge = isEdge ? y : Self.none
            section[index].isMetalLeft = isMetalLeft
        }
        // Segments that continue the one before them are joined with it in one pass.
        var kept = first, before = section[first - 1]
        for index in first...last {
            let segment = section[index]
            if segment.edge != Self.none || segment.count != before.count || segment.start != before.start {
                section[kept] = segment
                kept += 1
            }
            before = segment
        }
        section.removeSubrange(kept..<(last + 1))
    }

    // MARK: Holes

    /// Returns the regions without metal that metal surrounds.
    ///
    /// Regions that touch each other or the outside only at a corner are different regions.
    func holes() throws -> [(area: Int64, box: Rect)] {
        try budget.spend(edges.count)
        var starting: [Point: (first: Int, second: Int?)] = [:]
        for (index, edge) in edges.enumerated() {
            if let known = starting[edge.from] { starting[edge.from] = (known.first, index) } else { starting[edge.from] = (index, nil) }
        }
        /// The direction in quarter turns counterclockwise from the positive x axis.
        func direction(_ edge: Edge) -> Int {
            edge.from.y == edge.to.y ? (edge.to.x > edge.from.x ? 0 : 2) : (edge.to.y > edge.from.y ? 1 : 3)
        }
        var isVisited = [Bool](repeating: false, count: edges.count)
        var result: [(area: Int64, box: Rect)] = []
        for start in edges.indices where !isVisited[start] {
            var signedArea: Int64 = 0, index = start
            var box = Rect(edges[start].from.x, edges[start].from.y, edges[start].from.x, edges[start].from.y)
            while !isVisited[index] {
                try budget.spend()
                isVisited[index] = true
                let edge = edges[index]
                box = box.union(Rect(edge.to.x, edge.to.y, edge.to.x, edge.to.y))
                // Partial sums can wrap around. The sum of a whole loop cannot.
                signedArea &+= (edge.from.x - edges[start].from.x) &* (edge.to.y - edge.from.y)
                guard let next = starting[edge.to] else { break }
                // At a corner contact, a turn to the right stays at the same region without metal.
                let right = (direction(edge) + 3) % 4
                if let second = next.second, direction(edges[second]) == right { index = second } else { index = next.first }
            }
            if signedArea < 0 { result.append((-signedArea, box)) }
        }
        return result.sorted { ($0.box, $0.area) < ($1.box, $1.area) }
    }
}
