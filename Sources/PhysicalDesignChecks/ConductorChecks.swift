import PhysicalDesignModel

/// Evaluates conductor rules, shorts and connectivity.
struct ConductorChecks {
    /// Touching shapes of one net on one layer.
    private struct Component {
        let layer: Int
        let net: Int
        let metal: MergedMetal
        let isConstructed: Bool
        let condition: ProcessRules.Master.SpacingCondition?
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
                if shape.net == other.net, shape.condition == other.condition {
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
            components.append(Component(layer: layer, net: shapes[root].net, metal: metal, isConstructed: isConstructed,
                                        condition: shapes[root].condition))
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
            for rect in component.metal.maximalRects {
                if rect.shortSide < layer.minimumWidth {
                    try budget.spend(component.metal.maximalRects.count)
                    if let width = Self.width(across: rect, in: component.metal.maximalRects), width < layer.minimumWidth {
                        log.add(.init(rule: "minimumWidth", objects: name, layer: layer.name, region: rect,
                                      measured: width, required: layer.minimumWidth))
                    }
                }
                if let maximum = layer.maximumWidth, rect.shortSide > maximum {
                    log.add(.init(rule: "maximumWidth", objects: name, layer: layer.name, region: rect,
                                  measured: rect.shortSide, required: maximum))
                }
            }
        }
        return log.outcome(.wireWidth, scope: "Merged metal that contains constructed shapes", source: "LAYER WIDTH")
    }

    /// Returns the smallest distance through a maximal rectangle between two opposite edges of its metal, rounded down.
    ///
    /// Edges that do not face each other are measured between their ends. Any two edges that are
    /// closer than a limit bound a maximal rectangle that is narrower than the limit.
    private static func width(across rect: Rect, in metal: [Rect]) -> Int64? {
        /// The parts of a side with no metal behind them.
        func edges(_ low: Int64, _ high: Int64, _ behind: [(Int64, Int64)]) -> [(low: Int64, high: Int64)] {
            var result: [(low: Int64, high: Int64)] = [], start = low
            for part in behind.sorted(by: { $0 < $1 }) where part.1 > start {
                if part.0 > start { result.append((start, min(part.0, high))) }
                start = max(start, part.1)
                if start >= high { return result }
            }
            result.append((start, high))
            return result
        }
        func distance(_ extent: Int64, _ first: [(low: Int64, high: Int64)], _ second: [(low: Int64, high: Int64)]) -> Int64? {
            var best: Int64?
            for one in first {
                for other in second {
                    let offset = max(0, one.low - other.high, other.low - one.high)
                    best = min(best ?? .max, extent * extent + offset * offset)
                }
            }
            return best
        }
        let across = metal.filter { $0.y0 < rect.y1 && $0.y1 > rect.y0 }, along = metal.filter { $0.x0 < rect.x1 && $0.x1 > rect.x0 }
        let horizontal = distance(rect.width, edges(rect.y0, rect.y1, across.filter { $0.x0 < rect.x0 && $0.x1 >= rect.x0 }.map { ($0.y0, $0.y1) }),
                                  edges(rect.y0, rect.y1, across.filter { $0.x0 <= rect.x1 && $0.x1 > rect.x1 }.map { ($0.y0, $0.y1) }))
        let vertical = distance(rect.height, edges(rect.x0, rect.x1, along.filter { $0.y0 < rect.y0 && $0.y1 >= rect.y0 }.map { ($0.x0, $0.x1) }),
                                edges(rect.x0, rect.x1, along.filter { $0.y0 <= rect.y1 && $0.y1 > rect.y1 }.map { ($0.x0, $0.x1) }))
        guard let square = [horizontal, vertical].compactMap({ $0 }).min() else { return nil }
        var root = Int64(Double(square).squareRoot())
        while root * root > square { root -= 1 }
        while (root + 1) * (root + 1) <= square { root += 1 }
        return root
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
            let conditions = Set(owners.compactMap { components[$0].condition })
            let reach = conditions.reduce(layer.maximumSpacing) { reach, condition in
                if case .minimumSpacing(let value) = condition { max(reach, value) } else { reach }
            }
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
                    // Only obstructions carry a condition, and the first shape is constructed metal.
                    let required = switch other.condition {
                    case .minimumSpacing(let value): value
                    case .effectiveWidth(let width): layer.spacing(width: max(rect.shortSide, width), parallelRunLength: run)
                    case nil: layer.spacing(width: max(rect.shortSide, rects[second].shortSide), parallelRunLength: run)
                    }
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
                           source: "LAYER SPACING, SPACINGTABLE, OBS LAYER SPACING, DESIGNRULEWIDTH")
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
            let adjacent = layer.adjacentCutSpacing
            let reach = max(layer.maximumSpacing, adjacent?.spacing ?? 0, adjacent?.within ?? 0)
            if reach > 0 {
                spacing.checkedObjects += 1
                let near = index.indices(touching: cut.rect.expanded(x: reach, y: reach))
                try budget.spend(near.count)
                // Vias stacked at one place describe one cut.
                var seen: Set<Rect> = [cut.rect]
                let others = near.filter { second in
                    second != first && conductors.cuts[second].layer == cut.layer
                        && (conductors.cuts[second].net != cut.net || seen.insert(conductors.cuts[second].rect).inserted)
                }
                let gaps = others.map { second in
                    let gap = cut.rect.gap(to: conductors.cuts[second].rect)
                    return (index: second, gap: gap, square: gap.x * gap.x + gap.y * gap.y)
                }
                let isCrowded = adjacent.map { rule in gaps.count { $0.square < rule.within * rule.within } >= rule.count } ?? false
                let crowded = isCrowded ? adjacent?.spacing ?? 0 : 0
                for (second, gap, square) in gaps {
                    let other = conductors.cuts[second]
                    // The unconditional rule belongs to the pair, the crowded one to this cut.
                    let required = max(second > first ? layer.maximumSpacing : 0, crowded)
                    if square < required * required {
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
                                source: "LAYER SPACING of cut layers, ADJACENTCUTS", absent: absent),
                enclosure.outcome(.cutEnclosure, scope: "Merged metal around constructed cuts", source: "LAYER ENCLOSURE",
                                  absent: absent)]
    }

