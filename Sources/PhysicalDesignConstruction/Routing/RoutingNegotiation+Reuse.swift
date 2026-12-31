import PhysicalDesignModel

// The connections of a net that keep their place when the net is routed again.
extension RoutingNegotiation {
    /// Returns the route of a net without the connections that take part in a conflict.
    ///
    /// A net with many pins would otherwise lose all its connections because of one of them, and each new one can meet
    /// other nets. After repeated conflicts the connections around them are taken away too, up to the whole net.
    /// The connections of a net within a few tiles depend on each other, so all of them are routed again.
    ///
    /// - Returns: The rest of the route, which is empty when a conflict belongs to no single element.
    func reusableRoute(of job: Int, _ conflicts: [Conflict]) -> NetRoute {
        var route = jobs[job].route
        guard route.exits.count > 2, isWide(job), jobs[job].length <= jobs[job].longest else { return NetRoute() }
        for conflict in conflicts {
            let place = conflict.other.expanded(x: conflict.reach, y: conflict.reach)
            guard remove(place, on: conflict.layer, from: &route) || remove(conflict.metal.expanded(x: 1, y: 1), on: conflict.layer, from: &route) else { return NetRoute() }
        }
        let urgency = min(RoutingTrace.capKeep, jobs[job].tries / RoutingTrace.period)
        if urgency > 0 {
            let reach = field.margin << Int64(urgency - 1), places = conflicts.map { $0.region.expanded(x: reach, y: reach) }
            route.elements = route.elements.filter { element in
                let at = graph.point(ofNode: graph.ends(of: element).0)
                return !places.contains { $0.contains(Rect(at.x, at.y, at.x, at.y)) }
            }
        }
        route.masters = [:]
        route.removeOpenEnds(in: graph)
        return route
    }

    /// Takes the elements and exits away whose metal overlaps a region.
    ///
    /// - Returns: Whether the present route of the net has any there.
    private func remove(_ region: Rect, on layer: Int, from route: inout NetRoute) -> Bool {
        var isFound = false
        for element in field.occupancy.elements(touching: region, on: layer) where route.elements.contains(element) {
            guard field.metal(of: element, on: layer).contains(where: { $0.overlaps(region) }) else { continue }
            route.elements.remove(element)
            isFound = true
        }
        route.exits.removeAll { exit in
            guard isUsed(exit, region, on: layer) else { return false }
            isFound = true
            return true
        }
        return isFound
    }

    private func isUsed(_ exit: NetRoute.Exit, _ region: Rect, on layer: Int) -> Bool {
        let access = exit.access, at = graph.point(access.layer, across: access.across, at: access.at)
        if leaveMetal.shapes(access, exit.leave).contains(where: { $0.layer == layer && $0.rect.overlaps(region) }) { return true }
        guard !access.vias.isEmpty else { return false }
        let via = vias[access.vias[exit.choice]]
        return rules.layerIndex(via.lower.layer) == layer && via.lower.rect.offset(by: at).overlaps(region)
            || rules.layerIndex(via.upper.layer) == layer && via.upper.rect.offset(by: at).overlaps(region)
            || rules.layerIndex(via.cutLayer) == layer && via.cuts.contains { $0.offset(by: at).overlaps(region) }
    }
}
