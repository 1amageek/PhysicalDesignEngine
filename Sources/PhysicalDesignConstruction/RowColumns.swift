import PhysicalDesignModel

/// The positions of one row that a cell can take.
struct RowColumns {
    enum Placement: Equatable {
        /// The sites are free. The value is the region that contains them.
        case free(region: Int?)
        case blocked
    }

    /// The site ranges without a blockage in ascending order.
    let free: [Range<Int64>]
    private let extent: Rect
    private let siteWidth: Int64
    private let regions: [(number: Int, rects: [Rect])]

    /// - Parameter regions: The number and the rectangles of each region that overlaps the row.
    init(extent: Rect, siteWidth: Int64, blockages: [Rect], regions: [(number: Int, rects: [Rect])]) {
        self.extent = extent
        self.siteWidth = siteWidth
        self.regions = regions
        free = PhysicalState.freeSites(of: extent, siteWidth: siteWidth, blockages: blockages)
    }

    /// Returns whether a cell of `width` sites can start at a column.
    ///
    /// A cell lies inside one region or outside all of them.
    ///
    /// - Complexity: O(log *b* + *r*) for *b* free ranges and *r* rectangles of regions.
    func placement(at column: Int64, width: Int64) -> Placement {
        var low = 0, high = free.count
        while low < high {
            let middle = (low + high) / 2
            if free[middle].upperBound <= column { low = middle + 1 } else { high = middle }
        }
        guard low < free.count, free[low].lowerBound <= column, column + width <= free[low].upperBound else { return .blocked }
        guard !regions.isEmpty else { return .free(region: nil) }
        let rect = Rect(extent.x0 + column * siteWidth, extent.y0, extent.x0 + (column + width) * siteWidth, extent.y1)
        let entered = regions.filter { $0.rects.contains { $0.overlaps(rect) } }
        guard let region = entered.first else { return .free(region: nil) }
        guard entered.count == 1, RectCover.contains(rect, in: region.rects) else { return .blocked }
        return .free(region: region.number)
    }
}
