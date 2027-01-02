import PhysicalDesignModel

/// All conducting shapes with their owners, in square bins for each process layer.
///
/// The store decides whether metal can stand somewhere. The marks of `TrackOccupancy` only make that
/// decision fast enough for a search.
struct MetalStore {
    struct Shape {
        var rect: Rect
        /// The net of the shape, or `noNet` for an obstruction.
        var net: Int32
        /// The width that spacing rules assume.
        var width: Int64
        /// A distance that replaces the rules of the layer.
        var statedSpacing: Int64?
        /// The distance to all other nets that the rule of the net demands beyond the rules of the layer.
        var clearance: Int64 = 0
        /// The instance that contributes the shape, or -1.
        var instance: Int32
        /// Whether the shape stays during the operation.
        var isFixed = false
        /// The index of the supply net that a shape of the grid belongs to, or -1.
        var supply: Int32 = -1
    }

    static let noNet: Int32 = -1

    private let shift: Int64 = 11
    private let origin: Point
    private let columns: Int
    private let lines: Int
    private let layers: [ProcessRules.Layer]
    private var bins: [[[Int32]]]
    private(set) var shapes: [Shape] = []
    private var free: [Int32] = []
    private var statedReach: [Int64]

    init(area: Rect, rules: ProcessRules, layers used: Set<Int>) {
        origin = Point(area.x0, area.y0)
        columns = Int(area.width >> shift) + 1
        lines = Int(area.height >> shift) + 1
        layers = rules.layers
        let count = columns * lines
        bins = rules.layers.indices.map { used.contains($0) ? Array(repeating: [], count: count) : [] }
        statedReach = Array(repeating: 0, count: rules.layers.count)
    }

    func holds(_ layer: Int) -> Bool { !bins[layer].isEmpty }

    private func range(_ low: Int64, _ high: Int64, _ start: Int64, _ count: Int) -> ClosedRange<Int> {
        let first = min(count - 1, max(0, Int((low - start) >> shift)))
        return first...min(count - 1, max(first, Int((high - start) >> shift)))
    }

    /// Adds a shape and returns its number.
    @discardableResult
    mutating func insert(_ shape: Shape, on layer: Int) -> Int32 {
        let number: Int32
        if let last = free.popLast() {
            number = last
            shapes[Int(last)] = shape
        } else {
            number = Int32(shapes.count)
            shapes.append(shape)
        }
        statedReach[layer] = max(statedReach[layer], shape.statedSpacing ?? 0, shape.clearance)
        for line in range(shape.rect.y0, shape.rect.y1, origin.y, lines) {
            for column in range(shape.rect.x0, shape.rect.x1, origin.x, columns) { bins[layer][line * columns + column].append(number) }
        }
        return number
    }

    /// Removes a shape that `insert` returned the number of.
    mutating func remove(_ number: Int32, from layer: Int) {
        let rect = shapes[Int(number)].rect
        for line in range(rect.y0, rect.y1, origin.y, lines) {
            for column in range(rect.x0, rect.x1, origin.x, columns) {
                let bin = line * columns + column
                guard let place = bins[layer][bin].firstIndex(of: number) else { continue }
                bins[layer][bin].swapAt(place, bins[layer][bin].count - 1)
                bins[layer][bin].removeLast()
            }
        }
        free.append(number)
    }

    /// Returns the distance that two shapes of different nets need.
    static func spacing(_ first: Shape, _ second: Shape, on layer: ProcessRules.Layer) -> Int64 {
        let clearance = max(first.clearance, second.clearance)
        if first.statedSpacing != nil || second.statedSpacing != nil { return max(first.statedSpacing ?? 0, second.statedSpacing ?? 0, clearance) }
        let shared = max(min(first.rect.x1, second.rect.x1) - max(first.rect.x0, second.rect.x0),
                         min(first.rect.y1, second.rect.y1) - max(first.rect.y0, second.rect.y0), 0)
        return max(1, clearance, layer.spacing(width: max(first.width, second.width), parallelRunLength: shared))
    }

    /// Calls `body` with each shape of another net that is too close to `shape`, until it returns `false`.
    func forEachConflict(of shape: Shape, on layer: Int, _ body: (Shape) -> Bool) {
        guard holds(layer) else { return }
        let rules = layers[layer], reach = max(largestSpacing(on: layer), shape.clearance)
        let region = shape.rect.expanded(x: reach, y: reach)
        let columnRange = range(region.x0, region.x1, origin.x, columns), lineRange = range(region.y0, region.y1, origin.y, lines)
        for line in lineRange {
            for column in columnRange {
                for number in bins[layer][line * columns + column] {
                    let other = shapes[Int(number)]
                    guard other.net != shape.net || other.net == Self.noNet, other.rect.touches(region) else { continue }
                    // A pair is visited in the bin that holds the corner of its common region.
                    let x = max(other.rect.x0, region.x0), y = max(other.rect.y0, region.y0)
                    guard range(x, x, origin.x, columns).lowerBound == column, range(y, y, origin.y, lines).lowerBound == line else { continue }
                    let gap = shape.rect.gap(to: other.rect), needed = Self.spacing(shape, other, on: rules)
                    if gap.x * gap.x + gap.y * gap.y < needed * needed, !body(other) { return }
                }
            }
        }
    }

    /// The largest distance that any shape on a layer needs.
    func largestSpacing(on layer: Int) -> Int64 { max(layers[layer].maximumSpacing, statedReach[layer], 1) }

    /// Returns the distinct cuts closer than `distance` to a cut, without the cut itself.
    func cuts(near rect: Rect, within distance: Int64, on layer: Int) -> [Shape] {
        guard holds(layer) else { return [] }
        var found: [Shape] = [], seen: Set<Rect> = [rect]
        for number in shapes(touching: rect.expanded(x: distance, y: distance), on: layer) {
            let other = shapes[Int(number)], gap = rect.gap(to: other.rect)
            if gap.x * gap.x + gap.y * gap.y < distance * distance, seen.insert(other.rect).inserted { found.append(other) }
        }
        return found
    }

    func isFree(_ shape: Shape, on layer: Int) -> Bool {
        var isFree = true
        forEachConflict(of: shape, on: layer) { _ in isFree = false; return false }
        return isFree
    }

    /// Returns whether a shape keeps its distance to all metal that no net can move.
    func isFreeOfFixedMetal(_ shape: Shape, on layer: Int) -> Bool {
        var isFree = true
        forEachConflict(of: shape, on: layer) { other in
            isFree = !other.isFixed
            return isFree
        }
        return isFree
    }

    /// Returns the numbers of the shapes that touch a region, in ascending order.
    func shapes(touching region: Rect, on layer: Int) -> [Int32] {
        guard holds(layer) else { return [] }
        var found: Set<Int32> = []
        for line in range(region.y0, region.y1, origin.y, lines) {
            for column in range(region.x0, region.x1, origin.x, columns) {
                for number in bins[layer][line * columns + column] where shapes[Int(number)].rect.touches(region) { found.insert(number) }
            }
        }
        return found.sorted()
    }
}
