import PhysicalDesignModel

/// Finds taps that cover all free sites of one row.
///
/// The search is exact: it finds an arrangement whenever one exists. A column is viable when
/// it is legal and either covers the rest of the row or has a viable successor in reach. The
/// taps then go as far right as viability permits, which needs the fewest of them.
struct TapArrangement {
    let columns: RowColumns
    let siteWidth: Int64
    let tapSites: Int64
    let distance: Int64
    /// The first and last column that the end caps leave.
    let first: Int64
    let last: Int64

    /// Returns the column and region of each tap in ascending order, or `nil` when no arrangement exists.
    ///
    /// - Complexity: O(*n*) for *n* columns, times the cost of examining one position.
    func columns(_ budget: ExecutionBudget) throws -> [(column: Int64, region: Int?)]? {
        guard let start = uncovered(from: 0) else { return [] }
        guard first <= last else { return nil }
        // Entry n is the number of viable columns from last - n to last.
        var viable: [Int64] = []
        for column in stride(from: last, through: first, by: -1) {
            try budget.spend()
            let count = viable.last ?? 0
            viable.append(count + (isViable(column, viable) ? 1 : 0))
        }
        // Entry n is the greatest viable column up to first + n.
        var greatest: [Int64?] = []
        for column in first...last {
            try budget.spend()
            let entry = Int(last - column)
            greatest.append(viable[entry] > (entry == 0 ? 0 : viable[entry - 1]) ? column : greatest.last ?? nil)
        }
        var result: [(column: Int64, region: Int?)] = []
        var needed: Int64? = start, minimum = first
        while let point = needed {
            let limit = min(last, (point + distance) / siteWidth)
            guard limit >= minimum, let column = greatest[Int(limit - first)], column >= minimum,
                  case .free(let region) = columns.placement(at: column, width: tapSites) else { return nil }
            result.append((column, region))
            minimum = column + tapSites
            needed = uncovered(from: minimum * siteWidth + distance)
        }
        return result
    }

    private func isViable(_ column: Int64, _ viable: [Int64]) -> Bool {
        guard columns.placement(at: column, width: tapSites) != .blocked else { return false }
        let end = column + tapSites
        guard let next = uncovered(from: end * siteWidth + distance) else { return true }
        let limit = min(last, (next + distance) / siteWidth)
        guard end <= limit else { return false }
        // Viable columns in end...limit.
        return viable[Int(last - end)] > (limit == last ? 0 : viable[Int(last - limit) - 1])
    }

    /// Returns the first point of a free site at or after a distance from the row start.
    private func uncovered(from point: Int64) -> Int64? {
        var low = 0, high = columns.free.count
        while low < high {
            let middle = (low + high) / 2
            if columns.free[middle].upperBound * siteWidth <= point { low = middle + 1 } else { high = middle }
        }
        return low < columns.free.count ? max(point, columns.free[low].lowerBound * siteWidth) : nil
    }
}
