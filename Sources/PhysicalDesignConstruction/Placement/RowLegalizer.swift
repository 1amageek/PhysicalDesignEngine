import PhysicalDesignModel

/// Moves cells to free sites of rows with a small displacement.
struct RowLegalizer {
    /// Neighboring cells of one segment that touch each other.
    private struct Cluster {
        var weight: Double
        /// The sum of weight times the wished position, less the offsets inside the cluster.
        var moment: Double
        var width: Int64
        var first: Int
        func position(_ limit: Int64) -> Double { min(max(moment / weight, 0), Double(limit - width)) }
    }

    /// The result: the segment and the first site of each cell.
    struct Placement {
        var segment: [Int32]
        var site: [Int64]
    }

    let problem: PlacementProblem
    let budget: ExecutionBudget

    /// - Parameters:
    ///   - x: The wished lower left corner of each cell.
    ///   - y: The wished lower left corner of each cell.
    func legalize(x: [Double], y: [Double]) throws -> Placement {
        let segments = problem.segments, site = Double(problem.siteWidth)
        var lines: [Int64: [Int]] = [:]
        for (index, segment) in segments.enumerated() { lines[segment.y0, default: []].append(index) }
        let heights = lines.keys.sorted(), rows = heights.map { lines[$0] ?? [] }
        var used = [Int64](repeating: 0, count: segments.count)
        var clusters = [[Cluster]](repeating: [], count: segments.count)
        var members = [[Int]](repeating: [], count: segments.count)
        try budget.spend(x.count)
        let order = x.indices.sorted { (x[$0], $0) < (x[$1], $1) }

        /// Returns the position of a cell at the end of a segment and the clusters that it joins.
        func trial(_ cell: Int, _ segment: Int) -> (position: Double, merged: Cluster, kept: Int) {
            let width = problem.widths[cell], limit = segments[segment].count
            let wish = (x[cell] - Double(segments[segment].x0)) / site
            var cluster = Cluster(weight: Double(width), moment: Double(width) * wish, width: width, first: members[segment].count)
            var kept = clusters[segment].count
            while kept > 0 {
                let previous = clusters[segment][kept - 1]
                guard previous.position(limit) + Double(previous.width) > cluster.position(limit) else { break }
                cluster = Cluster(weight: previous.weight + cluster.weight,
                                  moment: previous.moment + cluster.moment - cluster.weight * Double(previous.width),
                                  width: previous.width + cluster.width, first: previous.first)
                kept -= 1
            }
            return (cluster.position(limit) + Double(cluster.width - width), cluster, kept)
        }

        for cell in order {
            let width = problem.widths[cell]
            var best: (cost: Double, segment: Int, merged: Cluster, kept: Int)?
            func consider(_ line: Int) throws {
                let dy = Double(heights[line]) - y[cell]
                for segment in rows[line] where segments[segment].group == problem.groups[cell] && used[segment] + width <= segments[segment].count {
                    let x0 = Double(segments[segment].x0), x1 = x0 + Double(segments[segment].count - width) * site
                    let outside = max(0, x0 - x[cell], x[cell] - x1)
                    if let best, outside * outside + dy * dy >= best.cost { continue }
                    let result = trial(cell, segment), dx = x0 + result.position * site - x[cell]
                    try budget.spend(clusters[segment].count - result.kept + 1)
                    let cost = dx * dx + dy * dy
                    if best.map({ cost < $0.cost }) ?? true { best = (cost, segment, result.merged, result.kept) }
                }
            }
            var above = heights.partitioningIndex { Double($0) >= y[cell] }, below = above - 1
            while above < heights.count || below >= 0 {
                let up = above < heights.count ? Double(heights[above]) - y[cell] : .infinity
                let down = below >= 0 ? y[cell] - Double(heights[below]) : .infinity
                if let best, min(up, down) * min(up, down) >= best.cost { break }
                if up <= down {
                    try consider(above)
                    above += 1
                } else {
                    try consider(below)
                    below -= 1
                }
            }
            guard let best else {
                throw Refusal(.exhaustedLimit, code: "placement_rows", subject: "cell \(cell)", "No row has room.")
            }
            clusters[best.segment].removeSubrange(best.kept...)
            clusters[best.segment].append(best.merged)
            members[best.segment].append(cell)
            used[best.segment] += width
        }

        var result = Placement(segment: [Int32](repeating: 0, count: x.count), site: [Int64](repeating: 0, count: x.count))
        for segment in segments.indices {
            var end: Int64 = 0
            // Rounding keeps the order. The space behind each cluster is reserved for the cells that follow.
            var behind = used[segment]
            for (number, cluster) in clusters[segment].enumerated() {
                let last = number + 1 < clusters[segment].count ? clusters[segment][number + 1].first : members[segment].count
                var position = max(end, min(Int64(cluster.position(segments[segment].count).rounded()), segments[segment].count - behind))
                for cell in members[segment][cluster.first..<last] {
                    result.segment[cell] = Int32(segment)
                    result.site[cell] = position
                    position += problem.widths[cell]
                    behind -= problem.widths[cell]
                }
                end = position
            }
        }
        return result
    }
}

extension Array {
    /// Returns the first index whose element belongs to the second part of a partitioned array.
    ///
    /// - Complexity: O(log *n*).
    func partitioningIndex(_ belongsToSecond: (Element) throws -> Bool) rethrows -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if try belongsToSecond(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
