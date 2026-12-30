import PhysicalDesignModel

/// The union of rectangles of one net on one layer that share edges or areas.
struct MergedMetal {
    /// Every rectangle inside the union that cannot be enlarged, in ascending order.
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
        guard rects.count > 1 else {
            maximalRects = rects
            area = rects.first?.area ?? 0
            perimeter = rects.first.map { 2 * ($0.width + $0.height) } ?? 0
            holes = []
            return
        }
        var sweep = MetalSweep(budget: budget)
        try sweep.run(rects.filter { $0.width > 0 && $0.height > 0 })
        maximalRects = sweep.maximalRects.sorted()
        area = sweep.area
        perimeter = sweep.perimeter
        // Fewer than four rectangles cannot surround a hole.
        holes = rects.count < 4 ? [] : try sweep.holes()
    }
}
