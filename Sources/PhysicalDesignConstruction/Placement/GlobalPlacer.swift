import Darwin
import PhysicalDesignModel

/// Spreads cells over the free area with the least smooth wirelength.
struct GlobalPlacer {
    /// Movable cells and fillers. The cells of a group are consecutive, and its fillers follow them.
    private struct Group {
        var cells: Range<Int>
        var objects: Range<Int>
        var field: DensityField
        var cellArea: Double
    }

    /// A state from which the cells can spread again.
    private struct Start {
        var x: [Double]
        var y: [Double]
        var multiplier: Double
        var step: Double
    }

    private let problem: PlacementProblem
    private let budget: ExecutionBudget
    private let area: Rect
    private var groups: [Group] = []
    /// The cell of the problem at each position, or -1 for a filler.
    private var sources: [Int] = []
    private var widths: [Double] = []
    private var heights: [Double] = []
    private var pinWeights: [Double] = []
    private var x: [Double] = []
    private var y: [Double] = []
    private var lengthX: SmoothWirelength
    private var lengthY: SmoothWirelength
    private var weights: [Double]
    private let bin: Double
    private var saved: Start?

    /// - Parameter target: The density that the cells may reach, from zero to one.
    init(_ problem: PlacementProblem, area: Rect, target: Double, weights: [Double], budget: ExecutionBudget) throws {
        self.problem = problem
        self.budget = budget
        self.area = area
        self.weights = weights
        let row = Double(problem.rowHeight), site = Double(problem.siteWidth)
        let total = problem.widths.reduce(0.0) { $0 + Double($1) * site * row }
        let average = total / Double(max(1, problem.widths.count))
        let ideal = Double(area.width) * Double(area.height) * target / max(average, 1)
        var side = 16
        // A bin holds between one and four average cells. Smaller bins only show the outlines of the cells.
        while Double(4 * side * side) <= ideal, side < 2048 { side *= 2 }
        let binWidth = Double(area.width) / Double(side), binHeight = Double(area.height) / Double(side)
        bin = (binWidth + binHeight) / 2

        var free = [[Double]](repeating: [Double](repeating: 0, count: side * side), count: problem.groupCount)
        for segment in problem.segments {
            let x0 = Double(segment.x0 - area.x0) / binWidth, x1 = x0 + Double(segment.count) * site / binWidth
            let y0 = Double(segment.y0 - area.y0) / binHeight, y1 = y0 + row / binHeight
            try budget.spend(Int(x1 - x0) + 1)
            for line in Int(y0)...min(side - 1, Int(y1)) {
                let shareY = min(y1, Double(line + 1)) - max(y0, Double(line))
                guard shareY > 0 else { continue }
                for column in Int(x0)...min(side - 1, Int(x1)) {
                    let shareX = min(x1, Double(column + 1)) - max(x0, Double(column))
                    if shareX > 0 { free[segment.group][line * side + column] += shareX * shareY * binWidth * binHeight }
                }
            }
        }

        var members = [[Int]](repeating: [], count: problem.groupCount)
        for (cell, group) in problem.groups.enumerated() { members[group].append(cell) }
        var positions = [Int](repeating: 0, count: problem.widths.count)
        // Low-discrepancy positions separate the cells without a random number.
        func spreadPoint(_ index: Int) -> (Double, Double) {
            let a = (Double(index) * 0.7548776662466927 + 0.5), b = (Double(index) * 0.5698402909980532 + 0.5)
            return (a - a.rounded(.down), b - b.rounded(.down))
        }
        for (number, cells) in members.enumerated() where !cells.isEmpty {
            let start = sources.count, freeArea = free[number].reduce(0, +)
            var center = (0.0, 0.0), cellArea = 0.0
            for line in 0..<side {
                for column in 0..<side {
                    center.0 += free[number][line * side + column] * (Double(column) + 0.5) * binWidth
                    center.1 += free[number][line * side + column] * (Double(line) + 0.5) * binHeight
                }
            }
            for cell in cells {
                let (a, b) = spreadPoint(cell)
                positions[cell] = sources.count
                sources.append(cell)
                widths.append(Double(problem.widths[cell]) * site)
                heights.append(row)
                cellArea += widths[widths.count - 1] * row
                x.append(Double(area.x0) + center.0 / freeArea + (a - 0.5) * 0.02 * Double(area.width))
                y.append(Double(area.y0) + center.1 / freeArea + (b - 0.5) * 0.02 * Double(area.height))
            }
            guard cellArea <= freeArea * target else {
                throw Refusal(.infeasible, code: "placement_density", subject: "parameters.density",
                              "The movable cells cover \(Int64(cellArea)) of \(Int64(freeArea)) square units.")
            }
            let end = sources.count
            let fillerWidth = max(widths[start..<end].reduce(0, +) / Double(end - start), site), fillerArea = fillerWidth * row
            let fillers = Int((freeArea * target - cellArea) / fillerArea)
            try budget.spend(fillers + side * side)
            // Fillers start with an even density in the free area.
            var bins = 0, sum = 0.0
            for index in 0..<fillers {
                let goal = (Double(index) + 0.5) / Double(fillers) * freeArea
                while bins < side * side - 1, sum + free[number][bins] < goal {
                    sum += free[number][bins]
                    bins += 1
                }
                let (a, b) = spreadPoint(index)
                sources.append(-1)
                widths.append(fillerWidth)
                heights.append(row)
                x.append(Double(area.x0) + (Double(bins % side) + a) * binWidth)
                y.append(Double(area.y0) + (Double(bins / side) + b) * binHeight)
            }
            groups.append(Group(cells: start..<end, objects: start..<sources.count,
                                field: DensityField(side: side, origin: (Double(area.x0), Double(area.y0)), width: Double(area.width),
                                                    height: Double(area.height), free: free[number], target: target), cellArea: cellArea))
        }

        let indices = problem.pinCells.map { $0 < 0 ? $0 : Int32(positions[Int($0)]) }
        var offsetX = [Double](repeating: 0, count: indices.count), offsetY = offsetX
        for pin in indices.indices {
            let cell = Int(problem.pinCells[pin])
            if cell < 0 {
                offsetX[pin] = Double(problem.pinX[pin]) / 2
                offsetY[pin] = Double(problem.pinY[pin]) / 2
            } else {
                // The rows alternate in orientation, so the height of a pin in its cell is not known yet.
                offsetX[pin] = Double(problem.pinX[pin]) / 2 - Double(problem.widths[cell]) * site / 2
            }
        }
        lengthX = SmoothWirelength(starts: problem.netStarts, cells: indices, offsets: offsetX)
        lengthY = SmoothWirelength(starts: problem.netStarts, cells: indices, offsets: offsetY)
        setWeights(weights)
        // The first positions spread around a center, which can lie closer to the edge than they reach.
        var startX = x, startY = y
        for group in groups { keepInside(&startX, &startY, group.cells) }
        (x, y) = (startX, startY)
    }

