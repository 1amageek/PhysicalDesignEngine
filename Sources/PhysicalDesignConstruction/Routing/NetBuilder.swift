import PhysicalDesignModel

/// Turns the route of a net into wires, vias and patches that obey the rules of the net itself.
struct NetBuilder {
    let die: Rect
    let graph: TrackGraph
    let rules: ProcessRules
    let vias: [ViaDefinition]
    /// The index in `vias` of the master that the search assumed above each layer of the graph.
    let assumed: [Int]

    /// A straight piece of metal on one track with the places at which something joins it.
    private struct Piece {
        var layer: Int
        var track: Int
        var from: Int64
        var to: Int64
        var pads: [Rect]
    }

    /// - Parameter price: The price that the search gives to metal on a process layer.
    func metal(of route: NetRoute, net: Int32, store: MetalStore, price: (Int, Rect) -> Int64) -> NetMetal {
        var metal = NetMetal(), pieces: [Piece] = []
        var spans: [[Int]: [(Int64, Int64)]] = [:], points: [[Int]: [(at: Int64, pad: Rect?)]] = [:]
        var placed: [(via: Int, at: Point)] = []
        for element in route.elements {
            if element < graph.nodeCount {
                let index = graph.layer(ofNode: element), layer = graph.layers[index], width = layer.positions.count
                let track = (element - layer.firstNode) / width, position = (element - layer.firstNode) % width
                spans[[index, track], default: []].append((layer.positions[position], layer.positions[position + 1]))
            } else {
                let place = graph.place(ofVia: element - graph.nodeCount), at = graph.point(ofVia: element - graph.nodeCount)
                let master = vias[assumed[place.layer]], lower = graph.layers[place.layer], upper = graph.layers[place.layer + 1]
                placed.append((assumed[place.layer], at))
                points[[place.layer, place.track], default: []].append((upper.tracks[place.upperTrack], master.lower.rect.offset(by: at)))
                points[[place.layer + 1, place.upperTrack], default: []].append((lower.tracks[place.track], master.upper.rect.offset(by: at)))
            }
        }
        for exit in route.exits {
            let access = exit.access, layer = graph.layers[access.layer], node = layer.positions[exit.position]
            if node != access.at { spans[[access.layer, access.track], default: []].append((min(node, access.at), max(node, access.at))) }
            var pad: Rect?
            if !access.vias.isEmpty {
                let number = access.vias[exit.choice], master = vias[number], at = graph.point(access.layer, track: access.track, at: access.at)
                placed.append((number, at))
                pad = (rules.layerIndex(master.upper.layer) == layer.process ? master.upper : master.lower).rect.offset(by: at)
            }
            points[[access.layer, access.track], default: []].append((access.at, pad))
        }
        for key in Set(spans.keys).union(points.keys).sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) {
            var merged: [(Int64, Int64)] = []
            for span in (spans[key] ?? []).sorted(by: { $0 < $1 }) {
                if let last = merged.last, span.0 <= last.1 { merged[merged.count - 1].1 = max(last.1, span.1) } else { merged.append(span) }
            }
            var joined = (points[key] ?? []).sorted { $0.at < $1.at }
            for span in merged {
                // A wire ends where the last via or pin joins it.
                let on = joined.filter { $0.at >= span.0 && $0.at <= span.1 }
                joined.removeAll { $0.at >= span.0 && $0.at <= span.1 }
                guard let first = on.first, let last = on.last else { continue }
                pieces.append(Piece(layer: key[0], track: key[1], from: first.at, to: last.at, pads: on.compactMap(\.pad)))
            }
            while let point = joined.first {
                let same = joined.filter { $0.at == point.at }
                joined.removeAll { $0.at == point.at }
                pieces.append(Piece(layer: key[0], track: key[1], from: point.at, to: point.at, pads: same.compactMap(\.pad)))
            }
        }
        for piece in pieces { addWire(piece, net: net, store: store, price: price, to: &metal) }
        placed.sort { ($0.at, $0.via) < ($1.at, $1.via) }
        for (index, place) in placed.enumerated() where index == 0 || placed[index - 1] != place {
            metal.vias.append(.init(definition: vias[place.via].name, at: place.at))
        }
        close(&metal, placed: placed, net: net, store: store)
        return metal
    }

    /// Adds the wire of a piece, long enough for the least area of its layer.
    private func addWire(_ piece: Piece, net: Int32, store: MetalStore, price: (Int, Rect) -> Int64, to metal: inout NetMetal) {
        let layer = graph.layers[piece.layer], rule = rules.layers[layer.process], grid = max(1, rules.manufacturingGrid)
        func rect(_ from: Int64, _ to: Int64) -> Rect { graph.metal(piece.layer, track: piece.track, from: from, to: to) }
        let isWire = piece.from < piece.to
        let base = piece.pads + (isWire ? [rect(piece.from, piece.to)] : [])
        guard !base.isEmpty else { return }
        var from = piece.from, to = piece.to
        if let least = rule.minimumArea {
            let near = base.dropFirst().reduce(base[0]) { $0.union($1) }
            // A pin on this layer belongs to the same metal.
            let pins = store.shapes(touching: near, on: layer.process).map { store.shapes[Int($0)] }.filter { $0.net == net && $0.instance >= 0 }
            let present = base + pins.map(\.rect)
            func shortage(_ from: Int64, _ to: Int64) -> Int64 { least - LocalMetal(present + [rect(from, to)]).area }
            if LocalMetal(present).area < least {
                func extended(_ isForward: Bool, _ isBackward: Bool) -> (Int64, Int64) {
                    var low = piece.from, high = piece.to
                    while true {
                        let missing = shortage(low, high)
                        guard missing > 0 else { return (low, high) }
                        let step = max(grid, (missing + layer.width * grid - 1) / (layer.width * grid) * grid)
                        if isForward && isBackward {
                            let half = max(grid, step / 2 / grid * grid)
                            low -= half
                            high += half
                        } else if isForward { high += step } else { low -= step }
                    }
                }
                let choices = [extended(true, false), extended(false, true), extended(true, true)]
                let free = choices.first { choice in die.contains(rect(choice.0, choice.1)) && store.isFree(shape(rect(choice.0, choice.1), net), on: layer.process) }
                // Without a free side the search moves this net or its neighbor.
                let movable = choices.filter { !meetsFixed(rect($0.0, $0.1), net, layer.process, store) }
                let choice = free ?? movable.min { price(layer.process, rect($0.0, $0.1)) < price(layer.process, rect($1.0, $1.1)) } ?? choices[0]
                (from, to) = choice
                if meetsFixed(rect(from, to), net, layer.process, store) { metal.faults.append((layer.process, rect(from, to))) }
            }
        }
        if from < to {
            let name = rules.layers[layer.process].name, half = layer.width / 2
            metal.wires.append(.init(layer: name, from: graph.point(piece.layer, track: piece.track, at: from),
                                     to: graph.point(piece.layer, track: piece.track, at: to), width: layer.width, fromExtension: half, toExtension: half))
        }
    }

    private func meetsFixed(_ rect: Rect, _ net: Int32, _ layer: Int, _ store: MetalStore) -> Bool {
        var meets = !die.contains(rect)
        store.forEachConflict(of: shape(rect, net), on: layer) { other in
            meets = meets || other.isFixed
            return !meets
        }
        return meets
    }

    private func shape(_ rect: Rect, _ net: Int32) -> MetalStore.Shape {
        MetalStore.Shape(rect: rect, net: net, width: rect.shortSide, statedSpacing: nil, instance: -1)
    }

    // MARK: Rules of the net itself

    /// Fills narrow gaps between metal of the net and derives the shapes that spacing rules see.
    private func close(_ metal: inout NetMetal, placed: [(via: Int, at: Point)], net: Int32, store: MetalStore) {
        var rects: [Int: [Rect]] = [:], cuts: [Int: [Rect]] = [:]
        for wire in metal.wires { if let layer = rules.layerIndex(wire.layer) { rects[layer, default: []].append(wire.rect) } }
        for place in placed {
            let via = vias[place.via]
            if let layer = rules.layerIndex(via.lower.layer) { rects[layer, default: []].append(via.lower.rect.offset(by: place.at)) }
            if let layer = rules.layerIndex(via.upper.layer) { rects[layer, default: []].append(via.upper.rect.offset(by: place.at)) }
            if let layer = rules.layerIndex(via.cutLayer) { cuts[layer, default: []] += via.cuts.map { $0.offset(by: place.at) } }
        }
        for layer in rects.keys.sorted() {
            for group in Self.groups(Array(Set(rects[layer] ?? [])).sorted(), reach: rules.layers[layer].maximumSpacing) {
                closeGroup(group, layer: layer, net: net, store: store, metal: &metal)
            }
        }
        for layer in cuts.keys.sorted() {
            let own = Array(Set(cuts[layer] ?? [])).sorted(), needed = rules.layers[layer].maximumSpacing
            for (index, cut) in own.enumerated() {
                for other in own[(index + 1)...] {
                    guard other.x0 - cut.x1 < needed else { break }
                    let gap = cut.gap(to: other)
                    if gap.x * gap.x + gap.y * gap.y < needed * needed { metal.faults.append((layer, cut.union(other))) }
                }
                metal.shapes.append((layer, shape(cut, net)))
            }
        }
    }

    private func closeGroup(_ group: [Rect], layer: Int, net: Int32, store: MetalStore, metal: inout NetMetal) {
        let rule = rules.layers[layer], reach = rule.maximumSpacing
        guard group.count > 1 || store.holds(layer) else { return metal.shapes.append((layer, shape(group[0], net))) }
        let box = group.dropFirst().reduce(group[0]) { $0.union($1) }.expanded(x: reach, y: reach)
        let pins = store.shapes(touching: box, on: layer).map { store.shapes[Int($0)] }.filter { $0.net == net && $0.instance >= 0 }.map(\.rect)
        guard group.count > 1 || !pins.isEmpty else { return metal.shapes.append((layer, shape(group[0], net))) }
        var own = group
        for _ in 0..<4 {
            let additions = Self.fillers(own, pins: pins, rule: rule)
            if additions.isEmpty { break }
            own += additions
            metal.patches += additions.map { LayerRect(rule.name, $0) }
        }
        for gap in Self.gaps(own, pins: pins, rule: rule) { metal.faults.append((layer, gap.region)) }
        for patch in own[group.count...] where meetsFixed(patch, net, layer, store) { metal.faults.append((layer, patch)) }
        let pieces = LocalMetal(own + pins).maximalRects
        for piece in pieces where own.contains(where: { $0.overlaps(piece) }) {
            metal.shapes.append((layer, shape(piece, net)))
        }
    }

    /// Returns the pairs of rectangles whose metal faces each other across less than the spacing of the layer.
    private static func gaps(_ own: [Rect], pins: [Rect], rule: ProcessRules.Layer) -> [(first: Rect, second: Rect, region: Rect)] {
        let pieces = LocalMetal(own + pins).maximalRects
        var found: [(first: Rect, second: Rect, region: Rect)] = []
        for (index, first) in pieces.enumerated() {
            for second in pieces[(index + 1)...] {
                let gap = first.gap(to: second)
                let run = max(min(first.x1, second.x1) - max(first.x0, second.x0), min(first.y1, second.y1) - max(first.y0, second.y0), 0)
                let needed = rule.spacing(width: max(first.shortSide, second.shortSide), parallelRunLength: run)
                guard gap.x * gap.x + gap.y * gap.y < needed * needed else { continue }
                if first.touches(second) {
                    guard let shared = first.intersection(second), shared.width == 0, shared.height == 0 else { continue }
                }
                guard own.contains(where: { $0.overlaps(first) || $0.overlaps(second) }) else { continue }
                if !RectCover.joins(first, second, metal: pieces) { found.append((first, second, RectCover.region(between: first, second))) }
            }
        }
        return found
    }

    /// Returns metal that closes the gaps of a group.
    private static func fillers(_ own: [Rect], pins: [Rect], rule: ProcessRules.Layer) -> [Rect] {
        var found: Set<Rect> = []
        for gap in gaps(own, pins: pins, rule: rule) {
            // The filler covers the space and is at least as wide as a wire.
            let region = gap.region, x = max(0, rule.minimumWidth - region.width + 1) / 2, y = max(0, rule.minimumWidth - region.height + 1) / 2
            let isAcross = gap.first.gap(to: gap.second).x > 0, isAlong = gap.first.gap(to: gap.second).y > 0
            found.insert(region.expanded(x: isAlong && !isAcross ? x : isAcross && isAlong ? rule.minimumWidth : 0,
                                         y: isAcross && !isAlong ? y : isAcross && isAlong ? rule.minimumWidth : 0))
        }
        let all = own + pins + found
        for hole in LocalMetal(all).holes where hole.area < rule.minimumEnclosedArea ?? 0 { found.insert(hole.box) }
        return found.sorted()
    }

    /// Splits rectangles into groups that lie farther apart than `reach`.
    private static func groups(_ rects: [Rect], reach: Int64) -> [[Rect]] {
        var sets = DisjointSet(count: rects.count)
        for (index, rect) in rects.enumerated() {
            for other in (index + 1)..<max(index + 1, rects.count) {
                guard rects[other].x0 - rect.x1 < reach else { break }
                if rect.expanded(x: reach, y: reach).touches(rects[other]) { sets.join(index, other) }
            }
        }
        var groups: [Int: [Rect]] = [:], order: [Int] = []
        for (index, rect) in rects.enumerated() {
            let root = sets.find(index)
            if groups[root] == nil { order.append(root) }
            groups[root, default: []].append(rect)
        }
        return order.map { groups[$0] ?? [] }
    }
}
