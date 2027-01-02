import PhysicalDesignModel

/// A place at which a track reaches a pin.
struct PinAccess {
    /// The index of the terminal in its net.
    let terminal: Int
    let layer: Int
    /// The coordinate across the direction of the layer. It is a track, or a line beside the tracks for a pin that meets none.
    let across: Int64
    /// The coordinate along the layer.
    let at: Int64
    /// The via masters that fit beside fixed metal, in order of preference. Empty where the track itself meets the pin.
    let vias: [Int]
    /// The nodes that a wire from here can reach.
    var leaves: [Leave]
    /// Whether the metal of the via stays inside the pin.
    let isInside: Bool

    /// A way from the access to a node. It runs along the layer to `turn`, crosses to `track` there and follows the track.
    ///
    /// The track can also belong to a neighboring layer, which a via at the turn reaches.
    struct Leave: Equatable {
        let turn: Int64
        let layer: Int
        let track: Int
        let position: Int
        /// The length of the wire.
        let length: Int64
        /// What the way costs beyond its length, because it crosses tracks or needs a via.
        let extra: Int64
        /// Whether the node lies beside the access, so that metal has to join them.
        var hasMetal: Bool { length > 0 || extra > 0 }
    }
}

/// Finds the places at which the tracks of a graph reach the pins of a net.
struct PinAccessFinder {
    let graph: TrackGraph
    let rules: ProcessRules
    let vias: [ViaDefinition]
    let store: MetalStore
    let leaveMetal: LeaveMetal
    /// The length of wire that a via is worth.
    let viaPrice: Int64
    /// Whether fixed metal leaves a net a way on from a node.
    let isOpen: (_ node: Int, _ net: Int32) -> Bool

    /// - Parameters:
    ///   - shapes: The conducting shapes of the pin with their process layers.
    ///   - everywhere: Whether to try every place of the manufacturing grid instead of some between the nodes.
    func accesses(terminal: Int, net: Int32, shapes: [(layer: Int, rect: Rect)], everywhere: Bool = false) -> [PinAccess] {
        var found: [PinAccess] = []
        for (index, layer) in graph.layers.enumerated() {
            let direct = shapes.filter { $0.layer == layer.process }.map(\.rect)
            for rect in direct { add(rect, layer: index, vias: nil, all: direct, terminal: terminal, net: net, everywhere, to: &found) }
            for below in Set(shapes.map(\.layer)).sorted() {
                let usable = vias.indices.filter { via in
                    let names = (vias[via].lower.layer, vias[via].upper.layer), pin = rules.layers[below].name, wire = rules.layers[layer.process].name
                    return names == (pin, wire) || names == (wire, pin)
                }
                guard !usable.isEmpty else { continue }
                let rects = shapes.filter { $0.layer == below }.map(\.rect)
                for rect in rects { add(rect, layer: index, vias: (below, usable), all: rects, terminal: terminal, net: net, everywhere, to: &found) }
            }
        }
        // A pin with few ways out competes with its neighbors, so it can also leave between the tracks.
        if found.reduce(0, { $0 + $1.leaves.count }) < 6 {
            for (index, layer) in graph.layers.enumerated() {
                for shape in shapes where shape.layer == layer.process { addEscape(shape.rect, index, terminal, net, to: &found) }
            }
        }
        var seen: Set<[Int64]> = []
        return found.filter { seen.insert([Int64($0.layer), $0.across, $0.at, $0.vias.isEmpty ? 0 : 1, Int64($0.leaves.first?.turn ?? 0)]).inserted }
    }

    private func add(_ rect: Rect, layer index: Int, vias usable: (pin: Int, masters: [Int])?, all: [Rect], terminal: Int, net: Int32,
                     _ everywhere: Bool, to found: inout [PinAccess]) {
        let layer = graph.layers[index], grid = max(1, rules.manufacturingGrid)
        let along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
        let across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1)
        var track = layer.tracks.firstIndex(atLeast: across.0)
        while track < layer.tracks.count, layer.tracks[track] <= across.1 {
            let first = layer.positions.firstIndex(atLeast: along.0), end = layer.positions.firstIndex(atLeast: along.1 + 1)
            // Places on nodes join the layers above without a wire. The others help where no node fits.
            let nodes = Array(layer.positions[first..<max(first, end)])
            let hasNode = nodes.reduce(false) { addPlace($1, index, track, usable, all, terminal, net, to: &found) || $0 }
            if !hasNode || everywhere {
                let low = along.0 + (grid - along.0 % grid) % grid, high = along.1 - along.1 % grid
                if low <= high {
                    let steps = (high - low) / grid, count = everywhere ? steps : min(8, steps)
                    let places = count == 0 ? [low] : (0...count).map { low + steps * $0 / count * grid }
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
                guard !isCutShort, isLargeEnough(pad, usable.pin, layer.process, pins), isFree(via, at: point, net: net) else { continue }
                if RectCover.contains(pad, in: pins) { inside.append(master) } else { fitting.append(master) }
            }
            isInside = !inside.isEmpty
            fitting = inside + fitting
            guard !fitting.isEmpty else { return false }
        }
        var access = PinAccess(terminal: terminal, layer: index, across: layer.tracks[track], at: at, vias: fitting, leaves: [], isInside: isInside)
        let next = layer.positions.firstIndex(atLeast: at)
        var leaves: [PinAccess.Leave] = []
        if next < layer.positions.count, layer.positions[next] == at {
            leaves = [.init(turn: at, layer: index, track: track, position: next, length: 0, extra: 0)]
        } else {
            // Neighboring pins can share a track, so a wire can also cross to the next track right at the pin.
            for landing in [track, track - 1, track + 1] where layer.tracks.indices.contains(landing) {
                let distance = abs(layer.tracks[landing] - layer.tracks[track])
                for position in [next - 1, next] where layer.positions.indices.contains(position) {
                    let leave = PinAccess.Leave(turn: at, layer: index, track: landing, position: position, length: distance + abs(layer.positions[position] - at), extra: distance)
                    if isFree(access, leave, net) { leaves.append(leave) }
                }
            }
        }
        leaves.removeAll { !isOpen(graph.node($0.layer, track: $0.track, position: $0.position), net) }
        guard !leaves.isEmpty else { return false }
        access.leaves = leaves
        found.append(access)
        return true
    }

