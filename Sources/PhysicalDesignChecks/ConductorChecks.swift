import PhysicalDesignModel

/// Evaluates conductor rules, shorts and connectivity.
struct ConductorChecks {
    /// Touching shapes of one net on one layer.
    private struct Component {
        let layer: Int
        let net: Int
        let metal: MergedMetal
        let isConstructed: Bool
    }

    private let rules: ProcessRules
    private let conductors: ConductorSet
    private let budget: ExecutionBudget
    private let limit: Int
    private let indices: [SpatialIndex]
    private var components: [Component] = []
    /// Component of each shape of each layer.
    private var membership: [[Int]] = []
    private var shorts: ViolationLog

    init(_ conductors: ConductorSet, rules: ProcessRules, limit: Int, budget: ExecutionBudget) throws {
        self.rules = rules
        self.conductors = conductors
        self.budget = budget
        self.limit = limit
        indices = conductors.shapes.map { SpatialIndex($0.map(\.rect)) }
        shorts = ViolationLog(limit: limit)
        for layer in conductors.shapes.indices { try join(layer) }
    }

    /// Joins touching shapes of one net and reports touching shapes of different nets.
    private mutating func join(_ layer: Int) throws {
        let shapes = conductors.shapes[layer]
        var sets = DisjointSet(count: shapes.count)
        for (first, shape) in shapes.enumerated() {
            let touching = indices[layer].indices(touching: shape.rect)
            try budget.spend(touching.count)
            if shape.source == .constructed { shorts.checkedObjects += 1 }
            for second in touching where second > first {
                let other = shapes[second]
                if shape.net == other.net {
                    sets.join(first, second)
                } else if isShort(shape, other, layer: layer) {
                    shorts.add(.init(rule: "touch", objects: [conductors.name(of: shape.net), conductors.name(of: other.net)],
                                     layer: rules.layers[layer].name, region: shape.rect.intersection(other.rect)))
                }
            }
        }
        var members: [Int: [Int]] = [:]
        var order: [Int] = []
        for index in shapes.indices {
            let root = sets.find(index)
            if members[root] == nil { order.append(root) }
            members[root, default: []].append(index)
        }
        var component = [Int](repeating: 0, count: shapes.count)
        for root in order {
            guard let group = members[root] else { continue }
            for index in group { component[index] = components.count }
            let isConstructed = group.contains { shapes[$0].source == .constructed }
            let isObstruction = shapes[root].net == ConductorSet.noNet
            // Obstructions keep their drawn shapes: their union has no width of its own.
            let rects = Array(Set(group.map { shapes[$0].rect })).sorted()
            let metal = try isConstructed && !isObstruction
                ? MergedMetal(rects, budget: budget) : MergedMetal(drawn: rects)
            components.append(Component(layer: layer, net: shapes[root].net, metal: metal, isConstructed: isConstructed))
        }
        membership.append(component)
    }

    private func isShort(_ first: ConductorSet.Shape, _ second: ConductorSet.Shape, layer: Int) -> Bool {
        if first.source != .constructed, second.source != .constructed {
            // The library owner guarantees shapes inside one cell and between abutted obstructions.
            return first.source == .pin && second.source == .pin && first.instance != second.instance
        }
        guard first.source == .obstruction || second.source == .obstruction else { return true }
        let obstruction = first.source == .obstruction ? first : second
        let metal = first.source == .obstruction ? second : first
        guard obstruction.instance >= 0, let region = first.rect.intersection(second.rect) else { return true }
        // Metal that enters an obstruction only where the pin of its own net lies uses the pin.
        return !indices[layer].indices(touching: region).contains { index in
            let shape = conductors.shapes[layer][index]
            return shape.source == .pin && shape.instance == obstruction.instance && shape.net == metal.net
                && shape.rect.contains(region)
        }
    }

    func shortOutcome() -> CheckOutcome {
        shorts.outcome(.shorts, scope: "Constructed metal against all metal, and pins of different cells",
                       source: "connectivity", absent: "The state contains no constructed metal.")
    }

