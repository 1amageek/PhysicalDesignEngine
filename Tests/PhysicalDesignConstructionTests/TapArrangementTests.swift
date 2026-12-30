@testable import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct TapArrangementTests {
    /// A short row with sites of ten units.
    private struct Row {
        let count: Int64
        let width: Int64
        let distance: Int64
        let columns: RowColumns

        init(_ generator: inout SeededGenerator) {
            count = Int64.random(in: 4...12, using: &generator)
            width = Int64.random(in: 1...2, using: &generator)
            distance = Int64.random(in: 0...45, using: &generator)
            let extent = Rect(0, 0, count * 10, 10)
            var blockages: [Rect] = []
            for _ in 0..<Int.random(in: 0...2, using: &generator) {
                let start = Int64.random(in: 0..<extent.x1, using: &generator)
                blockages.append(Rect(start, 0, start + Int64.random(in: 1...25, using: &generator), 10))
            }
            columns = RowColumns(extent: extent, siteWidth: 10, blockages: blockages, regions: [])
        }

        var legal: [Int64] { (0...(count - width)).filter { columns.placement(at: $0, width: width) != .blocked } }

        /// Examines every unit of the free sites.
        func accepts(_ taps: [Int64]) -> Bool {
            for (first, second) in zip(taps, taps.dropFirst()) where first + width > second { return false }
            for range in columns.free {
                for point in (range.lowerBound * 10)..<(range.upperBound * 10) {
                    let isCovered = taps.contains { tap in tap * 10 - distance <= point && point < (tap + width) * 10 + distance }
                    if !isCovered { return false }
                }
            }
            return true
        }

        /// The size of the smallest accepted choice of legal columns.
        var fewest: Int? {
            let legal = legal
            var result: Int?
            for choice in 0..<(1 << legal.count) where choice.nonzeroBitCount < result ?? .max {
                let taps = legal.indices.filter { choice & (1 << $0) != 0 }.map { legal[$0] }
                if accepts(taps) { result = taps.count }
            }
            return result
        }
    }

    /// Compares the search with every arrangement.
    @Test func findsTheFewestTapsWheneverAnArrangementExists() throws {
        var generator = SeededGenerator(seed: 7), solved = 0, refused = 0
        for _ in 0..<1500 {
            let row = Row(&generator)
            let found = try TapArrangement(columns: row.columns, siteWidth: 10, tapSites: row.width, distance: row.distance, first: 0,
                                           last: row.count - row.width).columns(.ample)?.map(\.column)
            #expect(found?.count == row.fewest)
            if let found {
                solved += 1
                #expect(row.accepts(found) && Set(found).isSubset(of: row.legal))
            } else {
                refused += 1
            }
        }
        #expect(solved > 100 && refused > 100)
    }
}