    /// Whether the pad of a via and the pin below or above the track have the least area. No wire extends metal on that layer.
    private func isLargeEnough(_ pad: Rect, _ pinLayer: Int, _ wireLayer: Int, _ pins: [Rect]) -> Bool {
        guard pinLayer != wireLayer, let least = rules.layers[pinLayer].minimumArea, pad.area < least else { return true }
        var joined = [pad], rest = pins, next = 0
        while next < joined.count {
            let touching = rest.filter { $0.touches(joined[next]) }
            rest.removeAll { $0.touches(joined[next]) }
            joined += touching
            next += 1
        }
        return LocalMetal(joined).area >= least
    }

    /// Adds ways that leave a pin between the tracks along its layer and turn to a track at the first free places.
    private func addEscape(_ rect: Rect, _ index: Int, _ terminal: Int, _ net: Int32, to found: inout [PinAccess]) {
        let layer = graph.layers[index], grid = max(1, rules.manufacturingGrid)
        let along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1), across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1)
        func middle(_ range: (Int64, Int64)) -> Int64 { (range.0 + range.1) / 2 / grid * grid }
        var access = PinAccess(terminal: terminal, layer: index, across: middle(across), at: middle(along), vias: [], leaves: [], isInside: true)
        let next = layer.tracks.firstIndex(atLeast: access.across), start = layer.positions.firstIndex(atLeast: access.at)
        for track in (next - 2)...(next + 1) where layer.tracks.indices.contains(track) {
            for places in [Array(layer.positions[start...].prefix(40)), Array(layer.positions[..<start].suffix(40).reversed())] {
                var count = 0
                for (offset, place) in places.enumerated() where count < 12 {
                    let position = place >= access.at ? start + offset : start - 1 - offset
                    let leave = PinAccess.Leave(turn: place, layer: index, track: track, position: position,
                                                length: abs(place - access.at) + abs(layer.tracks[track] - access.across), extra: abs(layer.tracks[track] - access.across))
                    guard isOpen(graph.node(index, track: track, position: position), net), isFree(access, leave, net) else { continue }
                    access.leaves.append(leave)
                    count += 1
                }
            }
        }
        for places in [Array(layer.positions[start...].prefix(40)), Array(layer.positions[..<start].suffix(40).reversed())] {
            var count = 0
            for (offset, place) in places.enumerated() where count < 12 {
                let position = place >= access.at ? start + offset : start - 1 - offset
                for (other, track) in [(index + 1, layer.trackAbove[position]), (index - 1, layer.trackBelow[position])] where track >= 0 {
                    let positions = graph.layers[other].positions, near = positions.firstIndex(atLeast: access.across)
                    for end in Set([near, near > 0 && positions.indices.contains(near) && positions[near] == access.across ? near : near - 1]).sorted()
                        where positions.indices.contains(end) {
                        let leave = PinAccess.Leave(turn: place, layer: other, track: Int(track), position: end,
                                                    length: abs(place - access.at) + abs(positions[end] - access.across), extra: viaPrice)
                        guard isOpen(graph.node(other, track: Int(track), position: end), net), isFree(access, leave, net) else { continue }
                        access.leaves.append(leave)
                        count += 1
                    }
                }
            }
        }
        if !access.leaves.isEmpty { found.append(access) }
    }

    private func isFree(_ access: PinAccess, _ leave: PinAccess.Leave, _ net: Int32) -> Bool {
        leaveMetal.shapes(access, leave).allSatisfy { store.isFreeOfFixedMetal(shape($0.rect, net), on: $0.layer) }
    }

    private func isFree(_ via: ViaDefinition, at point: Point, net: Int32) -> Bool {
        guard let lower = rules.layerIndex(via.lower.layer), let upper = rules.layerIndex(via.upper.layer),
              let cut = rules.layerIndex(via.cutLayer) else { return false }
        return store.isFreeOfFixedMetal(shape(via.lower.rect.offset(by: point), net), on: lower)
            && store.isFreeOfFixedMetal(shape(via.upper.rect.offset(by: point), net), on: upper)
            && via.cuts.allSatisfy { store.isFreeOfFixedMetal(shape($0.offset(by: point), net), on: cut) }
    }

    private func shape(_ rect: Rect, _ net: Int32) -> MetalStore.Shape {
        MetalStore.Shape(rect: rect, net: net, width: rect.shortSide, statedSpacing: nil, instance: -1)
    }
}
