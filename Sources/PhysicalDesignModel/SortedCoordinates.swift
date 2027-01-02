extension [Int64] {
    /// Returns the index of the first element that is at least `value` in an ascending array.
    ///
    /// - Complexity: O(log *n*).
    public func firstIndex(atLeast value: Int64) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
