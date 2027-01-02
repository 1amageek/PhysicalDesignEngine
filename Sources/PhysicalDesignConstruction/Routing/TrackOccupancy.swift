import PhysicalDesignModel

/// The parts of the track graph that metal blocks for other nets.
///
/// An element is an edge, a via or a jog of the graph. Fixed metal gives an element an owner, and
/// only that net can use it. Metal of routed nets is counted, so removing it restores the earlier state.
///
/// Each nondefault rule has its own marks. They hold for wires with the width, the distance and the shield of the rule.
/// A shield can have gaps, so fixed metal at its place does not close an element but counts like metal of a net.
struct TrackOccupancy {
    static let free: Int32 = -1
    static let closed: Int32 = -2

    let graph: TrackGraph
    private let rules: ProcessRules
    /// The via master that the search assumes above each layer.
    let vias: [ViaDefinition]
    /// The owner of each element of the graph.
    private(set) var owners: [Int32]
    private(set) var counts: [UInt16]
    private let profile: RuleProfile?
    private let pads: [(lower: Rect, upper: Rect, cuts: [Rect], cutLayer: Int)]

    init(graph: TrackGraph, vias: [ViaDefinition], rules: ProcessRules, profile: RuleProfile? = nil) {
        self.graph = graph
        self.profile = profile
        self.rules = rules
        self.vias = vias
        owners = Array(repeating: Self.free, count: graph.elementCount)
        counts = Array(repeating: 0, count: graph.elementCount)
        pads = vias.map { ($0.lower.rect, $0.upper.rect, $0.cuts, rules.layerIndex($0.cutLayer) ?? -1) }
    }

    /// Gives the elements around fixed metal to its net, or closes them.
    mutating func fix(_ shape: MetalStore.Shape, on layer: Int) {
        let net = shape.net
        var owners = self.owners
        self.owners = []
        if profile != nil { addShieldMarks(shape, on: layer, by: 1) }
        forEachElement(near: shape, on: layer) { element in
            if owners[element] == Self.free, net != MetalStore.noNet {
                owners[element] = net
            } else if owners[element] != net || net == MetalStore.noNet {
                owners[element] = Self.closed
            }
        }
        self.owners = owners
    }

    /// Returns whether fixed metal leaves a net at least one element at a node.
    func isOpen(_ node: Int, for net: Int32) -> Bool {
        let index = graph.layer(ofNode: node), layer = graph.layers[index], width = layer.positions.count
        let track = (node - layer.firstNode) / width, position = (node - layer.firstNode) % width
        func isUsable(_ element: Int) -> Bool { owners[element] == Self.free || owners[element] == net }
        if position + 1 < width, isUsable(node) { return true }
        if position > 0, isUsable(node - 1) { return true }
        if track + 1 < layer.tracks.count, isUsable(graph.firstJog + node) { return true }
        if track > 0, isUsable(graph.firstJog + node - width) { return true }
        let above = Int(layer.trackAbove[position]), below = Int(layer.trackBelow[position])
        if above >= 0, isUsable(graph.nodeCount + graph.via(above: index, track: track, upperTrack: above)) { return true }
        return below >= 0 && isUsable(graph.nodeCount + graph.via(above: index - 1, track: below, upperTrack: track))
    }

    mutating func add(_ shape: MetalStore.Shape, on layer: Int, by change: Int) {
        var counts = self.counts
        self.counts = []
        forEachElement(near: shape, on: layer) { counts[$0] = UInt16(Int(counts[$0]) + change) }
        self.counts = counts
        if profile != nil { addShieldMarks(shape, on: layer, by: change) }
    }

    /// Counts a shape for the edges whose shield it is too close to.
    private mutating func addShieldMarks(_ shape: MetalStore.Shape, on layer: Int, by change: Int) {
        var counts = self.counts
        self.counts = []
        forEachShieldedEdge(near: shape, on: layer) { counts[$0] = UInt16(Int(counts[$0]) + change) }
        self.counts = counts
    }

    /// Returns every element with metal on a layer that touches a rectangle.
    func elements(touching rect: Rect, on layer: Int) -> Set<Int> {
        var found: Set<Int> = []
        let shape = MetalStore.Shape(rect: rect, net: MetalStore.noNet, width: rect.shortSide, statedSpacing: 1, instance: -1)
        forEachElement(near: shape, on: layer, touchingOnly: true) { found.insert($0) }
        forEachShieldedEdge(near: shape, on: layer) { found.insert($0) }
        return found
    }

