/// The length of the free tracks that signal wires use in square tiles, against the part that they can use.
///
/// Only the parts of wires in the direction of their layer count. Use of wires on tracks never exceeds the free length.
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
        for net in state.nets {
            try budget.spend(net.wires.count + 1)
            for wire in net.wires { add(wire, by: 1) { _, _ in } }
        }
    }

    private static func part(_ capacity: Int64, of length: Int64) -> Int64 {
        let product = length.multipliedFullWidth(by: capacity)
        return Int64((1_000_000 as Int64).dividingFullWidth(product).quotient)
    }

    /// Adds or removes a wire and calls `body` with each layer and tile whose use changes.
    public mutating func add(_ wire: PhysicalState.Wire, by change: Int64, _ body: (_ layer: Int, _ tile: Int) -> Void) {
        guard let index = layers.firstIndex(where: { $0.name == wire.layer }) else { return }
        var changes: [(tile: Int, length: Int64)] = []
        forEachTile(of: wire, on: index) { changes.append(($0, $1)) }
        for (tile, length) in changes {
            use[index][tile] += change * length
            body(index, tile)
        }
    }

    /// Calls `body` with each tile in which a wire uses a track.
    private func forEachTile(of wire: PhysicalState.Wire, on index: Int, _ body: (Int, Int64) -> Void) {
        let tracks = layers[index].tracks, isHorizontal = tracks.isHorizontal
        guard isHorizontal ? wire.from.y == wire.to.y : wire.from.x == wire.to.x else { return }
        let low = isHorizontal ? min(wire.from.x, wire.to.x) : min(wire.from.y, wire.to.y)
        let high = isHorizontal ? max(wire.from.x, wire.to.x) : max(wire.from.y, wire.to.y)
        tracks.forEachFreePart(near: isHorizontal ? wire.from.y : wire.from.x, from: low, to: high) { track, from, to in
            tracks.forEachTile(of: (from, to), near: tracks.tracks[track], in: tiles, body)
        }
    }

    /// Returns the tiles beyond their limit in which a wire uses a track.
    public func excess(under wire: PhysicalState.Wire) -> [Int] {
        guard let index = layers.firstIndex(where: { $0.name == wire.layer }), layers[index].isLimited else { return [] }
        var found: [Int] = []
        forEachTile(of: wire, on: index) { tile, _ in if use[index][tile] > layers[index].limits[tile], found.last != tile { found.append(tile) } }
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
