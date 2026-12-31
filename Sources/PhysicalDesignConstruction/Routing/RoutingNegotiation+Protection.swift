import PhysicalDesignModel

// Cells that carry away the charge that layer changes leave at a gate.
extension RoutingNegotiation {
    /// Joins a protection cell to a net next to one of its gates.
    ///
    /// - Returns: The nets whose metal is now too close to the metal of the cell, or `nil` when no sites near the gate are free.
    func protect(_ terminal: Int, of job: Int) throws -> [Int]? {
        guard jobs[job].protections[terminal, default: 0] < 4, var sites = protection, let pin = sites.master.protectionPin else { return nil }
        let height = sites.master.height, net = jobs[job].net
        guard let place = try sites.take(near: jobs[job].pins[terminal].center, within: 10 * height, budget: budget) else { return nil }
        protection = sites
        jobs[job].protections[terminal, default: 0] += 1

        let cell = PhysicalState.Instance(name: uniqueName(place), master: sites.master.name, pose: place.pose, origin: .physicalOnly, reason: "antenna \(state.nets[net].name)")
        let index = state.instances.count
        state.instances.append(cell)
        if let region = place.region { state.regions[region].instances.append(cell.name) }
        state.nets[net].terminals.append(.pin(instance: cell.name, pin: pin.name))

        var shapes: [(layer: Int, shape: MetalStore.Shape)] = []
        func add(_ shape: LayerRect, _ net: Int32, _ condition: ProcessRules.Master.SpacingCondition? = nil) {
            if let fixed = fix(rules.layerIndex(shape.layer), sites.master.place(shape.rect, at: place.pose), net: net, instance: index, condition: condition) { shapes.append(fixed) }
        }
        for other in sites.master.pins { for shape in other.shapes { add(shape, other.name == pin.name ? Int32(net) : MetalStore.noNet) } }
        for obstruction in sites.master.obstructions { add(obstruction.shape, MetalStore.noNet, obstruction.condition) }
        var moved: Set<Int> = []
        for (layer, shape) in shapes {
            store.forEachConflict(of: shape, on: layer) { other in
                if !other.isFixed, let owner = jobOfNet[other.net] { moved.insert(owner) }
                return true
            }
        }
        let joined = try self.pin(jobs[job].pins.count, .pin(instance: cell.name, pin: pin.name), cell, net: net)
        jobs[job].pins.append(joined.pin)
        jobs[job].terminals.append(joined.antenna)
        orderPins(of: job)
        // The charge leaves through the cell, so the wire to the gate needs no detour.
        jobs[job].guards[terminal] = nil
        return moved.sorted()
    }

    private func uniqueName(_ place: ProtectionSites.Place) -> String {
        let name = "ANTENNA_\(place.row)_\(place.column)"
        guard instanceNames.insert(name).inserted else {
            var number = 1
            while !instanceNames.insert("\(name)_\(number)").inserted { number += 1 }
            return "\(name)_\(number)"
        }
        return name
    }
}
