import PhysicalDesignModel

/// The tracks of the selected layers and the places at which vias can join them.
///
/// A layer has a node wherever one of its tracks meets a track of a neighboring selected layer.
/// Edge `n` runs from node `n` to the next node of the track. A jog joins a node to the same position on the
/// next track, against the direction of the layer. Elements number the edges first, then the vias, then the jogs.
struct TrackGraph {
    struct Layer {
        /// The index of the layer in the process rules.
        let process: Int
        let isHorizontal: Bool
        let width: Int64
        /// The coordinates across the direction of the layer.
        let tracks: [Int64]
        /// The coordinates of the nodes along each track.
        let positions: [Int64]
        /// The track of the layer above and below that crosses at each position, or -1.
        let trackAbove: [Int32]
        let trackBelow: [Int32]
        /// The position of each track of the layer above and below.
        let positionOfAbove: [Int32]
        let positionOfBelow: [Int32]
        /// The first node, and the first via to the layer above.
        let firstNode: Int
        let firstVia: Int
    }

    let layers: [Layer]
    let nodeCount: Int
    let viaCount: Int

    init(state: PhysicalState, layers names: [String], rules: ProcessRules) throws {
        var process: [Int] = []
        for (index, name) in names.enumerated() {
            guard let found = rules.layerIndex(name), rules.layers[found].kind == .routing else {
                throw Refusal.input("unknown_layer", field: "layers", "\(name) is no routing layer of the process.",
                                    correction: "Name routing layers of the process.")
            }
            if let last = process.last {
                let between = rules.layers[(min(last, found) + 1)..<max(last, found)]
                guard found > last, between.count == 1, between.allSatisfy({ $0.kind == .cut }),
                      rules.layers[found].direction != rules.layers[last].direction else {
                    throw Refusal.input("layer_order", field: "layers[\(index)]",
                                        "\(name) does not cross \(rules.layers[last].name) directly below it.",
                                        correction: "List neighboring routing layers with crossing directions from the lowest to the highest.")
                }
            }
            process.append(found)
        }
        let horizontal = process.map { rules.layers[$0].direction == .horizontal }
        let tracks = zip(process, horizontal).map { process, isHorizontal in
            Self.tracks(of: rules.layers[process], isHorizontal: isHorizontal, in: state)
        }
        for (name, tracks) in zip(names, tracks) where tracks.isEmpty {
            throw Refusal.input("layer_without_tracks", field: "layers", "\(name) has no track inside the die.",
                                correction: "Name layers for which the floorplan has tracks.")
        }
        var layers: [Layer] = [], nodes = 0, vias = 0
        for index in process.indices {
            let above = index + 1 < process.count ? tracks[index + 1] : [], below = index > 0 ? tracks[index - 1] : []
            let positions = Array(Set(above + below)).sorted()
            let place = Dictionary(uniqueKeysWithValues: positions.enumerated().map { ($1, Int32($0)) })
            func crossing(_ other: [Int64]) -> (tracks: [Int32], positions: [Int32]) {
                var crossing = [Int32](repeating: -1, count: positions.count)
                let found = other.map { place[$0] ?? -1 }
                for (track, position) in found.enumerated() { crossing[Int(position)] = Int32(track) }
                return (crossing, found)
            }
            let up = crossing(above), down = crossing(below)
            layers.append(Layer(process: process[index], isHorizontal: horizontal[index], width: rules.layers[process[index]].width,
                                tracks: tracks[index], positions: positions, trackAbove: up.tracks, trackBelow: down.tracks,
                                positionOfAbove: up.positions, positionOfBelow: down.positions, firstNode: nodes, firstVia: vias))
            nodes += tracks[index].count * positions.count
            vias += tracks[index].count * above.count
        }
        self.layers = layers
        nodeCount = nodes
        viaCount = vias
    }

    /// Returns the coordinates of the tracks on which a wire stays inside the die.
    private static func tracks(of layer: ProcessRules.Layer, isHorizontal: Bool, in state: PhysicalState) -> [Int64] {
        let low = isHorizontal ? state.die.y0 : state.die.x0, high = isHorizontal ? state.die.y1 : state.die.x1
        var found: Set<Int64> = []
        for tracks in state.tracks where tracks.layer == layer.name && (tracks.axis == .y) == isHorizontal {
            for index in 0..<tracks.count {
                let at = tracks.start + index * tracks.step
                if at - layer.width / 2 >= low, at + layer.width - layer.width / 2 <= high { found.insert(at) }
            }
        }
        return found.sorted()
    }

