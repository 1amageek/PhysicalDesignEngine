import PhysicalDesignModel

// Conflicts between nets and the prices that follow from them.
extension RoutingNegotiation {
    struct Conflict {
        let layer: Int
        let region: Rect
        /// The metal of this net that is too close.
        let metal: Rect
        /// The metal of the other net, and the distance that it needs.
        let other: Rect
        let reach: Int64
        /// The job of the other net, when it can move.
        let net: Int?
    }

    func conflicts(of job: Int) -> [Conflict] {
        var found = jobs[job].metal.faults.map { Conflict(layer: $0.layer, region: $0.region, metal: $0.region, other: $0.region, reach: 0, net: nil) }
        for (layer, shape) in jobs[job].metal.shapes {
            store.forEachConflict(of: shape, on: layer) { other in
                let reach = MetalStore.spacing(shape, other, on: rules.layers[layer])
                if let region = other.rect.expanded(x: reach, y: reach).intersection(shape.rect) {
                    found.append(Conflict(layer: layer, region: region, metal: shape.rect, other: other.rect, reach: reach, net: other.isFixed ? nil : jobOfNet[other.net]))
                }
                return true
            }
        }
        for wire in jobs[job].metal.wires {
            guard let layer = rules.layerIndex(wire.layer) else { continue }
            for tile in tiles.excess(under: wire, rules: rules) { found.append(Conflict(layer: layer, region: tile, metal: tile, other: tile, reach: 0, net: nil)) }
        }
        return found + crowdedCuts(of: job)
    }

    /// Returns the conflicts of cuts that need a larger distance because of the number of cuts around them.
    private func crowdedCuts(of job: Int) -> [Conflict] {
        var found: [Conflict] = []
        for (layer, shape) in jobs[job].metal.shapes {
            guard let rule = rules.layers[layer].adjacentCutSpacing else { continue }
            let near = store.cuts(near: shape.rect, within: rule.within, on: layer)
            func add(_ first: MetalStore.Shape, _ second: MetalStore.Shape) {
                let own = first.net == shape.net ? first : second, other = first.net == shape.net ? second : first
                found.append(Conflict(layer: layer, region: own.rect, metal: own.rect, other: other.rect, reach: rule.spacing,
                                      net: other.isFixed || other.net == shape.net ? nil : jobOfNet[other.net]))
            }
            func isClose(_ first: Rect, _ second: Rect) -> Bool {
                let gap = first.gap(to: second)
                return gap.x * gap.x + gap.y * gap.y < rule.spacing * rule.spacing
            }
            if near.count >= rule.count { for other in near where isClose(shape.rect, other.rect) { add(shape, other) } }
            // This cut can also be the one that makes a neighbor crowded.
            for other in near {
                let around = store.cuts(near: other.rect, within: rule.within, on: layer)
                if around.count >= rule.count, isClose(shape.rect, other.rect) { add(shape, other) }
            }
        }
        return found
    }

    /// Returns the price of a place after one more conflict. It grows faster where conflicts repeat.
    func raised(_ price: Int64) -> Int64 { min(price * Self.growthPercent / 100 + unit / 2 + prices.conflict * RoutingTrace.step / 100, 65_536 * unit) }

    /// Raises the prices on both sides of each conflict.
    func raiseHistory(of job: Int, _ conflicts: [Conflict]) {
        func raise(_ job: Int, _ layer: Int, _ own: Rect, _ region: Rect) {
            // Metal that closes a gap follows from what lies around it.
            if !raiseHistory(of: job, on: layer, near: region, metal: own) { _ = raiseHistory(of: job, on: layer, near: own.expanded(x: 1, y: 1), metal: own) }
        }
        for conflict in conflicts {
            raise(job, conflict.layer, conflict.metal, conflict.other.expanded(x: conflict.reach, y: conflict.reach))
            if let other = conflict.net { raise(other, conflict.layer, conflict.other, conflict.metal.expanded(x: conflict.reach, y: conflict.reach)) }
        }
    }

