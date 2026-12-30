import Darwin

/// The weighted-average approximation of the half perimeter of every net.
struct SmoothWirelength {
    /// The first pin of each net and the end of the last one.
    let starts: [Int]
    let cells: [Int32]
    /// The position of a fixed pin, or the distance from the center of the cell.
    let offsets: [Double]
    private var up: [Double]
    private var down: [Double]

    init(starts: [Int], cells: [Int32], offsets: [Double]) {
        self.starts = starts
        self.cells = cells
        self.offsets = offsets
        let largest = zip(starts.dropFirst(), starts).map { $0 - $1 }.max() ?? 0
        up = [Double](repeating: 0, count: largest)
        down = up
    }

    /// Adds the gradient along one axis and returns the exact weighted extent of all nets.
    ///
    /// - Parameter smoothing: The distance over which the maximum is smoothed.
    mutating func addGradient(at centers: [Double], weights: [Double], smoothing: Double, to gradient: inout [Double]) -> Double {
        let inverse = 1 / smoothing
        var total = 0.0
        for net in 0..<(starts.count - 1) {
            let first = starts[net], end = starts[net + 1]
            guard end - first > 1 else { continue }
            var low = Double.infinity, high = -Double.infinity
            for pin in first..<end {
                let cell = Int(cells[pin]), position = cell < 0 ? offsets[pin] : centers[cell] + offsets[pin]
                low = min(low, position)
                high = max(high, position)
            }
            let weight = weights[net]
            total += weight * (high - low)
            var upSum = 0.0, downSum = 0.0, upMoment = 0.0, downMoment = 0.0
            for pin in first..<end {
                let cell = Int(cells[pin]), position = cell < 0 ? offsets[pin] : centers[cell] + offsets[pin]
                // Positions relative to the ends keep the sums accurate.
                let a = exp((position - high) * inverse), b = exp((low - position) * inverse)
                up[pin - first] = a
                down[pin - first] = b
                upSum += a
                downSum += b
                upMoment += (position - high) * a
                downMoment += (position - low) * b
            }
            let upMean = upMoment / upSum, downMean = downMoment / downSum
            for pin in first..<end {
                let cell = Int(cells[pin])
                guard cell >= 0 else { continue }
                let position = centers[cell] + offsets[pin], a = up[pin - first], b = down[pin - first]
                let above = a / upSum * (1 + (position - high - upMean) * inverse), below = b / downSum * (1 - (position - low - downMean) * inverse)
                gradient[cell] += weight * (above - below)
            }
        }
        return total
    }
}
