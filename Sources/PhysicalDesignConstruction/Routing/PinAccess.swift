import PhysicalDesignModel

/// A place at which a track reaches a pin.
struct PinAccess {
    /// The index of the terminal in its net.
    let terminal: Int
    let layer: Int
    let track: Int
    /// The coordinate along the track.
    let at: Int64
    /// The via masters that fit beside fixed metal, in order of preference. Empty where the track itself meets the pin.
    let vias: [Int]
    /// The nodes that a wire from here can reach.
    let leaves: [Leave]
    /// Whether the metal of the via stays inside the pin.
    let isInside: Bool

    /// A way from the access to a node. It first crosses to `track` when that is another one.
    struct Leave {
        let track: Int
        let position: Int
        let length: Int64
    }
}

/// Finds the places at which the tracks of a graph reach the pins of a net.
struct PinAccessFinder {
    let graph: TrackGraph
    let rules: ProcessRules
    let vias: [ViaDefinition]
    let store: MetalStore

    /// - Parameter shapes: The conducting shapes of the pin with their process layers.
    func accesses(terminal: Int, net: Int32, shapes: [(layer: Int, rect: Rect)]) -> [PinAccess] {
        var found: [PinAccess] = []
        for (index, layer) in graph.layers.enumerated() {
            let direct = shapes.filter { $0.layer == layer.process }.map(\.rect)
            for rect in direct { add(rect, layer: index, vias: nil, all: direct, terminal: terminal, net: net, to: &found) }
            for below in Set(shapes.map(\.layer)).sorted() {
                let usable = vias.indices.filter { via in
                    let names = (vias[via].lower.layer, vias[via].upper.layer), pin = rules.layers[below].name, wire = rules.layers[layer.process].name
                    return names == (pin, wire) || names == (wire, pin)
                }
                guard !usable.isEmpty else { continue }
                let rects = shapes.filter { $0.layer == below }.map(\.rect)
                for rect in rects { add(rect, layer: index, vias: (below, usable), all: rects, terminal: terminal, net: net, to: &found) }
            }
        }
        var seen: Set<[Int64]> = []
        return found.filter { seen.insert([Int64($0.layer), Int64($0.track), $0.at, $0.vias.isEmpty ? 0 : 1]).inserted }
    }

    private func add(_ rect: Rect, layer index: Int, vias usable: (pin: Int, masters: [Int])?, all: [Rect], terminal: Int, net: Int32,
                     to found: inout [PinAccess]) {
        let layer = graph.layers[index], grid = max(1, rules.manufacturingGrid)
        let along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
        let across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1)
        var track = layer.tracks.firstIndex(atLeast: across.0)
        while track < layer.tracks.count, layer.tracks[track] <= across.1 {
            let first = layer.positions.firstIndex(atLeast: along.0), end = layer.positions.firstIndex(atLeast: along.1 + 1)
            // Places on nodes join the layers above without a wire. The others help where no node fits.
            let nodes = Array(layer.positions[first..<max(first, end)])
            let hasNode = nodes.reduce(false) { addPlace($1, index, track, usable, all, terminal, net, to: &found) || $0 }
            if !hasNode {
                let low = along.0 + (grid - along.0 % grid) % grid, high = along.1 - along.1 % grid
                if low <= high {
                    let count = min(8, (high - low) / grid)
                    let places = count == 0 ? [low] : (0...count).map { low + (high - low) / grid * $0 / count * grid }
                    for place in places { _ = addPlace(place, index, track, usable, all, terminal, net, to: &found) }
                }
            }
            track += 1
        }
    }

    private func addPlace(_ at: Int64, _ index: Int, _ track: Int, _ usable: (pin: Int, masters: [Int])?, _ pins: [Rect],
                          _ terminal: Int, _ net: Int32, to found: inout [PinAccess]) -> Bool {
        let layer = graph.layers[index], point = graph.point(index, track: track, at: at)
        var fitting: [Int] = [], isInside = true
        if let usable {
            var inside: [Int] = []
            for master in usable.masters {
                let via = vias[master], isUp = via.upper.layer == rules.layers[layer.process].name
                let pad = (isUp ? via.lower : via.upper).rect.offset(by: point)
                let wide = pins.filter { $0.overlaps(pad) }.map(\.shortSide).max() ?? 0
                let side: ProcessRules.Layer.Enclosure.Side = isUp ? .above : .below
                let isCutShort = rules.layers[usable.pin].wideMetalCuts.contains { rule in
                    (rule.side == nil || rule.side == side) && wide > rule.width && via.cuts.count < rule.count
                }
                guard !isCutShort, isFree(via, at: point, net: net) else { continue }
                if RectCover.contains(pad, in: pins) { inside.append(master) } else { fitting.append(master) }
            }
            isInside = !inside.isEmpty
            fitting = inside + fitting
            guard !fitting.isEmpty else { return false }
        }
        let next = layer.positions.firstIndex(atLeast: at)
        var leaves: [PinAccess.Leave] = []
        if next < layer.positions.count, layer.positions[next] == at {
            leaves = [.init(track: track, position: next, length: 0)]
        } else {
            // Neighboring pins can share a track, so a wire can also cross to the next track right at the pin.
            for landing in [track, track - 1, track + 1] where layer.tracks.indices.contains(landing) {
                let distance = abs(layer.tracks[landing] - layer.tracks[track])
                for position in [next - 1, next] where layer.positions.indices.contains(position) {
                    let leave = PinAccess.Leave(track: landing, position: position, length: 2 * distance + abs(layer.positions[position] - at))
                    if graph.metal(index, track: track, at: at, leave: leave).allSatisfy({ store.isFree(shape($0, net), on: layer.process) }) { leaves.append(leave) }
                }
            }
        }
        guard !leaves.isEmpty else { return false }
        found.append(PinAccess(terminal: terminal, layer: index, track: track, at: at, vias: fitting, leaves: leaves, isInside: isInside))
        return true
    }

    private func isFree(_ via: ViaDefinition, at point: Point, net: Int32) -> Bool {
        guard let lower = rules.layerIndex(via.lower.layer), let upper = rules.layerIndex(via.upper.layer),
              let cut = rules.layerIndex(via.cutLayer) else { return false }
        return store.isFree(shape(via.lower.rect.offset(by: point), net), on: lower)
            && store.isFree(shape(via.upper.rect.offset(by: point), net), on: upper)
            && via.cuts.allSatisfy { store.isFree(shape($0.offset(by: point), net), on: cut) }
    }

    private func shape(_ rect: Rect, _ net: Int32) -> MetalStore.Shape {
        MetalStore.Shape(rect: rect, net: net, width: rect.shortSide, statedSpacing: nil, instance: -1)
    }
}