    /// Moves cells with the given centers into the area.
    private func keepInside(_ px: inout [Double], _ py: inout [Double], _ objects: Range<Int>) {
        for index in objects {
            let w = widths[index] / 2, h = heights[index] / 2
            px[index] = min(max(px[index], Double(area.x0) + w), Double(area.x1) - w)
            py[index] = min(max(py[index], Double(area.y0) + h), Double(area.y1) - h)
        }
    }

    /// Replaces the importance of each net for later placements.
    mutating func setWeights(_ weights: [Double]) {
        self.weights = weights
        var sums = [Double](repeating: 0, count: problem.widths.count)
        for (pin, cell) in problem.pinCells.enumerated() where cell >= 0 { sums[Int(cell)] += weights[Int(problem.pinNets[pin])] }
        pinWeights = sources.map { $0 < 0 ? 0 : sums[$0] }
    }

    /// Returns the lower left corner of each cell of the problem.
    ///
    /// The first call starts at the center of the free area. A later call starts from a state of the first
    /// one in which the wirelength still has weight.
    mutating func place() throws -> (x: [Double], y: [Double]) {
        let count = sources.count
        let totalArea = groups.reduce(0) { $0 + $1.cellArea }
        var gradientX = [Double](repeating: 0, count: count), gradientY = gradientX, forceX = gradientX, forceY = gradientX
        var wireX = gradientX, wireY = gradientX
        var smoothing = bin * 80, multiplier = 0.0, wirelength = 0.0, overflow = 1.0

        /// Computes the preconditioned gradient at a position.
        func evaluate(_ px: [Double], _ py: [Double]) throws {
            try budget.spend(count + problem.pinCells.count)
            for index in 0..<count { (wireX[index], wireY[index]) = (0, 0) }
            wirelength = lengthX.addGradient(at: px, weights: weights, smoothing: smoothing, to: &wireX)
                + lengthY.addGradient(at: py, weights: weights, smoothing: smoothing, to: &wireY)
            var beyond = 0.0
            for number in groups.indices {
                let objects = groups[number].objects, cells = groups[number].cells
                try budget.spend(groups[number].field.side * groups[number].field.side)
                groups[number].field.clear()
                groups[number].field.add(count: cells.count, px, py, widths, heights, offset: cells.lowerBound)
                beyond += groups[number].field.overflow()
                groups[number].field.add(count: objects.count - cells.count, px, py, widths, heights, offset: cells.upperBound)
                groups[number].field.solve()
                groups[number].field.force(count: objects.count, px, py, widths, heights, offset: objects.lowerBound, &forceX, &forceY)
            }
            overflow = beyond / totalArea
        }
        func combine() {
            for index in 0..<count {
                let scale = 1 / max(1, pinWeights[index] + multiplier * widths[index] * heights[index])
                gradientX[index] = (wireX[index] - multiplier * forceX[index]) * scale
                gradientY[index] = (wireY[index] - multiplier * forceY[index]) * scale
            }
        }

        var ux = saved?.x ?? x, uy = saved?.y ?? y, vx = ux, vy = uy
        try evaluate(vx, vy)
        smoothing = Self.smoothing(overflow, bin)
        try evaluate(vx, vy)
        var wireNorm = 0.0, forceNorm = 0.0
        for index in 0..<count {
            wireNorm += abs(wireX[index]) + abs(wireY[index])
            forceNorm += abs(forceX[index]) + abs(forceY[index])
        }
        /// The weight at which both forces were equal at the start.
        let balance = wireNorm / max(forceNorm, 1e-30)
        multiplier = saved?.multiplier ?? Self.initialRatio * balance
        combine()
        var steepest = 0.0
        for index in 0..<count { steepest = max(steepest, abs(gradientX[index]), abs(gradientY[index])) }
        var step = saved.map { $0.step / 10 } ?? 0.1 * bin / max(steepest, 1e-30), momentum = 1.0
        var lastLength = wirelength
        var nextUX = ux, nextUY = uy, nextVX = vx, nextVY = vy
        var iteration = 0, lowest = 1.0, lastProgress = 0
        while true {
            let next = (1 + (4 * momentum * momentum + 1).squareRoot()) / 2, push = (momentum - 1) / next
            let oldX = gradientX, oldY = gradientY
            for _ in 0..<10 {
                for index in 0..<count {
                    nextUX[index] = vx[index] - step * oldX[index]
                    nextUY[index] = vy[index] - step * oldY[index]
                }
                keepInside(&nextUX, &nextUY, 0..<count)
                for index in 0..<count {
                    nextVX[index] = nextUX[index] + push * (nextUX[index] - ux[index])
                    nextVY[index] = nextUY[index] + push * (nextUY[index] - uy[index])
                }
                keepInside(&nextVX, &nextVY, 0..<count)
                try evaluate(nextVX, nextVY)
                combine()
                var distance = 0.0, change = 0.0
                for index in 0..<count {
                    let dx = nextVX[index] - vx[index], dy = nextVY[index] - vy[index]
                    let gx = gradientX[index] - oldX[index], gy = gradientY[index] - oldY[index]
                    distance += dx * dx + dy * dy
                    change += gx * gx + gy * gy
                }
                let bound = change > 0 ? (distance / change).squareRoot() : step
                let accepted = bound >= 0.95 * step
                if accepted {
                    step = bound
                    break
                }
                step = bound
            }
            swap(&ux, &nextUX)
            swap(&uy, &nextUY)
            swap(&vx, &nextVX)
            swap(&vy, &nextVY)
            momentum = next
            iteration += 1
            // The density gains weight while the wirelength does not grow quickly.
            let growth = (wirelength - lastLength) / (Self.referenceGrowth * wirelength)
            multiplier *= min(1.05, max(1, pow(1.05, 1 - growth)))
            lastLength = wirelength
            if overflow < lowest * 0.99 { (lowest, lastProgress) = (overflow, iteration) }
            // Without spare area the outlines of the cells leave an overlap that no step removes. A cell can also
            // rest on an obstacle where the field has no direction. Legalization resolves both.
            let isDecided = lowest < 0.25 || multiplier >= Self.dominance * balance
            if overflow <= Self.finalOverflow || (isDecided && iteration - lastProgress >= 50) { break }
            if saved == nil, overflow <= Self.savedOverflow { saved = Start(x: ux, y: uy, multiplier: multiplier, step: step) }
            smoothing = Self.smoothing(overflow, bin)
            combine()
        }
        (x, y) = (ux, uy)
        var resultX = [Double](repeating: 0, count: problem.widths.count), resultY = resultX
        for index in 0..<count where sources[index] >= 0 {
            resultX[sources[index]] = ux[index] - Double(problem.widths[sources[index]] * problem.siteWidth) / 2
            resultY[sources[index]] = uy[index] - heights[index] / 2
        }
        return (resultX, resultY)
    }

