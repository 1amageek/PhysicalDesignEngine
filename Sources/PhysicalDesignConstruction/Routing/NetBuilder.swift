import PhysicalDesignModel

/// Turns the route of a net into wires, vias and patches that obey the rules of the net itself.
struct NetBuilder {
    let die: Rect
    let graph: TrackGraph
    let rules: ProcessRules
    let vias: [ViaDefinition]
    /// The index in `vias` of the master that the search assumed above each layer of the graph.
    let assumed: [Int]

    /// A straight piece of metal with the places at which something joins it.
    private struct Piece {
        var layer: Int
        /// The coordinate across the direction of the piece.
        var line: Int64
        var isCross: Bool
        var from: Int64
        var to: Int64
        var pads: [Rect]
        /// The places at which other pieces join.
        var ends: [Point]
    }

    /// A place on a piece at which a via, a pin or a crossing wire joins it.
    private struct Joint {
        var at: Int64
        var pad: Rect?
        /// The place that this piece shares with a crossing one.
        var end: Point?
    }

    private struct Place: Hashable {
        var layer: Int
        var at: Point
    }

    private struct Line: Hashable, Comparable {
        var layer: Int
        var isCross: Bool
        var line: Int64
        static func < (left: Line, right: Line) -> Bool { (left.layer, left.isCross ? 1 : 0, left.line) < (right.layer, right.isCross ? 1 : 0, right.line) }
    }

    /// - Parameter price: The price that the search gives to metal on a process layer.
    func metal(of route: NetRoute, net: Int32, _ rule: NetRule?, store: MetalStore, price: (Int, Rect) -> Int64) -> NetMetal {
        var metal = NetMetal(), spans: [Line: [(Int64, Int64)]] = [:], joints: [Line: [Joint]] = [:], placed: [(via: Int, at: Point)] = []
        func add(_ joint: Joint, _ layer: Int, across: Int64) { joints[Line(layer: layer, isCross: false, line: across), default: []].append(joint) }
        func cross(_ index: Int, at along: Int64, _ first: Int64, _ second: Int64) {
            let line = Line(layer: index, isCross: true, line: along)
            spans[line, default: []].append((min(first, second), max(first, second)))
            for across in [first, second] {
                let end = graph.point(index, across: across, at: along)
                joints[line, default: []].append(Joint(at: across, end: end))
                add(Joint(at: along, end: end), index, across: across)
            }
        }
        func run(_ index: Int, across: Int64, _ first: Int64, _ second: Int64) {
            if first != second { spans[Line(layer: index, isCross: false, line: across), default: []].append((min(first, second), max(first, second))) }
        }
        /// Returns the master at a place, which can differ from the one that the search assumed.
        func master(_ number: Int, _ at: Point) -> Int { route.masters[.init(cutLayer: vias[number].cutLayer, at: at)] ?? number }
        for element in route.elements {
            switch graph.element(element) {
            case .edge(let index, let track, let position):
                let positions = graph.layers[index].positions
                run(index, across: graph.layers[index].tracks[track], positions[position], positions[position + 1])
            case .jog(let index, let track, let position):
                cross(index, at: graph.layers[index].positions[position], graph.layers[index].tracks[track], graph.layers[index].tracks[track + 1])
            case .via(let index, let track, let upperTrack):
                let at = graph.point(ofVia: element - graph.nodeCount), number = master(assumed[index], at), master = vias[number]
                placed.append((number, at))
                add(Joint(at: graph.layers[index + 1].tracks[upperTrack], pad: master.lower.rect.offset(by: at)), index, across: graph.layers[index].tracks[track])
                add(Joint(at: graph.layers[index].tracks[track], pad: master.upper.rect.offset(by: at)), index + 1, across: graph.layers[index + 1].tracks[upperTrack])
            }
        }
        for exit in route.exits {
            let access = exit.access, leave = exit.leave, layer = graph.layers[access.layer]
            let landing = graph.layers[leave.layer].tracks[leave.track], node = graph.layers[leave.layer].positions[leave.position]
            run(access.layer, across: access.across, access.at, leave.turn)
            if leave.layer == access.layer {
                if landing != access.across { cross(access.layer, at: leave.turn, access.across, landing) }
                run(access.layer, across: landing, leave.turn, node)
            } else {
                let at = graph.point(access.layer, across: access.across, at: leave.turn)
                let number = master(assumed[min(access.layer, leave.layer)], at), master = vias[number], isUp = leave.layer > access.layer
                placed.append((number, at))
                add(Joint(at: leave.turn, pad: (isUp ? master.lower : master.upper).rect.offset(by: at)), access.layer, across: access.across)
                add(Joint(at: access.across, pad: (isUp ? master.upper : master.lower).rect.offset(by: at)), leave.layer, across: landing)
                run(leave.layer, across: landing, access.across, node)
            }
            var pad: Rect?
            if !access.vias.isEmpty {
                let at = graph.point(access.layer, across: access.across, at: access.at)
                let number = master(access.vias[exit.choice], at), master = vias[number]
                placed.append((number, at))
                pad = (rules.layerIndex(master.upper.layer) == layer.process ? master.upper : master.lower).rect.offset(by: at)
            }
            add(Joint(at: access.at, pad: pad), access.layer, across: access.across)
        }
        for group in Self.connected(pieces(spans, joints)) { addWires(group, net: net, rule, store: store, price: price, to: &metal) }
        placed.sort { ($0.at, $0.via) < ($1.at, $1.via) }
        for (index, place) in placed.enumerated() where index == 0 || placed[index - 1] != place {
            metal.vias.append(.init(definition: vias[place.via].name, at: place.at))
        }
        close(&metal, placed: placed, net: net, store: store)
        if let rule, rule.supply >= 0 { ShieldBuilder(net: net, rule: rule, graph: graph, rules: rules, vias: vias, store: store).addShield(to: &metal) }
        return metal
    }

