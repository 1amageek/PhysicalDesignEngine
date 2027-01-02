import PhysicalDesignModel

/// Makes the metal of a supply net on both sides of the wires of one net.
///
/// A shield ends where fixed metal, or other metal of the net itself, is too close. Metal of other nets does not
/// end it: the two are in conflict like two wires. A piece without a way to the grid of the supply net is left out.
struct ShieldBuilder {
    let net: Int32
    let rule: NetRule
    let graph: TrackGraph
    let rules: ProcessRules
    let vias: [ViaDefinition]
    let store: MetalStore

    private struct Piece {
        /// The layer of the graph.
        let layer: Int
        let rect: Rect
        var isConnected = false
    }

    /// The place of all pieces on one line. The wires of a net on one track share it.
    private struct Line: Hashable, Comparable {
        let layer: Int
        /// The lower edge across the direction of the layer.
        let low: Int64
        static func < (left: Self, right: Self) -> Bool { (left.layer, left.low) < (right.layer, right.low) }
    }

    /// A wire along a shielded layer with its ends and the lines on both sides.
    private struct Side {
        let width: Int64
        let distance: Int64
        let ends: (low: Int64, high: Int64)
        let lines: [Line]
    }

    /// The conducting shapes of the net and of its shield by process layer.
    private typealias Metal = [Int: [MetalStore.Shape]]

    func addShield(to metal: inout NetMetal) {
        var present: Metal = [:], pieces: [Piece] = []
        for (layer, shape) in metal.shapes { present[layer, default: []].append(shape) }
        var strips: [Line: [(low: Int64, high: Int64)]] = [:], widths: [Int: Int64] = [:]
        for wire in metal.wires where wire.role == nil {
            // Wires on other layers count, too. Otherwise a net without any shield could be covered.
            metal.shieldable += abs(wire.from.x - wire.to.x) + abs(wire.from.y - wire.to.y)
            guard let side = side(of: wire) else { continue }
            let layer = graph.layers[side.lines[0].layer]
            widths[side.lines[0].layer] = side.width
            // Around a turn the strips become long enough to meet those of the next wire.
            let isForward = layer.isHorizontal ? wire.from.x <= wire.to.x : wire.from.y <= wire.to.y
            let first = isForward ? wire.from : wire.to, last = isForward ? wire.to : wire.from
            let low = side.ends.low - turn(at: first, of: wire, in: metal), high = side.ends.high + turn(at: last, of: wire, in: metal)
            for line in side.lines { strips[line, default: []].append((low, high)) }
        }
        for (line, parts) in strips.sorted(by: { $0.key < $1.key }) {
            guard let width = widths[line.layer] else { continue }
            let layer = graph.layers[line.layer]
            var joined: [(low: Int64, high: Int64)] = []
            for part in parts.sorted(by: { $0 < $1 }) {
                if let last = joined.last, part.low <= last.high { joined[joined.count - 1].high = max(last.high, part.high) } else { joined.append(part) }
            }
            for part in joined {
                for free in freeParts(on: layer, from: part.low, to: part.high, across: (line.low, line.low + width), present) {
                    let rect = layer.isHorizontal ? Rect(free.low, line.low, free.high, line.low + width) : Rect(line.low, free.low, line.low + width, free.high)
                    pieces.append(Piece(layer: line.layer, rect: rect))
                    present[layer.process, default: []].append(shape(rect))
                }
            }
        }
        var joints: [(via: Int, at: Point)] = []
        for index in pieces.indices {
            for joint in gridJoints(of: pieces[index], present) {
                add(joint, to: &present)
                joints.append(joint)
                pieces[index].isConnected = true
            }
        }
        // A piece without a crossing of the grid can reach it through another piece.
        var open = pieces.indices.filter { pieces[$0].isConnected }
        while let index = open.popLast() {
            for other in pieces.indices where !pieces[other].isConnected && abs(pieces[other].layer - pieces[index].layer) == 1 {
                guard let crossing = pieces[index].rect.intersection(pieces[other].rect), crossing.width > 0, crossing.height > 0,
                      let joint = joint(in: crossing, between: pieces[index], pieces[other], present) else { continue }
                add(joint, to: &present)
                joints.append(joint)
                pieces[other].isConnected = true
                open.append(other)
            }
        }
        let used = pieces.filter(\.isConnected)
        for piece in used {
            metal.shield.append(LayerRect(rules.layers[graph.layers[piece.layer].process].name, piece.rect))
            metal.surroundings.append((graph.layers[piece.layer].process, shape(piece.rect)))
        }
        for joint in joints {
            metal.shieldVias.append(.init(definition: vias[joint.via].name, at: joint.at))
            for (layer, rect) in parts(of: joint) where !isInGrid(rect, on: layer) { metal.surroundings.append((layer, shape(rect))) }
        }
        measure(used, in: &metal)
    }

