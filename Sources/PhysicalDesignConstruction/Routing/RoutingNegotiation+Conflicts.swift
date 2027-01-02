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
        for (layer, shape) in jobs[job].metal.obstacles {
            field.store.forEachConflict(of: shape, on: layer) { other in
                let reach = MetalStore.spacing(shape, other, on: rules.layers[layer])
                if let region = other.rect.expanded(x: reach, y: reach).intersection(shape.rect) {
                    found.append(Conflict(layer: layer, region: region, metal: shape.rect, other: other.rect, reach: reach, net: other.isFixed ? nil : jobOfNet[other.net]))
                }
                return true
            }
        }
        // A shield that covers too little looks for a place with more room, as if its wire met other metal there.
        found += jobs[job].metal.uncovered.map { Conflict(layer: $0.layer, region: $0.region, metal: $0.region, other: $0.region, reach: 0, net: nil) }
        func add(_ tiles: [Rect], _ name: String) {
            guard let layer = rules.layerIndex(name) else { return }
            for tile in tiles { found.append(Conflict(layer: layer, region: tile, metal: tile, other: tile, reach: 0, net: nil)) }
        }
        let rule = wireRule(of: job)
        for wire in jobs[job].metal.wires { add(field.tiles.excess(under: wire, rule), wire.layer) }
        for shape in jobs[job].metal.shield { add(field.tiles.excess(underShield: shape), shape.layer) }
        return found + crowdedCuts(of: job)
    }

    /// Returns the conflicts of cuts that need a larger distance because of the number of cuts around them.
    private func crowdedCuts(of job: Int) -> [Conflict] {
        var found: [Conflict] = []
        for (layer, shape) in jobs[job].metal.obstacles {
            guard let rule = rules.layers[layer].adjacentCutSpacing else { continue }
            let near = field.store.cuts(near: shape.rect, within: rule.within, on: layer)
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
                let around = field.store.cuts(near: other.rect, within: rule.within, on: layer)
                if around.count >= rule.count, isClose(shape.rect, other.rect) { add(shape, other) }
            }
        }
        return found
    }

    /// Returns the price of a place after one more conflict. It grows faster where conflicts repeat.
    func raised(_ price: Int64) -> Int64 { min(price * Self.growthPercent / 100 + unit / 2 + field.prices.conflict / 5, 65_536 * unit) }

    /// Lowers the prices of all earlier conflicts.
    ///
    /// While the conflicts decrease, the places of those that are solved would otherwise keep nets on longer ways.
    func fadeHistory() {
        for index in field.history.indices where field.history[index] > 0 { field.history[index] = Int32(Int64(field.history[index]) * Self.fadePercent / 100) }
        func fade(_ prices: inout [[Int64]]) {
            for index in prices.indices { for choice in prices[index].indices { prices[index][choice] = prices[index][choice] * Self.fadePercent / 100 } }
        }
        for job in jobs.indices {
            for pin in jobs[job].pins.indices {
                fade(&jobs[job].pins[pin].history)
                fade(&jobs[job].pins[pin].leaveHistory)
            }
        }
    }

    /// What a net uses at a conflict and has a price of its own.
    private enum Place: Hashable {
        case element(Int)
        case leave(job: Int, pin: Int, access: Int, leave: Int)
        case master(job: Int, pin: Int, access: Int, choice: Int)
    }

    /// Raises the prices on both sides of the conflicts of a net.
    ///
    /// Several pieces of metal often meet at one place, for example the pads, cuts and wires at a pin. The place still
    /// has one conflict, so its price rises once.
    func raiseHistory(of job: Int, _ conflicts: [Conflict]) {
        var raised: Set<Place> = []
        func raise(_ job: Int, _ layer: Int, _ own: Rect, _ region: Rect) {
            // Metal that closes a gap follows from what lies around it.
            if !raiseHistory(of: job, on: layer, near: region, metal: own, &raised) { _ = raiseHistory(of: job, on: layer, near: own.expanded(x: 1, y: 1), metal: own, &raised) }
        }
        for conflict in conflicts {
            raise(job, conflict.layer, conflict.metal, conflict.other.expanded(x: conflict.reach, y: conflict.reach))
            if let other = conflict.net { raise(other, conflict.layer, conflict.other, conflict.metal.expanded(x: conflict.reach, y: conflict.reach)) }
        }
    }

    /// Raises the price of what a net uses inside `region`, and of every access of its pins that would meet it there.
    private func raiseHistory(of job: Int, on layer: Int, near region: Rect, metal own: Rect, _ places: inout Set<Place>) -> Bool {
        var isRaised = false
        let rule = rule(of: job), marks = rule.map { field.ruledOccupancies[$0.number].elements(touching: region, on: layer) } ?? []
        func raise(_ element: Int) {
            isRaised = true
            if places.insert(.element(element)).inserted { field.history[element] = Int32(raised(Int64(field.history[element]))) }
        }
        for element in field.occupancy.elements(touching: region, on: layer).union(marks) where jobs[job].route.elements.contains(element) {
            if field.metal(of: element, on: layer, rule).contains(where: { $0.overlaps(region) }) { raise(element) }
        }
        for (number, pin) in jobs[job].pins.enumerated() where pin.reach.overlaps(region) {
            for (index, access) in pin.accesses.enumerated() {
                for (choice, leave) in access.leaves.enumerated() where leave.hasMetal {
                    guard leaveMetal.shapes(access, leave).contains(where: { $0.layer == layer && $0.rect.overlaps(region) }) else { continue }
                    isRaised = isRaised || jobs[job].route.exits.contains {
                        $0.access.terminal == number && ($0.access.layer, $0.access.across, $0.access.at) == (access.layer, access.across, access.at) && $0.leave == leave
                    }
                    guard places.insert(.leave(job: job, pin: number, access: index, leave: choice)).inserted else { continue }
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
                    guard places.insert(.master(job: job, pin: number, access: index, choice: choice)).inserted else { continue }
                    jobs[job].pins[number].history[index][choice] = raised(pin.history[index][choice])
                }
            }
        }
        if !isRaised {
            // Metal that only brings a wire to its least area lies beyond the elements of the route.
            for element in field.edges(on: layer, under: own) where !jobs[job].route.elements.contains(element) {
                if field.metal(of: element, on: layer, rule).contains(where: { $0.overlaps(region) }) { raise(element) }
            }
        }
        return isRaised
    }
}