    private func pieces(_ spans: [Line: [(Int64, Int64)]], _ joints: [Line: [Joint]]) -> [Piece] {
        var pieces: [Piece] = []
        for line in Set(spans.keys).union(joints.keys).sorted() {
            var merged: [(Int64, Int64)] = []
            for span in (spans[line] ?? []).sorted(by: { $0 < $1 }) {
                if let last = merged.last, span.0 <= last.1 { merged[merged.count - 1].1 = max(last.1, span.1) } else { merged.append(span) }
            }
            // A wire ends where the last via, pin or crossing wire joins it.
            var rest = (joints[line] ?? []).sorted { $0.at < $1.at }
            func add(from low: Int64, to high: Int64) {
                let on = rest.filter { $0.at >= low && $0.at <= high }
                rest.removeAll { $0.at >= low && $0.at <= high }
                guard let first = on.first, let last = on.last else { return }
                pieces.append(Piece(layer: line.layer, line: line.line, isCross: line.isCross, from: first.at, to: last.at,
                                    pads: on.compactMap(\.pad), ends: on.compactMap(\.end)))
            }
            for span in merged { add(from: span.0, to: span.1) }
            while let joint = rest.first { add(from: joint.at, to: joint.at) }
        }
        return pieces
    }

    /// Groups the pieces that crossing wires join.
    private static func connected(_ pieces: [Piece]) -> [[Piece]] {
        var sets = DisjointSet(count: pieces.count), owner: [Place: Int] = [:]
        for (index, piece) in pieces.enumerated() {
            for end in piece.ends {
                let place = Place(layer: piece.layer, at: end)
                if let other = owner[place] { sets.join(other, index) } else { owner[place] = index }
            }
        }
        var groups: [Int: [Piece]] = [:], order: [Int] = []
        for (index, piece) in pieces.enumerated() {
            let root = sets.find(index)
            if groups[root] == nil { order.append(root) }
            groups[root, default: []].append(piece)
        }
        return order.map { groups[$0] ?? [] }
    }

