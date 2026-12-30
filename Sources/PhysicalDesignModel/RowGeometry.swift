extension PhysicalState.Row {
    /// Returns the area of the row, or `nil` when the process has no such site.
    public func extent(_ rules: ProcessRules) -> Rect? {
        guard let site = rules.sites[site] else { return nil }
        return Rect(origin.x, origin.y, origin.x + count * site.width, origin.y + site.height)
    }
}

extension PhysicalState {
    /// Returns the site ranges of a row that placement blockages leave free, in ascending order.
    ///
    /// A site is blocked when a blockage covers a part of it.
    public static func freeSites(of extent: Rect, siteWidth: Int64, blockages: [Rect]) -> [Range<Int64>] {
        let count = extent.width / siteWidth
        var ranges: [Range<Int64>] = [], start: Int64 = 0
        for blockage in blockages.filter({ $0.overlaps(extent) }).sorted() {
            let first = max(0, (blockage.x0 - extent.x0) / siteWidth), end = min(count, (blockage.x1 - extent.x0 + siteWidth - 1) / siteWidth)
            if first > start { ranges.append(start..<first) }
            start = max(start, end)
        }
        if start < count { ranges.append(start..<count) }
        return ranges
    }
}
