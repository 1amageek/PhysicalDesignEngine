import PhysicalDesignModel

/// Evaluates conductor rules, shorts and connectivity.
struct ConductorChecks {
    /// Shapes of one net on one layer that share edges or areas.
    struct Component {
        let layer: Int
        let net: Int
        let metal: MergedMetal
        let isConstructed: Bool
        let condition: ProcessRules.Master.SpacingCondition?
    }

    let rules: ProcessRules
    let conductors: ConductorSet
    let budget: ExecutionBudget
    let limit: Int
    let indices: [SpatialIndex]
    private(set) var components: [Component] = []
    /// Component of each shape of each layer.
    private(set) var membership: [[Int]] = []
    /// The maximal rectangles of all components of each layer, and the component of each one.
    private(set) var pieces: [(index: SpatialIndex, owners: [Int])] = []
    private var shorts: ViolationLog

    init(_ conductors: ConductorSet, rules: ProcessRules, limit: Int, budget: ExecutionBudget) throws {
        self.rules = rules
        self.conductors = conductors
        self.budget = budget
        self.limit = limit
        indices = conductors.shapes.map { SpatialIndex($0.map(\.rect)) }
        shorts = ViolationLog(limit: limit)
        for layer in conductors.shapes.indices {
            let first = components.count
            try join(layer)
            var index = SpatialIndex(), owners: [Int] = []
            for number in first..<components.count {
                try budget.spend(components[number].metal.maximalRects.count)
                for rect in components[number].metal.maximalRects {
                    index.insert(rect)
                    owners.append(number)
                }
            }
            pieces.append((index, owners))
        }
    }

    /// Joins connected shapes of one net and reports touching shapes of different nets.
    ///
    /// Current does not pass through a single point, so shapes that share only a corner stay apart.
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
                    guard let shared = shape.rect.intersection(other.rect), shared.width > 0 || shared.height > 0 else { continue }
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
            try budget.spend(group.count)
            // Obstructions keep their drawn shapes: their union has no width of its own. Cuts have no union.
            let isDrawn = shapes[root].net == ConductorSet.noNet || rules.layers[layer].kind == .cut
            let rects = Array(Set(group.map { shapes[$0].rect })).sorted()
            let metal = try isDrawn ? MergedMetal(drawn: rects) : MergedMetal(rects, budget: budget)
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
        let pin = indices[layer].indices(touching: region).map { conductors.shapes[layer][$0] }.filter { shape in
            shape.source == .pin && shape.instance == obstruction.instance && shape.net == metal.net
        }
        return !RectCover.contains(region, in: pin.map(\.rect))
    }

    func shortOutcome() -> CheckOutcome {
        shorts.outcome(.shorts, scope: "Constructed metal against all metal, and pins of different cells",
                       source: "connectivity", absent: "The state contains no constructed metal.")
    }

    // MARK: Connectivity

    /// Returns a representative for each component and terminal; equal values are connected.
    func connectivity() throws -> (components: [Int], terminals: [Int], componentOf: (Int, Int) -> Int) {
        let offset = components.count
        var sets = DisjointSet(count: offset + conductors.terminals.count)
        for (layer, shapes) in conductors.shapes.enumerated() {
            try budget.spend(shapes.count)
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
    func size(of component: Int) -> (area: Int64, perimeter: Int64) {
        (components[component].metal.area, components[component].metal.perimeter)
    }

    /// Returns the maximal rectangles of one component that touch a region.
    func metal(of component: Int, touching region: Rect) throws -> [Rect] {
        let pieces = pieces[components[component].layer]
        let near = pieces.index.indices(touching: region)
        try budget.spend(near.count)
        return near.filter { pieces.owners[$0] == component }.map { pieces.index.rects[$0] }
    }
}