    enum Element {
        case edge(layer: Int, track: Int, position: Int)
        case via(layer: Int, track: Int, upperTrack: Int)
        case jog(layer: Int, track: Int, position: Int)
    }

    var elementCount: Int { 2 * nodeCount + viaCount }
    var firstJog: Int { nodeCount + viaCount }

    func element(_ number: Int) -> Element {
        if number >= nodeCount, number < firstJog {
            let place = place(ofVia: number - nodeCount)
            return .via(layer: place.layer, track: place.track, upperTrack: place.upperTrack)
        }
        let node = number < nodeCount ? number : number - firstJog
        let index = layer(ofNode: node), width = layers[index].positions.count, offset = node - layers[index].firstNode
        return number < nodeCount ? .edge(layer: index, track: offset / width, position: offset % width)
            : .jog(layer: index, track: offset / width, position: offset % width)
    }

    /// Returns the metal of a wire that crosses the tracks of its layer.
    func crossMetal(_ layer: Int, at along: Int64, from: Int64, to: Int64) -> Rect {
        let half = layers[layer].width / 2, rest = layers[layer].width - half
        return layers[layer].isHorizontal ? Rect(along - half, from - half, along + rest, to + half)
            : Rect(from - half, along - half, to + half, along + rest)
    }

    /// Returns the wires that join an access to the node of one of its leaves.
    func metal(_ access: PinAccess, _ leave: PinAccess.Leave) -> [Rect] {
        let layer = layers[access.layer], node = layer.positions[leave.position], landing = layer.tracks[leave.track]
        var wires: [Rect] = []
        if leave.turn != access.at { wires.append(metal(access.layer, across: access.across, from: min(access.at, leave.turn), to: max(access.at, leave.turn))) }
        if landing != access.across { wires.append(crossMetal(access.layer, at: leave.turn, from: min(landing, access.across), to: max(landing, access.across))) }
        if node != leave.turn { wires.append(metal(access.layer, across: landing, from: min(leave.turn, node), to: max(leave.turn, node))) }
        return wires
    }

    func layer(ofNode node: Int) -> Int {
        var index = layers.count - 1
        while layers[index].firstNode > node { index -= 1 }
        return index
    }

    func node(_ layer: Int, track: Int, position: Int) -> Int {
        layers[layer].firstNode + track * layers[layer].positions.count + position
    }

    func via(above layer: Int, track: Int, upperTrack: Int) -> Int {
        layers[layer].firstVia + track * layers[layer + 1].tracks.count + upperTrack
    }

    /// Returns the lower layer of a via with the tracks that it joins.
    func place(ofVia via: Int) -> (layer: Int, track: Int, upperTrack: Int) {
        var index = layers.count - 2
        while layers[index].firstVia > via { index -= 1 }
        let count = layers[index + 1].tracks.count, offset = via - layers[index].firstVia
        return (index, offset / count, offset % count)
    }

    func point(ofVia via: Int) -> Point {
        let place = place(ofVia: via)
        return point(place.layer, track: place.track, at: layers[place.layer + 1].tracks[place.upperTrack])
    }

    func point(_ layer: Int, track: Int, at along: Int64) -> Point {
        point(layer, across: layers[layer].tracks[track], at: along)
    }

    func point(_ layer: Int, across: Int64, at along: Int64) -> Point {
        layers[layer].isHorizontal ? Point(along, across) : Point(across, along)
    }

    /// Returns the metal of a wire between two coordinates of a track.
    func metal(_ layer: Int, track: Int, from: Int64, to: Int64) -> Rect {
        metal(layer, across: layers[layer].tracks[track], from: from, to: to)
    }

    func metal(_ layer: Int, across: Int64, from: Int64, to: Int64) -> Rect {
        let half = layers[layer].width / 2, rest = layers[layer].width - half
        return layers[layer].isHorizontal ? Rect(from - half, across - half, to + half, across + rest)
            : Rect(across - half, from - half, across + rest, to + half)
    }
}
