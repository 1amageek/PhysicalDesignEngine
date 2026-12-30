/// The assignment of rows to columns with the least sum.
enum Assignment {
    /// Returns the column of each row of a square matrix.
    ///
    /// - Complexity: O(*n*³).
    static func minimum(_ costs: [[Int64]]) -> [Int] {
        let count = costs.count
        var rowPrices = [Int64](repeating: 0, count: count + 1), columnPrices = rowPrices
        var rows = [Int](repeating: 0, count: count + 1), previous = rows
        for row in 1...max(1, count) where count > 0 {
            rows[0] = row
            var column = 0
            var slack = [Int64](repeating: .max, count: count + 1), used = [Bool](repeating: false, count: count + 1)
            repeat {
                used[column] = true
                let active = rows[column]
                var delta = Int64.max, next = 0
                for candidate in 1...count where !used[candidate] {
                    let reduced = costs[active - 1][candidate - 1] - rowPrices[active] - columnPrices[candidate]
                    if reduced < slack[candidate] { (slack[candidate], previous[candidate]) = (reduced, column) }
                    if slack[candidate] < delta { (delta, next) = (slack[candidate], candidate) }
                }
                for candidate in 0...count {
                    if used[candidate] {
                        rowPrices[rows[candidate]] += delta
                        columnPrices[candidate] -= delta
                    } else if slack[candidate] != .max {
                        slack[candidate] -= delta
                    }
                }
                column = next
            } while rows[column] != 0
            while column != 0 {
                rows[column] = rows[previous[column]]
                column = previous[column]
            }
        }
        var result = [Int](repeating: 0, count: count)
        for column in 1...max(1, count) where count > 0 { result[rows[column] - 1] = column - 1 }
        return result
    }
}
