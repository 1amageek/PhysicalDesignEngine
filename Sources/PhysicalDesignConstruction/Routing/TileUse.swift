import PhysicalDesignModel

/// The prices that follow from the use of the tracks in each tile.
struct TileUse {
    private struct Layer {
        /// The coordinates of the tracks and of the positions along them.
        let tracks: [Int64]
        let positions: [Int64]
        /// The tile column of each position and the tile line of each track, or the reverse on a vertical layer.
        let tileOfPosition: [Int32]
        let tileOfTrack: [Int32]
    }

    private(set) var track: TrackUse
    private let layers: [Layer]
    /// The price of a unit of wire beyond its length, in parts of `rateUnit`. It rises when a tile fills, so wires leave before the tracks end.
    private var rates: [[Int32]]
    private static let rateUnit: Int64 = 256

    init(state: PhysicalState, graph: TrackGraph, parameters: RoutingParameters, rules: ProcessRules, budget: ExecutionBudget) throws {
        let track = try TrackUse(state, capacity: parameters.capacity, rules: rules, budget: budget), tiles = track.tiles
        self.track = track
        layers = graph.layers.map { layer in
            func tile(_ value: Int64, _ isColumn: Bool) -> Int32 { Int32(isColumn ? tiles.column(at: value) : tiles.line(at: value)) }
            return Layer(tracks: layer.tracks, positions: layer.positions, tileOfPosition: layer.positions.map { tile($0, layer.isHorizontal) },
                         tileOfTrack: layer.tracks.map { tile($0, !layer.isHorizontal) })
        }
        rates = track.layers.indices.map { layer in (0..<tiles.count).map { Self.rate(track, layer, $0) } }
    }

    var tiles: TileGrid { track.tiles }
    var layerCount: Int { layers.count }
    func isHorizontal(_ index: Int) -> Bool { track.layers[index].tracks.isHorizontal }

    /// Adds or removes the wires and the shield of a net.
    mutating func add(_ metal: NetMetal, _ rule: WireRule?, by change: Int64) {
        var changed: [(Int, Int)] = []
        for wire in metal.wires { track.add(wire, rule, by: change) { changed.append(($0, $1)) } }
        for shape in metal.shield { track.add(shield: shape, by: change) { changed.append(($0, $1)) } }
        for (layer, tile) in changed { rates[layer][tile] = Self.rate(track, layer, tile) }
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
        let along = Int(layers[index].tileOfPosition[position]), across = Int(layers[index].tileOfTrack[track])
        return isHorizontal(index) ? across * tiles.columns + along : along * tiles.columns + across
    }

    /// The part of the limit of a tile from which wires in it cost more.
    private static let crowdedPercent: Int64 = 60

    /// Returns the extra price of a length in a tile. It doubles the length at the limit and rises steeply beyond it.
    private static func rate(_ track: TrackUse, _ index: Int, _ tile: Int) -> Int32 {
        let limit = track.layers[index].limits[tile], used = track.use[index][tile] * 100, start = limit * crowdedPercent
        let largest = 64 * rateUnit
        guard limit > 0 else { return Int32(largest) }
        guard used > start else { return 0 }
        let filling = (min(used, 100 * limit) - start) * rateUnit / ((100 - crowdedPercent) * limit)
        return Int32(min(largest, filling + max(0, used - 100 * limit) * 64 * rateUnit / (100 * limit)))
    }

    /// Returns whether another wire on an edge of a track would exceed the limit of its tile.
    func isFull(_ index: Int, track number: Int, position: Int) -> Bool {
        guard track.layers[index].isLimited else { return false }
        let tile = tile(index, track: number, position: position)
        guard track.use[index][tile] >= track.layers[index].limits[tile] else { return false }
        // A wire next to the pin of a macro uses no free track.
        let layer = layers[index]
        var usesTrack = false
        track.layers[index].tracks.forEachFreePart(near: layer.tracks[number], reach: 0, from: layer.positions[position], to: layer.positions[position + 1]) { _, _, _ in usesTrack = true }
        return usesTrack
    }

    /// Returns the tiles beyond their limit in which a wire uses a track.
    func excess(under wire: PhysicalState.Wire, _ rule: WireRule?) -> [Rect] { track.excess(under: wire, rule).map(track.rect(ofTile:)) }

    func excess(underShield shape: LayerRect) -> [Rect] { track.excess(underShield: shape).map(track.rect(ofTile:)) }

    var measurements: [Measurement] {
        track.layers.indices.flatMap { index in
            [Measurement(name: "trackUse", subject: track.layers[index].name, unit: "ppm", value: track.largestUsePPM(index)),
             Measurement(name: "fullTiles", subject: track.layers[index].name, unit: "count", value: Int64(track.fullTileCount(index)))]
        }
    }
}
