import PhysicalDesignModel

// Cells that carry away the charge that layer changes leave at a gate.
extension RoutingNegotiation {
    /// Joins a protection cell to a net next to one of its gates.
    ///
    /// - Returns: The nets whose metal is now too close to the metal of the cell, or `nil` when no sites near the gate are free.
    func protect(_ terminal: Int, of job: Int) throws -> [Int]? {
        guard jobs[job].protections[terminal, default: 0] < 4, var sites = protection, let pin = sites.master.protectionPin else { return nil }
        let height = sites.master.height, net = jobs[job].net
        defer { protection = sites }
        while let place = try sites.take(near: jobs[job].pins[terminal].center, within: 10 * height, budget: budget) {
            let cell = PhysicalState.Instance(name: uniqueName(place), master: sites.master.name, pose: place.pose, origin: .physicalOnly,
                                              reason: "antenna \(state.nets[net].name)")
            let shapes = metal(of: cell, sites.master, joined: pin.name, to: Int32(net), pose: place.pose), numbers = shapes.map { field.store.insert($0.shape, on: $0.layer) }
            guard let joined = try self.pin(ifReachable: jobs[job].pins.count, .pin(instance: cell.name, pin: pin.name), in: PlacedTerminals([cell], rules: rules), net: net) else {
                // The tracks do not reach the pin here, so another place has to serve.
                for (number, shape) in zip(numbers, shapes) { field.store.remove(number, from: shape.layer) }
                instanceNames.remove(cell.name)
                continue
            }
            for shape in shapes { field.occupancy.fix(shape.shape, on: shape.layer) }
            jobs[job].protections[terminal, default: 0] += 1
            state.instances.append(cell)
            if let region = place.region { state.regions[region].instances.append(cell.name) }
            state.nets[net].terminals.append(.pin(instance: cell.name, pin: pin.name))
            jobs[job].pins.append(joined.pin)
            jobs[job].ends.append(.pin(instance: cell.name, pin: pin.name))
            jobs[job].terminals.append(joined.antenna)
            orderPins(of: job)
            // The charge leaves through the cell, so the wire to the gate needs no detour.
            jobs[job].guards[terminal] = nil
            return owners(near: shapes)
        }
        return nil
    }

    private func metal(of cell: PhysicalState.Instance, _ master: ProcessRules.Master, joined pin: String, to net: Int32,
                       pose: PhysicalState.Instance.Pose) -> [(layer: Int, shape: MetalStore.Shape)] {
        let index = state.instances.count
        let pins = master.pins.flatMap { other in
            other.shapes.compactMap { fixedShape(rules.layerIndex($0.layer), master.place($0.rect, at: pose), net: other.name == pin ? net : MetalStore.noNet, instance: index) }
        }
        return pins + master.obstructions.compactMap { obstruction in
            fixedShape(rules.layerIndex(obstruction.shape.layer), master.place(obstruction.shape.rect, at: pose), net: MetalStore.noNet, instance: index,
                       condition: obstruction.condition)
        }
    }

    /// Returns the nets with metal too close to fixed shapes.
    private func owners(near shapes: [(layer: Int, shape: MetalStore.Shape)]) -> [Int] {
        var moved: Set<Int> = []
        for (layer, shape) in shapes {
            field.store.forEachConflict(of: shape, on: layer) { other in
                if !other.isFixed, let owner = jobOfNet[other.net] { moved.insert(owner) }
                return true
            }
        }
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