    /// Widens the cells that the last call placed in congested tiles, with area of the fillers. Returns whether a cell became wider.
    mutating func widenCells(in map: CongestionMap) -> Bool {
        var isWider = false
        for group in groups {
            var added = [Double](repeating: 0, count: group.cells.count), sum = 0.0
            for (index, cell) in group.cells.enumerated() {
                let use = map.use(of: map.tiles.line(at: Int64(y[cell])) * map.tiles.columns + map.tiles.column(at: Int64(x[cell])))
                guard use > 1 else { continue }
                let width = Double(problem.widths[sources[cell]] * problem.siteWidth)
                added[index] = max(0, min(3 * width, widths[cell] * min(use, 2)) - widths[cell])
                sum += added[index]
            }
            let fillers = group.cells.upperBound..<group.objects.upperBound
            let spare = widths[fillers].reduce(0, +)
            guard sum > 0, spare > 0 else { continue }
            let scale = min(1, 0.5 * spare / sum)
            for (index, cell) in group.cells.enumerated() { widths[cell] += scale * added[index] }
            for filler in fillers { widths[filler] *= 1 - scale * sum / spare }
            isWider = true
        }
        return isWider
    }

    private static let savedOverflow = 0.5
    private static let initialRatio = 8e-5
    private static let referenceGrowth = 0.002
    private static let finalOverflow = 0.07
    /// The weight of the density, relative to equal forces at the start, from which more weight changes nothing.
    /// Placements that spread normally end below 1e6.
    private static let dominance = 1e7

    /// The smoothing shrinks with the remaining overlap, so that early steps see a wide view.
    private static func smoothing(_ overflow: Double, _ bin: Double) -> Double {
        let clamped = min(1, max(0.1, overflow))
        return 8 * bin * pow(10, (clamped - 0.1) * 20 / 9 - 1)
    }
}