    /// Raises the price of what a net uses inside `region`, and of every access of its pins that would meet it there.
    func raiseHistory(of job: Int, on layer: Int, near region: Rect, metal own: Rect) -> Bool {
        var isRaised = false
        func raise(_ element: Int) { isRaised = true; history[element] = Int32(raised(Int64(history[element]))) }
        for element in occupancy.elements(touching: region, on: layer) where jobs[job].route.elements.contains(element) {
            if metal(of: element, on: layer).contains(where: { $0.overlaps(region) }) { raise(element) }
        }
        // Metal that only brings a wire to its least area lies beyond the elements of the route.
        for element in edges(on: layer, under: own) where !jobs[job].route.elements.contains(element) {
            if metal(of: element, on: layer).contains(where: { $0.overlaps(region) }) { raise(element) }
        }
        for (number, pin) in jobs[job].pins.enumerated() where pin.reach.overlaps(region) {
            for (index, access) in pin.accesses.enumerated() {
                for (choice, leave) in access.leaves.enumerated() where leave.length > 0 {
                    guard leaveMetal.shapes(access, leave).contains(where: { $0.layer == layer && $0.rect.overlaps(region) }) else { continue }
                    isRaised = isRaised || jobs[job].route.exits.contains {
                        $0.access.terminal == number && ($0.access.layer, $0.access.across, $0.access.at) == (access.layer, access.across, access.at) && $0.leave == leave
                    }
                    jobs[job].pins[number].leaveHistory[index][choice] = raised(pin.leaveHistory[index][choice])
                }
                let at = graph.point(access.layer, across: access.across, at: access.at)
                for choice in pin.history[index].indices {
                    let isNear: Bool
                    if access.vias.isEmpty {
                        isNear = graph.layers[access.layer].process == layer && graph.metal(access.layer, across: access.across, from: access.at, to: access.at).overlaps(region)
                    } else {
                        let via = vias[access.vias[choice]]
                        isNear = rules.layerIndex(via.lower.layer) == layer && via.lower.rect.offset(by: at).overlaps(region)
                            || rules.layerIndex(via.upper.layer) == layer && via.upper.rect.offset(by: at).overlaps(region)
                            || rules.layerIndex(via.cutLayer) == layer && via.cuts.contains { $0.offset(by: at).overlaps(region) }
                    }
                    guard isNear else { continue }
                    isRaised = isRaised || jobs[job].route.exits.contains { $0.access.terminal == number && ($0.access.across, $0.access.at, $0.choice) == (access.across, access.at, choice) }
                    jobs[job].pins[number].history[index][choice] = raised(pin.history[index][choice])
                }
            }
        }
        return isRaised
    }

    /// Returns the edges of a process layer whose center lines lie inside a rectangle.
    func edges(on process: Int, under rect: Rect) -> [Int] {
        guard let index = graph.layers.firstIndex(where: { $0.process == process }) else { return [] }
        let layer = graph.layers[index]
        let across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1), along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
        let first = max(0, layer.positions.firstIndex(atLeast: along.0) - 1), end = min(layer.positions.count - 1, layer.positions.firstIndex(atLeast: along.1))
        let tracks = layer.tracks.firstIndex(atLeast: across.0)..<layer.tracks.firstIndex(atLeast: across.1 + 1)
        return tracks.flatMap { track in (first..<max(first, end)).map { graph.node(index, track: track, position: $0) } }
    }

    /// Returns the metal of an element on a process layer.
    func metal(of element: Int, on layer: Int) -> [Rect] {
        switch graph.element(element) {
        case .edge(let index, let track, let position):
            let place = graph.layers[index]
            return place.process == layer ? [graph.metal(index, track: track, from: place.positions[position], to: place.positions[position + 1])] : []
        case .jog(let index, let track, let position):
            let place = graph.layers[index]
            return place.process == layer ? [graph.crossMetal(index, at: place.positions[position], from: place.tracks[track], to: place.tracks[track + 1])] : []
        case .via(let index, _, _):
            let at = graph.point(ofVia: element - graph.nodeCount), via = vias[builder.assumed[index]]
            if graph.layers[index].process == layer { return [via.lower.rect.offset(by: at)] }
            if graph.layers[index + 1].process == layer { return [via.upper.rect.offset(by: at)] }
            return rules.layerIndex(via.cutLayer) == layer ? via.cuts.map { $0.offset(by: at) } : []
        }
    }
}
