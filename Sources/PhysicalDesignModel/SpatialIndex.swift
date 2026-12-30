/// A hierarchical grid over rectangles.
///
/// Each rectangle is stored at the level whose bins are at least as large as its
/// longer side, so it occupies at most four bins.
public struct SpatialIndex: Sendable {
    private struct Bin: Hashable {
        let level: Int32
        let x: Int32
        let y: Int32
    }

    private static let baseShift = 9
    private var bins: [Bin: [Int32]] = [:]
    private var levels: Set<Int32> = []
    public private(set) var rects: [Rect] = []

    public init() {}

    public init(_ rects: [Rect]) {
        self.rects.reserveCapacity(rects.count)
        for rect in rects { insert(rect) }
    }

    /// Adds a rectangle and returns its index.
    @discardableResult
    public mutating func insert(_ rect: Rect) -> Int {
        let index = rects.count
        rects.append(rect)
        var level: Int32 = 0
        while (Int64(1) << (Int64(Self.baseShift) + Int64(level))) < rect.longSide { level += 1 }
        levels.insert(level)
        let shift = Int64(Self.baseShift) + Int64(level)
        for x in (rect.x0 >> shift)...(rect.x1 >> shift) {
            for y in (rect.y0 >> shift)...(rect.y1 >> shift) {
                bins[Bin(level: level, x: Int32(truncatingIfNeeded: x), y: Int32(truncatingIfNeeded: y)), default: []]
                    .append(Int32(index))
            }
        }
        return index
    }

    /// Calls `body` once for each rectangle that touches `region`, in ascending index order.
    public func forEach(touching region: Rect, _ body: (Int) throws -> Void) rethrows {
        for index in indices(touching: region) { try body(index) }
    }

    /// Returns the indices of rectangles that touch `region` in ascending order.
    public func indices(touching region: Rect) -> [Int] {
        var found: [Int] = []
        for level in levels {
            let shift = Int64(Self.baseShift) + Int64(level)
            let columns = (region.x0 >> shift)...(region.x1 >> shift)
            let lines = (region.y0 >> shift)...(region.y1 >> shift)
            // A region larger than the stored data reads the data instead of empty bins.
            if columns.count * lines.count > rects.count {
                return rects.indices.filter { rects[$0].touches(region) }
            }
            for x in columns {
                for y in lines {
                    guard let bin = bins[Bin(level: level, x: Int32(truncatingIfNeeded: x),
                                             y: Int32(truncatingIfNeeded: y))] else { continue }
                    for index in bin where rects[Int(index)].touches(region) { found.append(Int(index)) }
                }
            }
        }
        guard found.count > 1 else { return found }
        found.sort()
        var last = -1
        return found.filter { index in
            defer { last = index }
            return index != last
        }
    }
}
