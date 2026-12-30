import PhysicalDesignModel

extension ConductorChecks {
    func widthOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        for (number, component) in components.enumerated() where component.isConstructed && component.net != ConductorSet.noNet {
            let layer = rules.layers[component.layer]
            guard layer.kind == .routing else { continue }
            try budget.spend(component.metal.maximalRects.count)
            log.checkedObjects += 1
            let name = [conductors.name(of: component.net)]
            for rect in component.metal.maximalRects {
                if rect.shortSide < layer.minimumWidth {
                    if let width = Self.width(across: rect, in: try self.metal(of: number, touching: rect)), width < layer.minimumWidth {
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
            let (index, owners) = pieces[layerIndex], rects = index.rects
            let conditions = Set(owners.compactMap { components[$0].condition })
            let reach = conditions.reduce(layer.maximumSpacing) { reach, condition in
                if case .minimumSpacing(let value) = condition { max(reach, value) } else { reach }
            }
            for (first, rect) in rects.enumerated() where components[owners[first]].isConstructed {
                let component = components[owners[first]]
                log.checkedObjects += 1
                let near = index.indices(touching: rect.expanded(x: reach, y: reach))
                try budget.spend(near.count)
                for second in near where second != first {
                    let other = components[owners[second]]
                    // Each pair of constructed shapes is seen twice; keep the first visit.
                    if other.isConstructed, second < first { continue }
                    if rect.touches(rects[second]) {
                        // Different nets are a short. Metal of one net that meets in one point has no distance.
                        guard component.net == other.net, try isCornerContact(rect, rects[second], owners[first], owners[second]) else { continue }
                    }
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
                    let between = RectCover.region(between: rect, rects[second])
                    if owners[first] == owners[second], !rect.touches(rects[second]),
                       RectCover.joins(rect, rects[second], metal: try metal(of: owners[first], touching: between)) { continue }
                    log.add(.init(rule: "spacing",
                                  objects: [conductors.name(of: component.net), conductors.name(of: other.net)],
                                  layer: layer.name, region: between, measured: max(gap.x, gap.y), required: required))
                }
            }
        }
        return log.outcome(.metalSpacing,
                           scope: "Constructed metal against all metal; spacing between cell abstracts is not evaluated",
                           source: "LAYER SPACING, SPACINGTABLE, OBS LAYER SPACING, DESIGNRULEWIDTH")
    }

    /// Returns whether two rectangles share one corner that no metal of their components surrounds.
    private func isCornerContact(_ first: Rect, _ second: Rect, _ component: Int, _ other: Int) throws -> Bool {
        guard let point = first.intersection(second), point.width == 0, point.height == 0 else { return false }
        guard component == other else { return true }
        let near = try metal(of: component, touching: point)
        let isRising = (first.x1 == second.x0) == (first.y1 == second.y0)
        // The smallest squares beside the point that neither rectangle covers.
        let squares = isRising ? [Rect(point.x0 - 1, point.y0, point.x0, point.y0 + 1), Rect(point.x0, point.y0 - 1, point.x0 + 1, point.y0)]
            : [Rect(point.x0 - 1, point.y0 - 1, point.x0, point.y0), Rect(point.x0, point.y0, point.x0 + 1, point.y0 + 1)]
        return !squares.contains { square in near.contains { $0.contains(square) } }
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
}