    /// Adds the wires of connected pieces, with one of them long enough for the least area of the layer.
    private func addWires(_ pieces: [Piece], net: Int32, _ netRule: NetRule?, store: MetalStore, price: (Int, Rect) -> Int64, to metal: inout NetMetal) {
        let index = pieces[0].layer, layer = graph.layers[index], process = layer.process, rule = rules.layers[process]
        let grid = max(1, rules.manufacturingGrid)
        func point(_ piece: Piece, _ at: Int64) -> Point {
            guard piece.isCross else { return graph.point(index, across: piece.line, at: at) }
            return layer.isHorizontal ? Point(piece.line, at) : Point(at, piece.line)
        }
        /// Returns the wires of a piece, which change their width at the surroundings of the pins.
        func wires(_ piece: Piece, _ from: Int64, _ to: Int64) -> [PhysicalState.Wire] {
            guard let netRule, let values = netRule.profile.layers[index] else {
                return [.init(layer: rule.name, from: point(piece, from), to: point(piece, to), width: layer.width, fromExtension: layer.width / 2, toExtension: layer.width / 2)]
            }
            let isAlongX = layer.isHorizontal != piece.isCross
            let zones = netRule.zones.filter { isAlongX ? $0.y0 <= piece.line && $0.y1 >= piece.line : $0.x0 <= piece.line && $0.x1 >= piece.line }
                .map { isAlongX ? (low: $0.x0, high: $0.x1) : (low: $0.y0, high: $0.y1) }
            var found: [PhysicalState.Wire] = [], at = from
            while at < to {
                let end = zones.filter { $0.low <= at && $0.high > at }.map(\.high).max()
                let next = min(to, end ?? zones.filter { $0.low > at && $0.high > $0.low }.map(\.low).min() ?? to), width = end == nil ? values.width : layer.width
                found.append(.init(layer: rule.name, from: point(piece, at), to: point(piece, next), width: width, fromExtension: at == from ? width / 2 : 0,
                                   toExtension: next == to ? width / 2 : 0, role: end == nil ? nil : .taper))
                at = next
            }
            return found
        }
        func rects(_ piece: Piece, _ from: Int64, _ to: Int64) -> [Rect] { wires(piece, from, to).map(\.rect) }
        var pieces = pieces
        let base = pieces.flatMap { $0.pads + ($0.from < $0.to ? rects($0, $0.from, $0.to) : []) }
        guard !base.isEmpty else { return }
        if let least = rule.minimumArea, base.reduce(0, { max($0, $1.area) }) < least {
            let near = base.dropFirst().reduce(base[0]) { $0.union($1) }
            // A pin on this layer belongs to the same metal.
            let pins = store.shapes(touching: near, on: process).map { store.shapes[Int($0)] }.filter { $0.net == net && $0.instance >= 0 }
            let present = base + pins.map(\.rect)
            if LocalMetal(present).area < least {
                /// Returns the ends of a piece that is extended until the area suffices.
                func extended(_ piece: Piece, _ isForward: Bool, _ isBackward: Bool) -> (Int64, Int64) {
                    var low = piece.from, high = piece.to
                    while true {
                        let missing = least - LocalMetal(present + rects(piece, low, high)).area
                        guard missing > 0 else { return (low, high) }
                        let step = (missing + layer.width * grid - 1) / (layer.width * grid) * grid
                        if isForward && isBackward {
                            let half = max(grid, step / 2 / grid * grid)
                            low -= half
                            high += half
                        } else if isForward { high += step } else { low -= step }
                    }
                }
                var choices: [(piece: Int, ends: (Int64, Int64))] = []
                for (number, piece) in pieces.enumerated() where !piece.isCross {
                    for direction in [(true, false), (false, true), (true, true)] { choices.append((number, extended(piece, direction.0, direction.1))) }
                }
                func metalRects(_ choice: (piece: Int, ends: (Int64, Int64))) -> [Rect] { rects(pieces[choice.piece], choice.ends.0, choice.ends.1) }
                func total(_ choice: (piece: Int, ends: (Int64, Int64))) -> Int64 { metalRects(choice).reduce(0) { $0 + price(process, $1) } }
                let movable = choices.filter { metalRects($0).allSatisfy { !meetsFixed($0, net, process, store) } }
                // Without a free side the search moves this net or its neighbor.
                let free = movable.first { metalRects($0).allSatisfy { store.isFree(shape($0, net), on: process) } }
                let choice = free ?? movable.min { total($0) < total($1) } ?? choices[0]
                if movable.isEmpty { metal.faults += metalRects(choice).map { (process, $0) } }
                (pieces[choice.piece].from, pieces[choice.piece].to) = choice.ends
            }
        }
        for piece in pieces where piece.from < piece.to {
            for wire in wires(piece, piece.from, piece.to) {
                metal.wires.append(wire)
                guard let values = netRule?.profile.layers[index], wire.role == nil else { continue }
                var shape = shape(wire.rect, net)
                shape.clearance = values.spacing
                metal.surroundings.append((process, shape))
            }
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
            let additions = Self.fillers(own, pins: pins, rule: rule, grid: max(1, rules.manufacturingGrid))
            if additions.isEmpty { break }
            own += additions
            metal.patches += additions.map { LayerRect(rule.name, $0) }
        }
        for gap in Self.gaps(own, pins: pins, rule: rule) { metal.faults.append((layer, gap.region)) }
        for neck in Self.necks(own, pins: pins, rule: rule) { metal.faults.append((layer, neck)) }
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

    /// Returns the parts of the metal that are narrower than the layer allows.
    private static func necks(_ own: [Rect], pins: [Rect], rule: ProcessRules.Layer) -> [Rect] {
        let pieces = LocalMetal(own + pins).maximalRects
        return pieces.filter { piece in
            guard piece.shortSide < rule.minimumWidth, own.contains(where: { $0.overlaps(piece) }) else { return false }
            return RectCover.width(across: piece, in: pieces.filter { $0.touches(piece) }).map { $0 < rule.minimumWidth } ?? false
        }
    }

    /// Returns metal that closes the gaps of a group and widens its necks.
    private static func fillers(_ own: [Rect], pins: [Rect], rule: ProcessRules.Layer, grid: Int64) -> [Rect] {
        var found: Set<Rect> = []
        /// Returns what each side lacks for the least width.
        func side(_ present: Int64) -> Int64 { (max(0, rule.minimumWidth - present) + 2 * grid - 1) / (2 * grid) * grid }
        for gap in gaps(own, pins: pins, rule: rule) {
            // The filler covers the space and is at least as wide as a wire.
            let region = gap.region, x = side(region.width), y = side(region.height)
            let isAcross = gap.first.gap(to: gap.second).x > 0, isAlong = gap.first.gap(to: gap.second).y > 0
            found.insert(region.expanded(x: isAlong && !isAcross ? x : isAcross && isAlong ? rule.minimumWidth : 0,
                                         y: isAcross && !isAlong ? y : isAcross && isAlong ? rule.minimumWidth : 0))
        }
        for neck in necks(own, pins: pins, rule: rule) { found.insert(neck.expanded(x: side(neck.width), y: side(neck.height))) }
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
