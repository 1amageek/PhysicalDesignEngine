/// The parts of the tracks of one layer that fixed metal leaves to signal wires.
///
/// A track is free where the center of a wire with the width of the layer keeps its distance to supply metal,
/// blockages and the metal of macros. Overlapping obstacles count once. A shield is no obstacle, because it goes with its net.
public struct FreeTracks: Sendable {
    public let isHorizontal: Bool
    /// The coordinates of the tracks on which a wire stays inside the die, in ascending order.
    public let tracks: [Int64]
    /// The free intervals of track `n` are `starts[n]..<starts[n + 1]`.
    private let starts: [Int]
    private let intervals: [(low: Int64, high: Int64)]

    private struct Obstacle {
        let across: (low: Int64, high: Int64)
        let along: (low: Int64, high: Int64)
    }

    /// - Complexity: O(*m* log *m*) in the number of pairs of a track and an obstacle on it.
    public init(_ state: PhysicalState, layer: ProcessRules.Layer, isHorizontal: Bool, rules: ProcessRules, budget: ExecutionBudget) throws {
        self.isHorizontal = isHorizontal
        let die = state.die, half = layer.width / 2, rest = layer.width - half
        let across = isHorizontal ? (die.y0, die.y1) : (die.x0, die.x1), along = isHorizontal ? (die.x0, die.x1) : (die.y0, die.y1)
        var found: Set<Int64> = []
        for tracks in state.tracks where tracks.layer == layer.name && (tracks.axis == .y) == isHorizontal {
            try budget.spend(Int(tracks.count))
            for index in 0..<tracks.count {
                let at = tracks.start + index * tracks.step
                if at - half >= across.0, at + rest <= across.1 { found.insert(at) }
            }
        }
        let tracks = found.sorted()
        self.tracks = tracks
        var blocked = Array(repeating: [(low: Int64, high: Int64)](), count: tracks.count)
        for obstacle in try Self.obstacles(state, layer, isHorizontal, rules, budget) {
            // A track on the edge of the grown obstacle keeps the distance.
            let first = tracks.firstIndex(atLeast: obstacle.across.low + 1), end = tracks.firstIndex(atLeast: obstacle.across.high)
            try budget.spend(max(0, end - first) + 1)
            guard first < end else { continue }
            for track in first..<end { blocked[track].append(obstacle.along) }
        }
        var starts = [0], intervals: [(low: Int64, high: Int64)] = []
        for track in tracks.indices {
            blocked[track].sort { $0 < $1 }
            var from = along.0
            for part in blocked[track] {
                if part.low > from { intervals.append((from, min(part.low, along.1))) }
                from = max(from, part.high)
                if from >= along.1 { break }
            }
            if from < along.1 { intervals.append((from, along.1)) }
            starts.append(intervals.count)
        }
        (self.starts, self.intervals) = (starts, intervals)
    }

    /// Returns the obstacles on a layer, grown by the distance that the center of a wire keeps.
    private static func obstacles(_ state: PhysicalState, _ layer: ProcessRules.Layer, _ isHorizontal: Bool, _ rules: ProcessRules,
                                  _ budget: ExecutionBudget) throws -> [Obstacle] {
        var found: [Obstacle] = []
        func add(_ rect: Rect, _ condition: ProcessRules.Master.SpacingCondition? = nil) {
            var width = max(rect.shortSide, layer.width), spacing: Int64?
            switch condition {
            case .minimumSpacing(let value): spacing = value
            case .effectiveWidth(let value): width = max(value, layer.width)
            case nil: break
            }
            let margin = layer.width / 2 + (spacing ?? layer.spacing(width: width, parallelRunLength: rect.longSide)), grown = rect.expanded(x: margin, y: margin)
            found.append(isHorizontal ? Obstacle(across: (grown.y0, grown.y1), along: (grown.x0, grown.x1)) : Obstacle(across: (grown.x0, grown.x1), along: (grown.y0, grown.y1)))
        }
        let definitions = rules.vias.merging(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for net in state.supplyNets {
            try budget.spend(net.shapes.count + net.vias.count)
            for shape in net.shapes where shape.layer == layer.name { add(shape.rect) }
            for via in net.vias {
                guard let definition = definitions[via.definition] else { continue }
                for pad in [definition.lower, definition.upper] where pad.layer == layer.name { add(pad.rect.offset(by: via.at)) }
            }
        }
        for blockage in state.blockages where blockage.layer == layer.name { add(blockage.rect) }
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master], master.kind == .block else { continue }
            try budget.spend(master.obstructions.count + 1)
            for pin in master.pins { for shape in pin.shapes where shape.layer == layer.name { add(master.place(shape.rect, at: pose)) } }
            for obstruction in master.obstructions where obstruction.shape.layer == layer.name {
                add(master.place(obstruction.shape.rect, at: pose), obstruction.condition)
            }
        }
        return found
    }

    /// Calls `body` with each free part of a range on the track nearest to a coordinate and on the others closer than `reach`.
    ///
    /// The lower of two equally near tracks counts as the nearest.
    public func forEachFreePart(near across: Int64, reach: Int64, from low: Int64, to high: Int64, _ body: (_ track: Int, _ low: Int64, _ high: Int64) -> Void) {
        guard !tracks.isEmpty, low < high else { return }
        var track = min(tracks.count - 1, tracks.firstIndex(atLeast: across))
        if track > 0, across - tracks[track - 1] <= abs(tracks[track] - across) { track -= 1 }
        var lowest = track, highest = track
        while lowest > 0, across - tracks[lowest - 1] < reach { lowest -= 1 }
        while highest + 1 < tracks.count, tracks[highest + 1] - across < reach { highest += 1 }
        for track in lowest...highest { forEachFreePart(of: track, from: low, to: high, body) }
    }

    private func forEachFreePart(of track: Int, from low: Int64, to high: Int64, _ body: (_ track: Int, _ low: Int64, _ high: Int64) -> Void) {
        var first = starts[track], end = starts[track + 1]
        while first < end {
            let middle = (first + end) / 2
            if intervals[middle].high <= low { first = middle + 1 } else { end = middle }
        }
        while first < starts[track + 1], intervals[first].low < high {
            body(track, max(low, intervals[first].low), min(high, intervals[first].high))
            first += 1
        }
    }

    /// Returns the free length in each tile.
    public func lengths(in tiles: TileGrid) -> [Int64] {
        var sums = [Int64](repeating: 0, count: tiles.count)
        for track in tracks.indices {
            for interval in intervals[starts[track]..<starts[track + 1]] {
                forEachTile(of: interval, near: tracks[track], in: tiles) { sums[$0] += $1 }
            }
        }
        return sums
    }

    /// Calls `body` with each tile that a part of a track runs through, and the length there.
    func forEachTile(of part: (low: Int64, high: Int64), near across: Int64, in tiles: TileGrid, _ body: (_ tile: Int, _ length: Int64) -> Void) {
        let line = isHorizontal ? tiles.line(at: across) : tiles.column(at: across)
        for cell in (isHorizontal ? tiles.column(at: part.low) : tiles.line(at: part.low))...(isHorizontal ? tiles.column(at: part.high) : tiles.line(at: part.high)) {
            let rect = isHorizontal ? tiles.rect(column: cell, line: line) : tiles.rect(column: line, line: cell)
            let length = min(part.high, isHorizontal ? rect.x1 : rect.y1) - max(part.low, isHorizontal ? rect.x0 : rect.y0)
            if length > 0 { body(isHorizontal ? line * tiles.columns + cell : cell * tiles.columns + line, length) }
        }
    }
}
