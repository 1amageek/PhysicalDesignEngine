/// The electrostatic field of cells that repel each other until they cover the free area evenly.
///
/// The charge density is the covered area beyond the target. Its potential solves Poisson's
/// equation with reflecting boundaries.
struct DensityField {
    /// The bins of the field.
    private struct Bins {
        let side: Int
        let origin: (x: Double, y: Double)
        let width: Double
        let height: Double

        /// The box over which a cell spreads its area in bins, and the factor that keeps its total area.
        ///
        /// Cells smaller than a bin are widened, so that the field stays smooth.
        func spread(_ x: Double, _ y: Double, _ cellWidth: Double, _ cellHeight: Double)
            -> (x0: Double, x1: Double, y0: Double, y1: Double, scale: Double) {
            let w = max(cellWidth, width * 1.4142135623730951), h = max(cellHeight, height * 1.4142135623730951)
            let left = (x - w / 2 - origin.x) / width, low = (y - h / 2 - origin.y) / height
            return (left, left + w / width, low, low + h / height, cellWidth * cellHeight / (w * h))
        }
    }

    let side: Int
    private let bins: Bins
    private let binWidth: Double
    private let binHeight: Double
    /// The area of each bin that no cell can use, multiplied by the target density.
    private let fixed: [Double]
    private let target: Double
    private var transform: CosineTransform
    private(set) var movable: [Double]
    private var fieldX: [Double]
    private var fieldY: [Double]
    private(set) var potential: [Double]

    /// - Parameter free: The area of each bin that cells can use.
    init(side: Int, origin: (x: Double, y: Double), width: Double, height: Double, free: [Double], target: Double) {
        self.side = side
        binWidth = width / Double(side)
        binHeight = height / Double(side)
        bins = Bins(side: side, origin: origin, width: binWidth, height: binHeight)
        self.target = target
        let bin = binWidth * binHeight
        fixed = free.map { max(0, bin - $0) * target }
        transform = CosineTransform(side: side)
        movable = [Double](repeating: 0, count: side * side)
        fieldX = movable
        fieldY = movable
        potential = movable
    }

    mutating func clear() { for index in movable.indices { movable[index] = 0 } }

    /// Adds the cells with the given centers.
    mutating func add(count: Int, _ x: [Double], _ y: [Double], _ widths: [Double], _ heights: [Double], offset: Int = 0) {
        let bin = binWidth * binHeight, n = side, geometry = bins
        movable.withUnsafeMutableBufferPointer { values in
            for index in offset..<(offset + count) {
                let box = geometry.spread(x[index], y[index], widths[index], heights[index]), scale = box.scale * bin
                let columns = max(0, Int(box.x0))...max(0, min(n - 1, Int(box.x1))), lines = max(0, Int(box.y0))...max(0, min(n - 1, Int(box.y1)))
                for line in lines {
                    let shareY = (min(box.y1, Double(line + 1)) - max(box.y0, Double(line))) * scale
                    for column in columns {
                        values[line * n + column] += (min(box.x1, Double(column + 1)) - max(box.x0, Double(column))) * shareY
                    }
                }
            }
        }
    }

    /// Computes the potential and the field of the cells that were added.
    mutating func solve() {
        let n = side, bin = binWidth * binHeight
        var density = [Double](repeating: 0, count: n * n), mean = 0.0
        for index in density.indices {
            density[index] = (movable[index] + fixed[index]) / bin
            mean += density[index]
        }
        mean /= Double(n * n)
        for index in density.indices { density[index] -= mean }
        // The first index is y. After the transposition it is x.
        transform.apply(.analysis, to: &density)
        transform.transpose(&density)
        transform.apply(.analysis, to: &density)
        let normal = 1 / Double(n * n)
        for u in 0..<n {
            let wx = Double.pi * Double(u) / (Double(n) * binWidth), scaleX = u == 0 ? 1.0 : 2.0
            for v in 0..<n {
                let index = u * n + v
                guard u + v > 0 else {
                    (potential[index], fieldX[index], fieldY[index]) = (0, 0, 0)
                    continue
                }
                let wy = Double.pi * Double(v) / (Double(n) * binHeight)
                let value = density[index] * normal * scaleX * (v == 0 ? 1.0 : 2.0) / (wx * wx + wy * wy)
                (potential[index], fieldX[index], fieldY[index]) = (value, value * wx, value * wy)
            }
        }
        transform.apply(.cosines, to: &potential)
        transform.apply(.sines, to: &fieldX)
        transform.apply(.cosines, to: &fieldY)
        transform.transpose(&potential)
        transform.transpose(&fieldX)
        transform.transpose(&fieldY)
        transform.apply(.cosines, to: &potential)
        transform.apply(.cosines, to: &fieldX)
        transform.apply(.sines, to: &fieldY)
    }

    /// Writes the force on each cell, which points to lower density.
    func force(count: Int, _ x: [Double], _ y: [Double], _ widths: [Double], _ heights: [Double], offset: Int = 0,
               _ forceX: inout [Double], _ forceY: inout [Double]) {
        let bin = binWidth * binHeight, n = side
        for index in offset..<(offset + count) {
            let box = bins.spread(x[index], y[index], widths[index], heights[index]), scale = box.scale * bin
            let columns = max(0, Int(box.x0))...max(0, min(n - 1, Int(box.x1))), lines = max(0, Int(box.y0))...max(0, min(n - 1, Int(box.y1)))
            var sumX = 0.0, sumY = 0.0
            for line in lines {
                let shareY = (min(box.y1, Double(line + 1)) - max(box.y0, Double(line))) * scale
                for column in columns {
                    let share = (min(box.x1, Double(column + 1)) - max(box.x0, Double(column))) * shareY
                    sumX += share * fieldX[line * n + column]
                    sumY += share * fieldY[line * n + column]
                }
            }
            forceX[index] = sumX
            forceY[index] = sumY
        }
    }

    /// The covered area beyond the target density.
    func overflow() -> Double {
        let area = binWidth * binHeight * target
        var sum = 0.0
        for index in movable.indices { sum += max(0, movable[index] + fixed[index] - area) }
        return sum
    }
}