    /// Returns the places of the shield of a wire, or `nil` when it has none.
    private func side(of wire: PhysicalState.Wire) -> Side? {
        guard wire.role == nil, let index = graph.layers.firstIndex(where: { rules.layers[$0.process].name == wire.layer }),
              let values = rule.profile.layers[index], let shield = values.shield else { return nil }
        let isHorizontal = graph.layers[index].isHorizontal
        guard isHorizontal ? wire.from.y == wire.to.y : wire.from.x == wire.to.x else { return nil }
        let across = isHorizontal ? wire.from.y : wire.from.x, ends = isHorizontal ? (wire.from.x, wire.to.x) : (wire.from.y, wire.to.y)
        let near = values.width / 2 + shield.distance
        return Side(width: shield.width, distance: shield.distance, ends: (min(ends.0, ends.1), max(ends.0, ends.1)),
                    lines: [Line(layer: index, low: across - near - shield.width), Line(layer: index, low: across + near)])
    }

    /// Returns the length by which a strip passes the end of its wire to meet the shield of a wire that turns there.
    private func turn(at end: Point, of wire: PhysicalState.Wire, in metal: NetMetal) -> Int64 {
        let point = Rect(end.x, end.y, end.x, end.y)
        var found: Int64 = 0
        for other in metal.wires where other.layer != wire.layer && Rect(min(other.from.x, other.to.x), min(other.from.y, other.to.y), max(other.from.x, other.to.x), max(other.from.y, other.to.y)).contains(point) {
            guard let side = side(of: other) else { continue }
            found = max(found, other.width / 2 + side.distance + side.width)
        }
        return found
    }

