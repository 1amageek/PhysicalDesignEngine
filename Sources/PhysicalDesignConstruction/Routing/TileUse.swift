import PhysicalDesignModel

/// The track length that signal nets use in square tiles, against the length that they can use.
///
/// Only the parts of wires in the direction of their layer count, so the use cannot exceed the tracks.
struct TileUse {
    struct Layer {
        let process: Int
        let isHorizontal: Bool
        /// The free track length and the part of it that the nets can use.
        let free: [Int64]
        let limits: [Int64]
        /// The tile column of each position and the tile line of each track, or the reverse on a vertical layer.
        let tileOfPosition: [Int32]
        let tileOfTrack: [Int32]
    }

    let tiles: TileGrid
    let layers: [Layer]
    private(set) var use: [[Int64]]
    /// The price of a unit of wire beyond its length, in parts of `rateUnit`. It rises when a tile fills, so wires leave before the tracks end.
    private var rates: [[Int32]]
    private static let rateUnit: Int64 = 256
    /// Whether a layer has a limit below its free tracks.
    let isLimited: [Bool]

    init(state: PhysicalState, graph: TrackGraph, parameters: RoutingParameters, rules: ProcessRules, budget: ExecutionBudget) throws {
        let tiles = TileGrid(area: state.die, side: parameters.tile)
        self.tiles = tiles
        layers = try zip(graph.layers, parameters.layers).map { layer, entry in
            let free = try CongestionMap.freeTrackLength(state, layer: rules.layers[layer.process], isHorizontal: layer.isHorizontal, tiles: tiles,
                                                         rules: rules, budget: budget)
            func tile(_ value: Int64, _ isColumn: Bool) -> Int32 { Int32(isColumn ? tiles.column(at: value) : tiles.line(at: value)) }
            return Layer(process: layer.process, isHorizontal: layer.isHorizontal, free: free,
                         limits: free.map { Self.part(entry.capacityPPM, of: $0) },
                         tileOfPosition: layer.positions.map { tile($0, layer.isHorizontal) }, tileOfTrack: layer.tracks.map { tile($0, !layer.isHorizontal) })
        }
        isLimited = parameters.layers.map { $0.capacityPPM < 1_000_000 }
        use = layers.map { _ in Array(repeating: 0, count: tiles.count) }
        rates = use.map { $0.map { _ in 0 } }
        for index in layers.indices { for tile in rates[index].indices { rates[index][tile] = rate(index, tile) } }
        for net in state.nets { for wire in net.wires { add(wire, rules: rules, by: 1) } }
    }

    private static func part(_ capacity: Int64, of length: Int64) -> Int64 {
        let product = length.multipliedFullWidth(by: capacity)
        return Int64((1_000_000 as Int64).dividingFullWidth(product).quotient)
    }

    mutating func add(_ wire: PhysicalState.Wire, rules: ProcessRules, by change: Int64) {
        guard let process = rules.layerIndex(wire.layer), let index = layers.firstIndex(where: { $0.process == process }) else { return }
        forEachTile(of: wire, on: index) { tile, length in
            use[index][tile] += change * length
            rates[index][tile] = rate(index, tile)
        }
    }

    /// Calls `body` with each tile that a wire runs through in the direction of its layer.
    private func forEachTile(of wire: PhysicalState.Wire, on index: Int, _ body: (Int, Int64) -> Void) {
        let isHorizontal = layers[index].isHorizontal
        guard isHorizontal ? wire.from.y == wire.to.y : wire.from.x == wire.to.x else { return }
        let low = isHorizontal ? min(wire.from.x, wire.to.x) : min(wire.from.y, wire.to.y)
        let high = isHorizontal ? max(wire.from.x, wire.to.x) : max(wire.from.y, wire.to.y)
        let across = isHorizontal ? tiles.line(at: wire.from.y) : tiles.column(at: wire.from.x)
        for cell in (isHorizontal ? tiles.column(at: low) : tiles.line(at: low))...(isHorizontal ? tiles.column(at: high) : tiles.line(at: high)) {
            let rect = isHorizontal ? tiles.rect(column: cell, line: across) : tiles.rect(column: across, line: cell)
            let length = min(high, isHorizontal ? rect.x1 : rect.y1) - max(low, isHorizontal ? rect.x0 : rect.y0)
            if length > 0 { body(isHorizontal ? across * tiles.columns + cell : cell * tiles.columns + across, length) }
        }
    }

