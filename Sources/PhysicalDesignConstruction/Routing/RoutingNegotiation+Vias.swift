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
        jobs[job].metal.vias.compactMap { via in
            guard let present = vias.firstIndex(where: { $0.name == via.definition }) else { return nil }
            let layers = (vias[present].lower.layer, vias[present].upper.layer)
            let master = vias[..<present].firstIndex { ($0.lower.layer, $0.upper.layer) == layers && isViaFree($0, at: via.at, net: Int32(jobs[job].net)) }
            return master.map { (.init(cutLayer: vias[present].cutLayer, at: via.at), $0) }
        }
    }

    /// Builds the metal of a net with other masters and keeps it when it breaks no rule.
    private func replace(_ choices: [(place: NetRoute.ViaPlace, master: Int)], in job: Int) throws -> Bool {
        let before = jobs[job], check = NetAntenna(rules: rules)
        remove(job)
        for choice in choices { jobs[job].route.masters[choice.place] = choice.master }
        try place(job)
        if !isOpen(job), check.violations(jobs[job].terminals, jobs[job].metal.shapes).count <= check.violations(before.terminals, before.metal.shapes).count { return true }
        remove(job)
        jobs[job].route = before.route
        try place(job)
        return false
    }
}
