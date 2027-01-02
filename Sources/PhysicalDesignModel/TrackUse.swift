/// The length of the free tracks that signal wires use in square tiles, against the part that they can use.
///
/// Only the parts of wires in the direction of their layer count. A wire uses the nearest track, and with a rule every track
/// within half the sum of its width and spacing. A shield counts like a wire. Use of wires on tracks never exceeds the free length.
public struct TrackUse: Sendable {
    public struct Layer: Sendable {
        public let name: String
        public let tracks: FreeTracks
        /// The free track length of each tile, and the part of it that the nets can use.
        public let free: [Int64]
        public let limits: [Int64]
        /// Whether the limit lies below the free tracks.
        public let isLimited: Bool
    }

    public let tiles: TileGrid
    public let layers: [Layer]
    /// The used length by layer and tile.
    public private(set) var use: [[Int64]]

    /// Counts the wires of all signal nets.
    public init(_ state: PhysicalState, capacity: RoutingCapacity, rules: ProcessRules, budget: ExecutionBudget) throws {
        let tiles = TileGrid(area: state.die, side: capacity.tile)
        self.tiles = tiles
        layers = try capacity.layers.map { entry in
            guard let layer = rules.layer(entry.layer), let direction = layer.direction else {
                throw Refusal.input("unknown_layer", field: "parameters.layers", "\(entry.layer) is no routing layer with a direction.",
                                    correction: "Name routing layers of the technology source.")
            }
            let tracks = try FreeTracks(state, layer: layer, isHorizontal: direction == .horizontal, rules: rules, budget: budget), free = tracks.lengths(in: tiles)
            return Layer(name: layer.name, tracks: tracks, free: free, limits: free.map { Self.part(entry.capacityPPM, of: $0) }, isLimited: entry.capacityPPM < 1_000_000)
        }
        use = layers.map { _ in Array(repeating: 0, count: tiles.count) }
        let rules = Dictionary(state.wireRules.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for net in state.nets {
            try budget.spend(net.wires.count + 1)
            let rule = net.rule.flatMap { rules[$0] }
            for wire in net.wires { add(wire, rule, by: 1) { _, _ in } }
        }
        for net in state.supplyNets {
            for shield in net.shields {
                try budget.spend(shield.shapes.count + 1)
                for shape in shield.shapes { add(shield: shape, by: 1) { _, _ in } }
            }
        }
    }

    private static func part(_ capacity: Int64, of length: Int64) -> Int64 {
        let product = length.multipliedFullWidth(by: capacity)
        return Int64((1_000_000 as Int64).dividingFullWidth(product).quotient)
    }

    /// Adds or removes a wire and calls `body` with each layer and tile whose use changes.
    ///
    /// - Parameter rule: The rule of the net of the wire.
    public mutating func add(_ wire: PhysicalState.Wire, _ rule: WireRule?, by change: Int64, _ body: (_ layer: Int, _ tile: Int) -> Void) {
        guard let run = run(of: wire, rule) else { return }
        add(run, by: change, body)
    }

    /// Adds or removes a shape of a shield and calls `body` with each layer and tile whose use changes.
    public mutating func add(shield: LayerRect, by change: Int64, _ body: (_ layer: Int, _ tile: Int) -> Void) {
        guard let run = run(of: shield) else { return }
        add(run, by: change, body)
    }

    private mutating func add(_ run: Run, by change: Int64, _ body: (_ layer: Int, _ tile: Int) -> Void) {
        let index = run.layer
        var changes: [(tile: Int, length: Int64)] = []
        forEachTile(of: run) { changes.append(($0, $1)) }
        for (tile, length) in changes {
            use[index][tile] += change * length
            body(index, tile)
        }
    }

    /// Metal along the direction of a layer.
    private struct Run {
        let layer: Int
        let across: Int64
        let low: Int64
        let high: Int64
        let reach: Int64
    }

    private func run(of wire: PhysicalState.Wire, _ rule: WireRule?) -> Run? {
        guard let index = layers.firstIndex(where: { $0.name == wire.layer }) else { return nil }
        let isHorizontal = layers[index].tracks.isHorizontal
        guard isHorizontal ? wire.from.y == wire.to.y : wire.from.x == wire.to.x else { return nil }
        let ends = isHorizontal ? (wire.from.x, wire.to.x) : (wire.from.y, wire.to.y)
        return Run(layer: index, across: isHorizontal ? wire.from.y : wire.from.x, low: min(ends.0, ends.1), high: max(ends.0, ends.1),
                   reach: rule?.values(of: wire).map { ($0.width + $0.spacing) / 2 } ?? 0)
    }

    private func run(of shield: LayerRect) -> Run? {
        guard let index = layers.firstIndex(where: { $0.name == shield.layer }) else { return nil }
        let isHorizontal = layers[index].tracks.isHorizontal, rect = shield.rect, center = rect.center
        return Run(layer: index, across: isHorizontal ? center.y : center.x, low: isHorizontal ? rect.x0 : rect.y0, high: isHorizontal ? rect.x1 : rect.y1, reach: 0)
    }

    /// Calls `body` with each tile in which a run uses a track.
    private func forEachTile(of run: Run, _ body: (Int, Int64) -> Void) {
        let tracks = layers[run.layer].tracks
        tracks.forEachFreePart(near: run.across, reach: run.reach, from: run.low, to: run.high) { track, from, to in
            tracks.forEachTile(of: (from, to), near: tracks.tracks[track], in: tiles, body)
        }
    }

    /// Returns the tiles beyond their limit in which a wire uses a track.
    ///
    /// - Parameter rule: The rule of the net of the wire.
    public func excess(under wire: PhysicalState.Wire, _ rule: WireRule?) -> [Int] { run(of: wire, rule).map(excess) ?? [] }

    /// Returns the tiles beyond their limit in which a shape of a shield uses a track.
    public func excess(underShield shield: LayerRect) -> [Int] { run(of: shield).map(excess) ?? [] }

    private func excess(under run: Run) -> [Int] {
        guard layers[run.layer].isLimited else { return [] }
        var found: [Int] = []
        forEachTile(of: run) { tile, _ in if use[run.layer][tile] > layers[run.layer].limits[tile], found.last != tile { found.append(tile) } }
        return found
    }

    public func rect(ofTile tile: Int) -> Rect { tiles.rect(column: tile % tiles.columns, line: tile / tiles.columns) }

    /// The largest used part of the free tracks of a tile, in parts per million.
    public func largestUsePPM(_ layer: Int) -> Int64 {
        var largest = 0.0
        for (used, free) in zip(use[layer], layers[layer].free) where used > 0 { largest = max(largest, Double(used) * 1e6 / Double(free)) }
        return Int64(largest.rounded(.up))
    }

    /// The number of tiles with free tracks that are at their limit.
    public func fullTileCount(_ layer: Int) -> Int {
        use[layer].indices.filter { layers[layer].free[$0] > 0 && use[layer][$0] >= layers[layer].limits[$0] }.count
    }
}