    // MARK: Metal rules

    func widthOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        for component in components where component.isConstructed && component.net != ConductorSet.noNet {
            let layer = rules.layers[component.layer]
            guard layer.kind == .routing else { continue }
            try budget.spend(component.metal.maximalRects.count)
            log.checkedObjects += 1
            let name = [conductors.name(of: component.net)]
            let wide = component.metal.maximalRects.filter { $0.shortSide >= layer.minimumWidth }
            for rect in component.metal.maximalRects {
                if rect.shortSide < layer.minimumWidth, !Self.isCovered(rect, by: wide) {
                    log.add(.init(rule: "minimumWidth", objects: name, layer: layer.name, region: rect,
                                  measured: rect.shortSide, required: layer.minimumWidth))
                }
                if let maximum = layer.maximumWidth, rect.shortSide > maximum {
                    log.add(.init(rule: "maximumWidth", objects: name, layer: layer.name, region: rect,
                                  measured: rect.shortSide, required: maximum))
                }
            }
            // Two wide parts that meet in a corner smaller than the width form a neck.
            for (index, first) in wide.enumerated() {
                for second in wide[(index + 1)...] {
                    guard let neck = first.intersection(second),
                          neck.width * neck.width + neck.height * neck.height < layer.minimumWidth * layer.minimumWidth,
                          !wide.contains(where: { $0 != first && $0 != second && $0.contains(neck) }) else { continue }
                    log.add(.init(rule: "minimumWidth", objects: name, layer: layer.name, region: neck,
                                  measured: neck.longSide, required: layer.minimumWidth))
                }
            }
        }
        return log.outcome(.wireWidth, scope: "Merged metal that contains constructed shapes", source: "LAYER WIDTH")
    }

    func spacingOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        for layerIndex in rules.layers.indices where rules.layers[layerIndex].kind == .routing {
            let layer = rules.layers[layerIndex]
            var rects: [Rect] = [], owners: [Int] = []
            for (index, component) in components.enumerated() where component.layer == layerIndex {
                rects.append(contentsOf: component.metal.maximalRects)
                owners.append(contentsOf: repeatElement(index, count: component.metal.maximalRects.count))
            }
            let index = SpatialIndex(rects)
            let reach = layer.maximumSpacing
            for (first, rect) in rects.enumerated() where components[owners[first]].isConstructed {
                log.checkedObjects += 1
                let near = index.indices(touching: rect.expanded(x: reach, y: reach))
                try budget.spend(near.count)
                for second in near where second != first {
                    let other = components[owners[second]]
                    // Each pair of constructed shapes is seen twice; keep the first visit.
                    if other.isConstructed, second < first { continue }
                    if rect.touches(rects[second]) { continue }
                    let gap = rect.gap(to: rects[second])
                    let run = gap.x > 0 && gap.y > 0 ? 0
                        : gap.x > 0 ? min(rect.y1, rects[second].y1) - max(rect.y0, rects[second].y0)
                        : min(rect.x1, rects[second].x1) - max(rect.x0, rects[second].x0)
                    let required = layer.spacing(width: max(rect.shortSide, rects[second].shortSide), parallelRunLength: run)
                    guard gap.x * gap.x + gap.y * gap.y < required * required else { continue }
                    let between = Self.region(between: rect, rects[second])
                    if owners[first] == owners[second],
                       Self.isCovered(between, by: components[owners[first]].metal.maximalRects) { continue }
                    log.add(.init(rule: "spacing",
                                  objects: [conductors.name(of: components[owners[first]].net), conductors.name(of: other.net)],
                                  layer: layer.name, region: between, measured: max(gap.x, gap.y), required: required))
                }
            }
        }
        return log.outcome(.metalSpacing,
                           scope: "Constructed metal against all metal; spacing between cell abstracts is not evaluated",
                           source: "LAYER SPACING, SPACINGTABLE")
    }

    func areaOutcomes() throws -> [CheckOutcome] {
        var area = ViolationLog(limit: limit), enclosed = ViolationLog(limit: limit)
        for component in components where component.isConstructed && component.net != ConductorSet.noNet {
            let layer = rules.layers[component.layer]
            guard layer.kind == .routing else { continue }
            try budget.spend()
            let name = [conductors.name(of: component.net)]
            if let minimum = layer.minimumArea {
                area.checkedObjects += 1
                if component.metal.area < minimum {
                    area.add(.init(rule: "minimumArea", objects: name, layer: layer.name,
                                   region: component.metal.maximalRects.first, measured: component.metal.area, required: minimum))
                }
            }
            if let minimum = layer.minimumEnclosedArea {
                enclosed.checkedObjects += component.metal.holes.count
                for hole in component.metal.holes where hole.area < minimum {
                    enclosed.add(.init(rule: "minimumEnclosedArea", objects: name, layer: layer.name, region: hole.box,
                                       measured: hole.area, required: minimum))
                }
            }
        }
        return [area.outcome(.metalArea, scope: "Merged metal that contains constructed shapes", source: "LAYER AREA"),
                enclosed.outcome(.enclosedArea, scope: "Holes in merged metal", source: "LAYER MINENCLOSEDAREA",
                                 absent: "No merged metal has a hole.")]
    }

    // MARK: Cuts

    func cutOutcomes() throws -> [CheckOutcome] {
        var size = ViolationLog(limit: limit), spacing = ViolationLog(limit: limit), enclosure = ViolationLog(limit: limit)
        let index = SpatialIndex(conductors.cuts.map(\.rect))
        for (first, cut) in conductors.cuts.enumerated() {
            let layer = rules.layers[cut.layer]
            let name = [conductors.name(of: cut.net)]
            size.checkedObjects += 1
            if layer.width > 0, cut.rect.width != layer.width || cut.rect.height != layer.width {
                size.add(.init(rule: "cutSize", objects: name, layer: layer.name, region: cut.rect,
                               measured: cut.rect.shortSide, required: layer.width))
            }
            let required = layer.maximumSpacing
            if required > 0 {
                spacing.checkedObjects += 1
                let near = index.indices(touching: cut.rect.expanded(x: required, y: required))
                try budget.spend(near.count)
                for second in near where second > first && conductors.cuts[second].layer == cut.layer {
                    let other = conductors.cuts[second]
                    if other.rect == cut.rect, other.net == cut.net { continue }
                    let gap = cut.rect.gap(to: other.rect)
                    if gap.x * gap.x + gap.y * gap.y < required * required {
                        spacing.add(.init(rule: "cutSpacing", objects: name + [conductors.name(of: other.net)],
                                          layer: layer.name, region: cut.rect.union(other.rect),
                                          measured: max(gap.x, gap.y), required: required))
                    }
                }
            }
            for (side, metal) in [(ProcessRules.Layer.Enclosure.Side.below, cut.lower), (.above, cut.upper)] {
                let alternatives = layer.enclosures.filter { $0.side == side }
                enclosure.checkedObjects += 1
                let surrounding = maximalRects(around: cut.rect, layer: metal, net: cut.net)
                try budget.spend(surrounding.count)
                let needed = alternatives.isEmpty ? [ProcessRules.Layer.Enclosure(side: side, first: 0, second: 0)] : alternatives
                let isEnclosed = needed.contains { rule in
                    let first = cut.rect.expanded(x: rule.first, y: rule.second)
                    let second = cut.rect.expanded(x: rule.second, y: rule.first)
                    return surrounding.contains { $0.contains(first) || $0.contains(second) }
                }
                if !isEnclosed {
                    let best = surrounding.filter { $0.contains(cut.rect) }.map { rect in
                        min(cut.rect.x0 - rect.x0, rect.x1 - cut.rect.x1, cut.rect.y0 - rect.y0, rect.y1 - cut.rect.y1)
                    }.max()
                    enclosure.add(.init(rule: "\(side.rawValue)Enclosure", objects: name, layer: rules.layers[metal].name,
                                        region: cut.rect, measured: best,
                                        required: needed.map { min($0.first, $0.second) }.min()))
                }
            }
        }
        let absent = "The state contains no constructed via."
        return [size.outcome(.cutSize, scope: "Cuts of constructed vias", source: "LAYER WIDTH of cut layers", absent: absent),
                spacing.outcome(.cutSpacing, scope: "Cuts of constructed vias; cuts inside cells are not in their abstracts",
                                source: "LAYER SPACING of cut layers", absent: absent),
                enclosure.outcome(.cutEnclosure, scope: "Merged metal around constructed cuts", source: "LAYER ENCLOSURE",
                                  absent: absent)]
    }

    private func maximalRects(around rect: Rect, layer: Int, net: Int) -> [Rect] {
        var seen: Set<Int> = []
        var result: [Rect] = []
        for shape in indices[layer].indices(touching: rect) where conductors.shapes[layer][shape].net == net {
            let component = membership[layer][shape]
            if seen.insert(component).inserted {
                result.append(contentsOf: components[component].metal.maximalRects.filter { $0.touches(rect) })
            }
        }
        return result
    }

    // MARK: Connectivity

    /// Returns a representative for each component and terminal; equal values are connected.
    func connectivity() throws -> (components: [Int], terminals: [Int], componentOf: (Int, Int) -> Int) {
        let offset = components.count
        var sets = DisjointSet(count: offset + conductors.terminals.count)
        for (layer, shapes) in conductors.shapes.enumerated() {
            for (index, shape) in shapes.enumerated() where shape.terminal >= 0 {
                sets.join(membership[layer][index], offset + shape.terminal)
            }
        }
        for cut in conductors.cuts {
            try budget.spend()
            var joined: Int?
            for layer in [cut.lower, cut.upper] {
                for shape in indices[layer].indices(touching: cut.rect) where conductors.shapes[layer][shape].net == cut.net
                    && conductors.shapes[layer][shape].rect.overlaps(cut.rect) {
                    let component = membership[layer][shape]
                    if let joined { sets.join(joined, component) } else { joined = component }
                }
            }
        }
        let membership = membership
        return ((0..<offset).map { sets.find($0) }, conductors.terminals.indices.map { sets.find(offset + $0) },
                { layer, shape in membership[layer][shape] })
    }

    // MARK: Regions

    /// The region that separates two rectangles.
    static func region(between first: Rect, _ second: Rect) -> Rect {
        let x = first.x1 < second.x0 ? (first.x1, second.x0) : second.x1 < first.x0 ? (second.x1, first.x0)
            : (max(first.x0, second.x0), min(first.x1, second.x1))
        let y = first.y1 < second.y0 ? (first.y1, second.y0) : second.y1 < first.y0 ? (second.y1, first.y0)
            : (max(first.y0, second.y0), min(first.y1, second.y1))
        return Rect(x.0, y.0, x.1, y.1)
    }

    /// Returns whether the union of `cover` contains `rect`.
    static func isCovered(_ rect: Rect, by cover: [Rect]) -> Bool {
        guard rect.width > 0, rect.height > 0 else {
            return cover.contains { $0.contains(rect) }
        }
        var remaining = [rect]
        for piece in cover where piece.overlaps(rect) {
            var next: [Rect] = []
            for part in remaining {
                guard let shared = part.intersection(piece), shared.width > 0, shared.height > 0 else {
                    next.append(part)
                    continue
                }
                if part.x0 < shared.x0 { next.append(Rect(part.x0, part.y0, shared.x0, part.y1)) }
                if shared.x1 < part.x1 { next.append(Rect(shared.x1, part.y0, part.x1, part.y1)) }
                if part.y0 < shared.y0 { next.append(Rect(shared.x0, part.y0, shared.x1, shared.y0)) }
                if shared.y1 < part.y1 { next.append(Rect(shared.x0, shared.y1, shared.x1, part.y1)) }
            }
            remaining = next
            if remaining.isEmpty { return true }
        }
        return remaining.isEmpty
    }
}
