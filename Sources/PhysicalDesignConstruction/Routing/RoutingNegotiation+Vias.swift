import PhysicalDesignModel

// The choice between via masters after all nets are connected.
extension RoutingNegotiation {
    /// Replaces each via by the first listed master that fits its place.
    ///
    /// The search assumes the masters that need the least room, so that the masters cost no connection.
    func preferVias() throws {
        for job in jobs.indices {
            let choices = preferredMasters(of: job)
            guard !choices.isEmpty else { continue }
            if try replace(choices, in: job) { continue }
            // Together they break a rule, so each one is tried alone.
            for choice in choices where choices.count > 1 { _ = try replace([choice], in: job) }
        }
    }

    private func preferredMasters(of job: Int) -> [(place: NetRoute.ViaPlace, master: Int)] {
        // Only some masters suit the metal of a pin.
        var allowed: [NetRoute.ViaPlace: [Int]] = [:]
        for exit in jobs[job].route.exits where !exit.access.vias.isEmpty {
            let place = NetRoute.ViaPlace(cutLayer: vias[exit.access.vias[exit.choice]].cutLayer, at: graph.point(exit.access.layer, across: exit.access.across, at: exit.access.at))
            allowed[place] = allowed[place].map { $0.filter(exit.access.vias.contains) } ?? exit.access.vias
        }
        return jobs[job].metal.vias.compactMap { via in
            guard let present = vias.firstIndex(where: { $0.name == via.definition }) else { return nil }
            let layers = (vias[present].lower.layer, vias[present].upper.layer), place = NetRoute.ViaPlace(cutLayer: vias[present].cutLayer, at: via.at)
            let master = vias[..<present].indices.first { index in
                (vias[index].lower.layer, vias[index].upper.layer) == layers && allowed[place]?.contains(index) ?? true
                    && field.isViaFree(vias[index], at: via.at, net: Int32(jobs[job].net))
            }
            return master.map { (place, $0) }
        }
    }

    /// Builds the metal of a net with other masters and keeps it when it breaks no rule.
    private func replace(_ choices: [(place: NetRoute.ViaPlace, master: Int)], in job: Int) throws -> Bool {
        let before = jobs[job], check = NetAntenna(rules: rules)
        remove(job)
        for choice in choices { jobs[job].route.masters[choice.place] = choice.master }
        try rebuild(job)
        if !isOpen(job), check.violations(jobs[job].terminals, jobs[job].metal.shapes).count <= check.violations(before.terminals, before.metal.shapes).count { return true }
        remove(job)
        jobs[job].route = before.route
        try rebuild(job)
        return false
    }

    private func rebuild(_ job: Int) throws {
        let metal = field.metal(of: jobs[job].route, net: Int32(jobs[job].net), rule(of: job))
        add(metal, to: job)
        try budget.spend(metal.obstacles.count + 1)
    }
}