    /// Sets the covered length and, when it is too short, the wires without a shield on both sides.
    private func measure(_ pieces: [Piece], in metal: inout NetMetal) {
        var open: [(layer: Int, region: Rect)] = [], parts: [Line: [(low: Int64, high: Int64)]] = [:]
        for piece in pieces {
            let isHorizontal = graph.layers[piece.layer].isHorizontal, rect = piece.rect
            parts[Line(layer: piece.layer, low: isHorizontal ? rect.y0 : rect.x0), default: []].append(isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1))
        }
        for wire in metal.wires where wire.role == nil {
            guard let side = side(of: wire) else {
                if let layer = rules.layerIndex(wire.layer) { open.append((layer, wire.rect)) }
                continue
            }
            let index = side.lines[0].layer, layer = graph.layers[index], across = layer.isHorizontal ? wire.from.y : wire.from.x
            // The pieces on one line do not overlap.
            var covered: [(low: Int64, high: Int64)] = []
            for first in parts[side.lines[0]] ?? [] {
                for second in parts[side.lines[1]] ?? [] {
                    let low = max(first.low, second.low, side.ends.low), high = min(first.high, second.high, side.ends.high)
                    if high > low { covered.append((low, high)) }
                }
            }
            metal.shielded += covered.reduce(0) { $0 + $1.high - $1.low }
            var at = side.ends.low
            func add(to end: Int64) { if end > at { open.append((layer.process, graph.metal(index, across: across, from: at, to: end, width: 2))) } }
            for part in covered.sorted(by: { $0 < $1 }) {
                add(to: part.low)
                at = part.high
            }
            add(to: side.ends.high)
        }
        if let least = rule.profile.rule.shield?.coveragePPM, metal.shielded.multipliedFullWidth(by: 1_000_000) < metal.shieldable.multipliedFullWidth(by: least) { metal.uncovered = open }
    }

    private func shape(_ rect: Rect) -> MetalStore.Shape { .init(rect: rect, net: net, width: rect.shortSide, statedSpacing: nil, instance: -1) }

    /// Returns the parts of a strip beside a wire that are large enough and keep their distance to fixed metal and to the metal of the net.
    private func freeParts(on layer: TrackGraph.Layer, from low: Int64, to high: Int64, across: (Int64, Int64), _ present: Metal) -> [(low: Int64, high: Int64)] {
        let strip = layer.isHorizontal ? Rect(low, across.0, high, across.1) : Rect(across.0, low, across.1, high), process = layer.process
        let values = rules.layers[process], width = across.1 - across.0, grid = max(1, rules.manufacturingGrid)
        var blocked: [(low: Int64, high: Int64)] = []
        for other in obstacles(near: strip, on: process, present) {
            let gap = strip.gap(to: other.rect), needed = MetalStore.spacing(shape(strip), other, on: values)
            guard gap.x * gap.x + gap.y * gap.y < needed * needed else { continue }
            let along = layer.isHorizontal ? (other.rect.x0, other.rect.x1) : (other.rect.y0, other.rect.y1)
            blocked.append((along.0 - needed, along.1 + needed))
        }
        var found: [(low: Int64, high: Int64)] = [], at = low
        let least = max(width, values.minimumWidth, ((values.minimumArea ?? 0) + width - 1) / width)
        func add(to end: Int64) {
            let start = (at + grid - 1).flooredMultiple(of: grid), end = end.flooredMultiple(of: grid)
            if end - start >= least { found.append((start, end)) }
        }
        for part in blocked.sorted(by: { $0 < $1 }) where part.high > at {
            add(to: min(part.low, high))
            at = part.high
        }
        add(to: high)
        return found
    }

    /// Returns fixed metal of all nets and the metal of this net that can be too close to a rectangle.
    private func obstacles(near rect: Rect, on layer: Int, _ present: Metal) -> [MetalStore.Shape] {
        let reach = rules.layers[layer].maximumSpacing + 1, near = rect.expanded(x: reach, y: reach)
        // A distance of other nets also counts.
        let fixed = store.shapes(touching: rect.expanded(x: store.largestSpacing(on: layer), y: store.largestSpacing(on: layer)), on: layer).map { store.shapes[Int($0)] }.filter(\.isFixed)
        return fixed + (present[layer] ?? []).filter { $0.rect.touches(near) }
    }

    // MARK: Joints

    /// Returns the vias that join a piece to the shapes of the grid that cross it.
    private func gridJoints(of piece: Piece, _ present: Metal) -> [(via: Int, at: Point)] {
        let process = graph.layers[piece.layer].process
        var found: [(via: Int, at: Point)] = [], present = present
        for layer in [process - 2, process + 2] where rules.layers.indices.contains(layer) && store.holds(layer) {
            let shapes = store.shapes(touching: piece.rect, on: layer).map { store.shapes[Int($0)] }.filter { $0.supply == rule.supply }
            for rect in Set(shapes.map(\.rect)).sorted() {
                guard let crossing = rect.intersection(piece.rect), crossing.width > 0, crossing.height > 0,
                      let joint = joint(in: crossing, between: piece, nil, present) else { continue }
                found.append(joint)
                add(joint, to: &present)
            }
        }
        return found
    }

    /// Returns the first listed via that fits at a place of a crossing. A place without metal of other nets goes first.
    ///
    /// The pad of a via can be wider than a piece. It then also fits with one edge on an edge of the piece.
    private func joint(in crossing: Rect, between piece: Piece, _ other: Piece?, _ present: Metal) -> (via: Int, at: Point)? {
        let grid = max(1, rules.manufacturingGrid), isHorizontal = graph.layers[piece.layer].isHorizontal
        /// Returns coordinates across a piece at which the pad of a via on its layer fits.
        func across(_ piece: Piece, _ via: ViaDefinition) -> [Int64] {
            let layer = graph.layers[piece.layer], name = rules.layers[layer.process].name
            guard let pad = [via.lower, via.upper].first(where: { $0.layer == name })?.rect else { return [] }
            let edges = layer.isHorizontal ? (piece.rect.y0, piece.rect.y1, pad.y0, pad.y1) : (piece.rect.x0, piece.rect.x1, pad.x0, pad.x1)
            return distinct([((edges.0 + edges.1) / 2).flooredMultiple(of: grid), edges.0 - edges.2, edges.1 - edges.3].filter { $0 % grid == 0 })
        }
        /// Returns coordinates along a piece within a crossing of the grid, the middle first.
        func along() -> [Int64] {
            let ends = isHorizontal ? (crossing.x0, crossing.x1) : (crossing.y0, crossing.y1), length = ends.1 - ends.0
            let middle = ((ends.0 + ends.1) / 2).flooredMultiple(of: grid), step = max(grid, (length / 8).flooredMultiple(of: grid))
            return [0, 1, -1, 2, -2, 3, -3].map { $0 * step }.filter { abs($0) * 2 <= length }.map { middle + $0 }
        }
        var second: (via: Int, at: Point)?
        for (index, via) in vias.enumerated() {
            let lines = across(piece, via), places = other.map { across($0, via) } ?? along()
            for place in places {
                for line in lines {
                    let joint = (via: index, at: isHorizontal ? Point(place, line) : Point(line, place))
                    switch fit(joint, piece, other, present) {
                    case .free: return joint
                    case .movable: second = second ?? joint
                    case .none: break
                    }
                }
            }
        }
        return second
    }

    private func distinct(_ values: [Int64]) -> [Int64] {
        values.enumerated().filter { !values[..<$0.offset].contains($0.element) }.map(\.element)
    }

    private enum Fit { case free, movable, none }

    /// Returns whether a via joins a piece to another one or to the grid and keeps all distances.
    private func fit(_ joint: (via: Int, at: Point), _ piece: Piece, _ other: Piece?, _ present: Metal) -> Fit {
        let process = graph.layers[piece.layer].process, names = Set([vias[joint.via].lower.layer, vias[joint.via].upper.layer])
        guard names.contains(rules.layers[process].name) else { return .none }
        if let other, !names.contains(rules.layers[graph.layers[other.layer].process].name) { return .none }
        var joinsGrid = other != nil, isFree = true
        let joined = [piece, other].compactMap { $0 }
        for (layer, rect) in parts(of: joint) {
            if rules.layers[layer].kind == .routing, layer != process, other == nil {
                guard isInGrid(rect, on: layer) else { return .none }
                joinsGrid = true
                continue
            }
            let shape = shape(rect), own = joined.filter { graph.layers[$0.layer].process == layer }.map(\.rect)
            guard store.isFreeOfFixedMetal(shape, on: layer) else { return .none }
            for near in obstacles(near: rect, on: layer, present) where !near.isFixed && !own.contains(near.rect) {
                let gap = rect.gap(to: near.rect), needed = MetalStore.spacing(shape, near, on: rules.layers[layer])
                if gap.x * gap.x + gap.y * gap.y < needed * needed { return .none }
            }
            isFree = isFree && store.isFree(shape, on: layer)
        }
        return joinsGrid ? (isFree ? .free : .movable) : .none
    }

    private func parts(of joint: (via: Int, at: Point)) -> [(layer: Int, rect: Rect)] {
        let via = vias[joint.via]
        let pads = [via.lower, via.upper].compactMap { pad in rules.layerIndex(pad.layer).map { (layer: $0, rect: pad.rect.offset(by: joint.at)) } }
        return pads + (rules.layerIndex(via.cutLayer).map { layer in via.cuts.map { (layer: layer, rect: $0.offset(by: joint.at)) } } ?? [])
    }

    private func add(_ joint: (via: Int, at: Point), to present: inout Metal) {
        for (layer, rect) in parts(of: joint) { present[layer, default: []].append(shape(rect)) }
    }

    /// Returns whether a shape of the grid covers a rectangle, so that the pad of a via adds no metal.
    private func isInGrid(_ rect: Rect, on layer: Int) -> Bool {
        store.shapes(touching: rect, on: layer).contains { store.shapes[Int($0)].supply == rule.supply && store.shapes[Int($0)].rect.contains(rect) }
    }
}

private extension Int64 {
    func flooredMultiple(of step: Int64) -> Int64 {
        let rest = self % step
        return self - (rest < 0 ? rest + step : rest)
    }
}
