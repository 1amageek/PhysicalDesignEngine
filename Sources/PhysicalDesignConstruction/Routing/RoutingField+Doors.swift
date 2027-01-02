import PhysicalDesignModel

// The nodes through which a net leaves its pins.
extension RoutingField {
    /// An access as a start or end of a path.
    struct Door {
        let exit: NetRoute.Exit
        let cost: Int64
    }

    /// Returns the nodes through which a pin can be left, with the cheapest access for each.
    func doors(_ pin: RoutingNegotiation.Pin, net: Int32, _ prices: PathSearch.Prices) -> [Int: Door] {
        var doors: [Int: Door] = [:]
        for (index, access) in pin.accesses.enumerated() {
            let point = graph.point(access.layer, across: access.across, at: access.at)
            // The master in a conflict is priced like a track, so a neighbor in the way of the others moves in turn.
            var choice = 0, least = Int64.max
            for number in pin.history[index].indices where least > 0 {
                let isFree = access.vias.isEmpty || isViaFree(vias[access.vias[number]], at: point, net: net)
                let price = prices.conflict(pin.history[index][number] + (isFree ? 0 : prices.conflict))
                if price < least { (choice, least) = (number, price) }
            }
            let base = least + prices.relieved(access.isInside ? 0 : prices.via / 4)
                + prices.relieved(access.vias.isEmpty ? 0 : prices.via)
            for (number, leave) in access.leaves.enumerated() {
                var cost = base + leave.length + prices.relieved(leave.extra) + prices.conflict(pin.leaveHistory[index][number])
                if leave.hasMetal {
                    for (process, metal) in leaveMetal.shapes(access, leave) {
                        let shape = MetalStore.Shape(rect: metal, net: net, width: metal.shortSide, statedSpacing: nil, instance: -1)
                        if !store.isFree(shape, on: process) { cost += prices.conflict(prices.conflict) }
                    }
                }
                let node = graph.node(leave.layer, track: leave.track, position: leave.position)
                if let present = doors[node], present.cost <= cost { continue }
                doors[node] = Door(exit: .init(access: access, leave: leave, choice: choice), cost: cost)
            }
        }
        return doors
    }

    func isViaFree(_ via: ViaDefinition, at point: Point, net: Int32) -> Bool {
        func isFree(_ rect: Rect, _ name: String) -> Bool {
            guard let layer = rules.layerIndex(name) else { return false }
            return store.isFree(.init(rect: rect.offset(by: point), net: net, width: rect.shortSide, statedSpacing: nil, instance: -1), on: layer)
        }
        return isFree(via.lower.rect, via.lower.layer) && isFree(via.upper.rect, via.upper.layer) && via.cuts.allSatisfy { isFree($0, via.cutLayer) }
    }
}
