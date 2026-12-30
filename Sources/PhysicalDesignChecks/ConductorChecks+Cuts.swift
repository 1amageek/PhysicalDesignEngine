import PhysicalDesignModel

extension ConductorChecks {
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
            try addSpacingViolations(of: first, index, to: &spacing)
            for (side, metal) in [(ProcessRules.Layer.Enclosure.Side.below, cut.lower), (.above, cut.upper)] {
                let alternatives = layer.enclosures.filter { $0.side == side }
                enclosure.checkedObjects += 1
                let surrounding = try maximalRects(around: cut.rect, layer: metal, net: cut.net)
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
                spacing.outcome(.cutSpacing, scope: "Cuts of constructed vias against each other, blockages and the cuts that cell abstracts state",
                                source: "LAYER SPACING of cut layers, ADJACENTCUTS, OBS LAYER SPACING", absent: absent),
                enclosure.outcome(.cutEnclosure, scope: "Merged metal around constructed cuts", source: "LAYER ENCLOSURE",
                                  absent: absent)]
    }

    /// Compares a constructed cut with the constructed cuts of its layer and with those in cells and blockages.
    private func addSpacingViolations(of first: Int, _ index: SpatialIndex, to log: inout ViolationLog) throws {
        let cut = conductors.cuts[first], layer = rules.layers[cut.layer], adjacent = layer.adjacentCutSpacing
        let foreign = conductors.shapes[cut.layer]
        var reach = max(layer.maximumSpacing, adjacent?.spacing ?? 0, adjacent?.within ?? 0)
        for case .minimumSpacing(let value) in conductors.conditions[cut.layer] { reach = max(reach, value) }
        guard reach > 0 || !foreign.isEmpty else { return }
        log.checkedObjects += 1
        let region = cut.rect.expanded(x: reach, y: reach)
        let near = index.indices(touching: region), stated = indices[cut.layer].indices(touching: region)
        try budget.spend(near.count + stated.count)
        // Vias stacked at one place describe one cut, also with a cut of the pin below them.
        var seen: Set<Rect> = [cut.rect]
        func isOther(_ rect: Rect, _ net: Int) -> Bool { net != cut.net || seen.insert(rect).inserted }
        /// A cut nearby with the distance that the pair needs.
        var others: [(rect: Rect, net: Int, required: Int64)] = []
        for second in near where second != first && conductors.cuts[second].layer == cut.layer {
            let other = conductors.cuts[second]
            // The unconditional rule belongs to the pair, the crowded one to this cut.
            if isOther(other.rect, other.net) { others.append((other.rect, other.net, second > first ? layer.maximumSpacing : 0)) }
        }
        for second in stated {
            let other = foreign[second]
            var required = layer.maximumSpacing
            if case .minimumSpacing(let value) = other.condition { required = value }
            if isOther(other.rect, other.net) { others.append((other.rect, other.net, required)) }
        }
        let gaps = others.map { other in
            let gap = cut.rect.gap(to: other.rect)
            return (other: other, gap: gap, square: gap.x * gap.x + gap.y * gap.y)
        }
        let isCrowded = adjacent.map { rule in gaps.count { $0.square < rule.within * rule.within } >= rule.count } ?? false
        let crowded = isCrowded ? adjacent?.spacing ?? 0 : 0
        for (other, gap, square) in gaps {
            let required = max(other.required, crowded)
            guard square < required * required || (required == 0 && other.net == ConductorSet.noNet && cut.rect.overlaps(other.rect)) else { continue }
            log.add(.init(rule: "cutSpacing", objects: [conductors.name(of: cut.net), conductors.name(of: other.net)],
                          layer: layer.name, region: cut.rect.union(other.rect), measured: max(gap.x, gap.y), required: required))
        }
    }

    /// Counts the cuts of each via that touches wide metal.
    ///
    /// Two vias that lie side by side do not count together, because the rule states the cuts of one via.
    func cutCountOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        var vias: [[ConductorSet.Cut]] = Array(repeating: [], count: conductors.viaCount)
        try budget.spend(conductors.cuts.count)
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
                    let surrounding = try maximalRects(around: cut.rect, layer: metal, net: cut.net)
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

    private func maximalRects(around rect: Rect, layer: Int, net: Int) throws -> [Rect] {
        let near = pieces[layer].index.indices(touching: rect)
        try budget.spend(near.count)
        return near.filter { components[pieces[layer].owners[$0]].net == net }.map { pieces[layer].index.rects[$0] }
    }
}