    /// Returns the price of a wire from the center of a tile to that of the next one.
    func price(_ index: Int, from first: Int, to second: Int) -> Int64 {
        tiles.side + tiles.side * Int64(rates[index][first] + rates[index][second]) / (2 * Self.rateUnit)
    }

    /// Returns what a wire on an edge of a track costs beyond its length because of the use of its tile.
    func crowding(_ index: Int, track: Int, position: Int, length: Int64) -> Int64 {
        let rate = rates[index][tile(index, track: track, position: position)]
        return rate == 0 ? 0 : length * Int64(rate) / Self.rateUnit
    }

    private func tile(_ index: Int, track: Int, position: Int) -> Int {
        let layer = layers[index], along = Int(layer.tileOfPosition[position]), across = Int(layer.tileOfTrack[track])
        return layer.isHorizontal ? across * tiles.columns + along : along * tiles.columns + across
    }

    /// The part of the limit of a tile from which wires in it cost more.
    private static let crowdedPercent: Int64 = 60

    /// Returns the extra price of a length in a tile. It doubles the length at the limit and rises steeply beyond it.
    private func rate(_ index: Int, _ tile: Int) -> Int32 {
        let limit = layers[index].limits[tile], used = use[index][tile] * 100, start = limit * Self.crowdedPercent
        let largest = 64 * Self.rateUnit
        guard limit > 0 else { return Int32(largest) }
        guard used > start else { return 0 }
        let filling = (min(used, 100 * limit) - start) * Self.rateUnit / ((100 - Self.crowdedPercent) * limit)
        return Int32(min(largest, filling + max(0, used - 100 * limit) * 64 * Self.rateUnit / (100 * limit)))
    }

    /// Returns whether another wire on an edge of a track would exceed the limit of its tile.
    func isFull(_ index: Int, track: Int, position: Int) -> Bool {
        guard isLimited[index] else { return false }
        let tile = tile(index, track: track, position: position)
        return use[index][tile] >= layers[index].limits[tile]
    }

    /// Returns the tiles beyond their limit that a wire runs through.
    func excess(under wire: PhysicalState.Wire, rules: ProcessRules) -> [Rect] {
        guard let process = rules.layerIndex(wire.layer), let index = layers.firstIndex(where: { $0.process == process }), isLimited[index] else { return [] }
        var found: [Rect] = []
        forEachTile(of: wire, on: index) { tile, _ in
            if use[index][tile] > layers[index].limits[tile] { found.append(tiles.rect(column: tile % tiles.columns, line: tile / tiles.columns)) }
        }
        return found
    }

    /// Returns the tiles without room for another wire across them, for each layer.
    func fullTiles(_ index: Int) -> [Rect] {
        use[index].indices.filter { layers[index].free[$0] > 0 && use[index][$0] >= layers[index].limits[$0] }
            .map { tiles.rect(column: $0 % tiles.columns, line: $0 / tiles.columns) }
    }

    func measurements(rules: ProcessRules) -> [Measurement] {
        layers.indices.flatMap { index in
            let name = rules.layers[layers[index].process].name
            var largest = 0.0
            for (used, free) in zip(use[index], layers[index].free) where used > 0 { largest = max(largest, Double(used) * 1e6 / Double(max(free, 1))) }
            return [Measurement(name: "trackUse", subject: name, unit: "ppm", value: Int64(largest.rounded(.up))),
                    Measurement(name: "fullTiles", subject: name, unit: "count", value: Int64(fullTiles(index).count))]
        }
    }
}
