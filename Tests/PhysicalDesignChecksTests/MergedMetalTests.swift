@testable import PhysicalDesignChecks
import PhysicalDesignModel
import Testing

@Suite struct MergedMetalTests {
    private func budget(_ work: Int64 = 100_000_000) -> ExecutionBudget {
        ExecutionBudget(.init(seconds: 60, work: work, memoryBytes: 8_000_000_000))
    }

    private func expectEqual(_ rects: [Rect]) throws {
        let sweep = try MergedMetal(rects, budget: budget()), grid = GridUnion(rects)
        #expect(sweep.maximalRects == grid.maximalRects.sorted(), "\(rects)")
        #expect(sweep.area == grid.area && sweep.perimeter == grid.perimeter, "\(rects)")
        let holes = grid.holes.sorted { ($0.box, $0.area) < ($1.box, $1.area) }
        #expect(sweep.holes.map(\.area) == holes.map(\.area) && sweep.holes.map(\.box) == holes.map(\.box), "\(rects)")
    }

    /// Small coordinates make equal edges, corner contacts and holes frequent.
    @Test(arguments: 0..<8) func sweepEqualsTheGrid(_ part: UInt64) throws {
        var state = 0x9E37_79B9_7F4A_7C15 &* (part + 1)
        func random(_ bound: Int64) -> Int64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int64(state >> 33) % bound
        }
        for _ in 0..<1500 {
            let extent = 4 + random(12)
            let candidates = (0..<(2 + random(14))).map { _ in
                let x = random(extent), y = random(extent)
                return Rect(x, y, x + 1 + random(5), y + 1 + random(5))
            }
            // The union of one component is what the checks form.
            var rects = [candidates[0]]
            for rect in candidates.dropFirst() where rects.contains(where: { other in
                other.intersection(rect).map { $0.width > 0 || $0.height > 0 } ?? false
            }) { rects.append(rect) }
            try expectEqual(rects)
        }
    }

    /// The work follows the shapes and not the extent of their union.
    @Test func workOfAStaircaseIsLinear() throws {
        func work(_ count: Int64) throws -> Int64 {
            let budget = budget()
            let metal = try MergedMetal((0..<count).map { Rect($0 * 100, $0 * 100, $0 * 100 + 200, $0 * 100 + 100) }, budget: budget)
            #expect(metal.maximalRects.count == Int(2 * count - 1))
            return budget.usedWork
        }
        #expect(try work(40_000) < 5 * work(10_000))
    }

    /// A rail with pins above and below is one run of many segments that end together.
    @Test func workOfARailWithPinsIsLinear() throws {
        func work(_ count: Int64) throws -> Int64 {
            let budget = budget()
            let rects = [Rect(0, 100, count * 100, 200)]
                + (0..<count).flatMap { [Rect($0 * 100 + 10, 0, $0 * 100 + 40, 200), Rect($0 * 100 + 50, 100, $0 * 100 + 90, 300)] }
            let metal = try MergedMetal(rects, budget: budget)
            #expect(metal.maximalRects.count == Int(2 * count + 1))
            return budget.usedWork
        }
        #expect(try work(40_000) < 5 * work(10_000))
    }
}