    /// Calls `body` with every element that is too close to `shape` for another net.
    private func forEachElement(near shape: MetalStore.Shape, on process: Int, touchingOnly: Bool = false, _ body: (Int) -> Void) {
        let rule = rules.layers[process]
        func spacing(_ width: Int64) -> Int64 {
            max(shape.clearance, shape.statedSpacing ?? max(1, rule.spacing(width: max(shape.width, width), parallelRunLength: shape.rect.longSide)))
        }
        for (index, layer) in graph.layers.enumerated() {
            if layer.process == process {
                let values = profile?.layers[index], width = values?.width ?? layer.width, half = width / 2, rest = width - half
                let needed = max(spacing(width), touchingOnly ? 0 : values?.spacing ?? 0)
                let across = layer.isHorizontal ? (shape.rect.y0, shape.rect.y1) : (shape.rect.x0, shape.rect.x1)
                let along = layer.isHorizontal ? (shape.rect.x0, shape.rect.x1) : (shape.rect.y0, shape.rect.y1)
                Self.forEach(layer.tracks, half: half, rest: rest, across, needed) { track, reach in
                    // An edge covers the metal from one node to the next with half a width beyond both.
                    let first = max(0, layer.positions.firstIndex(atLeast: along.0 - half - reach) - 1)
                    let last = min(layer.positions.count - 2, layer.positions.firstIndex(atLeast: along.1 + half + reach + 1) - 1)
                    guard first <= last else { return }
                    let base = layer.firstNode + track * layer.positions.count
                    for position in first...last { body(base + position) }
                }
                Self.forEach(layer.positions, half: half, rest: rest, along, needed) { position, reach in
                    let first = max(0, layer.tracks.firstIndex(atLeast: across.0 - half - reach) - 1)
                    let last = min(layer.tracks.count - 2, layer.tracks.firstIndex(atLeast: across.1 + half + reach + 1) - 1)
                    guard first <= last else { return }
                    let base = graph.firstJog + layer.firstNode + position
                    for track in first...last { body(base + track * layer.positions.count) }
                }
                if index < pads.count { forEachVia(index, pads[index].lower, near: shape.rect, spacing(pads[index].lower.shortSide), body) }
                if index > 0 { forEachVia(index - 1, pads[index - 1].upper, near: shape.rect, spacing(pads[index - 1].upper.shortSide), body) }
            } else if index < pads.count, pads[index].cutLayer == process {
                for cut in pads[index].cuts {
                    forEachVia(index, cut, near: shape.rect, shape.statedSpacing ?? max(1, rule.maximumSpacing), body)
                }
            }
        }
    }

    /// Calls `body` with each edge whose shield is too close to `shape`.
    private func forEachShieldedEdge(near shape: MetalStore.Shape, on process: Int, _ body: (Int) -> Void) {
        guard let profile, let index = graph.layers.firstIndex(where: { $0.process == process }), let values = profile.layers[index], let shield = values.shield else { return }
        let layer = graph.layers[index], half = values.width / 2 + shield.distance + shield.width
        let spacing = max(shape.clearance, shape.statedSpacing ?? max(1, rules.layers[process].spacing(width: max(shape.width, shield.width), parallelRunLength: shape.rect.longSide)))
        let across = layer.isHorizontal ? (shape.rect.y0, shape.rect.y1) : (shape.rect.x0, shape.rect.x1)
        let along = layer.isHorizontal ? (shape.rect.x0, shape.rect.x1) : (shape.rect.y0, shape.rect.y1)
        Self.forEach(layer.tracks, half: half, rest: half, across, spacing) { track, reach in
            let first = max(0, layer.positions.firstIndex(atLeast: along.0 - reach) - 1)
            let last = min(layer.positions.count - 2, layer.positions.firstIndex(atLeast: along.1 + reach + 1) - 1)
            guard first <= last else { return }
            for position in first...last { body(layer.firstNode + track * layer.positions.count + position) }
        }
    }

    /// Calls `body` with each via above a layer whose rectangle `part` is closer than `spacing` to `rect`.
    private func forEachVia(_ index: Int, _ part: Rect, near rect: Rect, _ spacing: Int64, _ body: (Int) -> Void) {
        let lower = graph.layers[index], upper = graph.layers[index + 1]
        let across = lower.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1), along = lower.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
        let partAcross = lower.isHorizontal ? (part.y0, part.y1) : (part.x0, part.x1)
        let partAlong = lower.isHorizontal ? (part.x0, part.x1) : (part.y0, part.y1)
        Self.forEach(lower.tracks, half: -partAcross.0, rest: partAcross.1, across, spacing) { track, reach in
            let first = upper.tracks.firstIndex(atLeast: along.0 - partAlong.1 - reach)
            let end = upper.tracks.firstIndex(atLeast: along.1 - partAlong.0 + reach + 1)
            guard first < end else { return }
            let base = graph.nodeCount + lower.firstVia + track * upper.tracks.count
            for crossing in first..<end { body(base + crossing) }
        }
    }

    /// Calls `body` with each track whose metal is closer than `spacing`, and the largest gap along it that is still too small.
    private static func forEach(_ tracks: [Int64], half: Int64, rest: Int64, _ across: (Int64, Int64), _ spacing: Int64,
                                _ body: (Int, Int64) -> Void) {
        var track = tracks.firstIndex(atLeast: across.0 - rest - spacing + 1)
        while track < tracks.count, tracks[track] - half - across.1 < spacing {
            let gap = max(0, across.0 - (tracks[track] + rest), tracks[track] - half - across.1)
            // The largest integer whose square stays below the rest of the squared distance.
            body(track, Int64((Double(spacing * spacing - gap * gap) - 0.5).squareRoot()))
            track += 1
        }
    }
}