    /// Counts the cuts of each via that touches wide metal.
    ///
    /// Two vias that lie side by side do not count together, because the rule states the cuts of one via.
    func cutCountOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        var vias: [[ConductorSet.Cut]] = Array(repeating: [], count: conductors.viaCount)
        for cut in conductors.cuts { vias[cut.via].append(cut) }
        for cuts in vias {
            guard let first = cuts.first else { continue }
            // The via reaches its lower metal from above and its upper metal from below.
            for (metal, side) in [(first.lower, ProcessRules.Layer.Enclosure.Side.above), (first.upper, .below)] {
                let applicable = rules.layers[metal].wideMetalCuts.filter { $0.side == nil || $0.side == side }
                guard !applicable.isEmpty else { continue }
                log.checkedObjects += 1
                var width: Int64 = 0
                for cut in cuts {
                    let surrounding = maximalRects(around: cut.rect, layer: metal, net: cut.net)
                    try budget.spend(surrounding.count)
                    width = max(width, surrounding.filter { $0.overlaps(cut.rect) }.map(\.shortSide).max() ?? 0)
                }
                for rule in applicable where width > rule.width {
                    let count = try rule.within.map { try Self.largestGroup(of: cuts.map(\.rect), within: $0, budget: budget) } ?? cuts.count
                    guard count < rule.count else { continue }
                    log.add(.init(rule: "cutCount", objects: [conductors.name(of: first.net)], layer: rules.layers[metal].name,
                                  region: cuts.dropFirst().reduce(first.rect) { $0.union($1.rect) },
                                  measured: Int64(count), required: Int64(rule.count)))
                }
            }
        }
        return log.outcome(.cutCount, scope: "Cuts of each constructed via on wide metal", source: "LAYER MINIMUMCUT",
                           absent: "No constructed via touches a layer with this rule.")
    }

    /// Returns the size of the largest group of cuts that distances below `within` connect.
    private static func largestGroup(of cuts: [Rect], within: Int64, budget: ExecutionBudget) throws -> Int {
        let index = SpatialIndex(cuts)
        var sets = DisjointSet(count: cuts.count)
        for (first, cut) in cuts.enumerated() {
            let near = index.indices(touching: cut.expanded(x: within, y: within))
            try budget.spend(near.count)
            for second in near where second > first {
                let gap = cut.gap(to: cuts[second])
                if gap.x * gap.x + gap.y * gap.y < within * within { sets.join(first, second) }
            }
        }
        var sizes: [Int: Int] = [:]
        for cut in cuts.indices { sizes[sets.find(cut), default: 0] += 1 }
        return sizes.values.max() ?? 0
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
            let joined = components(on: cut.lower, under: cut) + components(on: cut.upper, under: cut)
            for component in joined.dropFirst() { sets.join(joined[0], component) }
        }
        let membership = membership
        return ((0..<offset).map { sets.find($0) }, conductors.terminals.indices.map { sets.find(offset + $0) },
                { layer, shape in membership[layer][shape] })
    }

    /// Returns the merged metal of the net of a cut that overlaps the cut on one layer.
    func components(on layer: Int, under cut: ConductorSet.Cut) -> [Int] {
        indices[layer].indices(touching: cut.rect).filter {
            conductors.shapes[layer][$0].net == cut.net && conductors.shapes[layer][$0].rect.overlaps(cut.rect)
        }.map { membership[layer][$0] }
    }

    var componentCount: Int { components.count }

    /// Returns the component of a shape.
    func component(of shape: Int, on layer: Int) -> Int { membership[layer][shape] }

    /// Returns area and edge length of a component.
    func size(of component: Int) throws -> (area: Int64, perimeter: Int64) {
        let metal = components[component].metal
        // Metal of cell abstracts alone was not merged, because no rule of the checks needs its union.
        let merged = components[component].isConstructed ? metal : try MergedMetal(metal.maximalRects, budget: budget)
        return (merged.area, merged.perimeter)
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
