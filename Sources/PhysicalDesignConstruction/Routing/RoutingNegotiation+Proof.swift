import PhysicalDesignModel

// Searches that prove that fixed metal alone refuses a net.
//
// They ignore all other nets, start at every node that a wire from a pin can reach first, and count only length.
// So they never find less than what exists on the tracks, and what they do not find is a proof.
extension RoutingNegotiation {
    /// The number of pins whose distance a proof examines.
    private static let examinedPins = 8

    /// Gives the pins of nets that are too long an access at every place where one fits, and refuses nets that have them already.
    ///
    /// The last search of such a net ignored every other net, so routing it again from the same places gives the same length.
    func widenAccess(of long: [Int]) throws {
        guard !long.isEmpty else { return }
        try refuseLength(of: long.filter { jobs[$0].hasEveryAccess })
        let terminals = PlacedTerminals(state.instances, ports: state.ports, rules: rules)
        for job in long {
            jobs[job].hasEveryAccess = true
            for index in jobs[job].pins.indices {
                // The accesses found first prove that the pin has one.
                if let (pin, _) = try pin(ifReachable: index, jobs[job].ends[index], in: terminals, net: jobs[job].net, everywhere: true) { jobs[job].pins[index] = pin }
            }
        }
    }

    private func refuseLength(of long: [Int]) throws {
        guard let shown = long.first else { return }
        let names = long.map { state.nets[jobs[$0].net].name }.sorted()
        for job in long {
            guard let (pair, length) = try separation(beyond: jobs[job].longest, in: job) else { continue }
            let net = state.nets[jobs[job].net]
            throw Refusal(.infeasible, code: "detour", subject: net.name,
                          "The shortest way between \(Self.name(jobs[job].ends[pair.0])) and \(Self.name(jobs[job].ends[pair.1])) past the fixed metal has the length \(length). "
                              + "The net can have \(jobs[job].longest).", nets: names)
        }
        throw Refusal(.unresolved, code: "detour", subject: state.nets[jobs[shown].net].name,
                      "The shortest route that the search found has the length \(jobs[shown].length). The net can have \(jobs[shown].longest).", nets: names)
    }

    /// Returns two pins of a net whose distance past the fixed metal is larger than a length, and that distance.
    private func separation(beyond longest: Int64, in job: Int) throws -> (pins: (Int, Int), length: Int64)? {
        let pins = jobs[job].pins, first = jobs[job].order[0].pin
        func distance(_ pin: Int) -> Int64 { abs(pins[pin].center.x - pins[first].center.x) + abs(pins[pin].center.y - pins[first].center.y) }
        for pin in pins.indices.filter({ $0 != first }).sorted(by: { (distance($0), $1) > (distance($1), $0) }).prefix(Self.examinedPins) {
            guard let length = try leastLength(from: pins[first], to: pins[pin], of: job) else { throw try unreachable(pin, of: job) }
            if length > longest { return ((first, pin), length) }
        }
        return nil
    }

    /// Returns the refusal of a net with a pin that no search reached.
    func unreachable(_ pin: Int, of job: Int) throws -> Refusal {
        let net = state.nets[jobs[job].net], first = jobs[job].order[0].pin
        let isProven = try leastLength(from: jobs[job].pins[first], to: jobs[job].pins[pin], of: job) == nil
        // Without its rule the net could have a way.
        if !isProven, jobs[job].rule != nil { return unreachableRule(jobs[job].ends[pin], net: jobs[job].net) }
        return Refusal(isProven ? .infeasible : .unresolved, code: "unreachable_pin", subject: net.name,
                       isProven ? "Fixed metal separates \(Self.name(jobs[job].ends[pin])) from \(Self.name(jobs[job].ends[first])) on the selected layers."
                           : "The search found no way from \(Self.name(jobs[job].ends[pin])) to the rest of the net.", nets: [net.name])
    }

    /// Returns a lower bound of the wire between two pins, or `nil` when no tracks join them.
    private func leastLength(from first: Pin, to second: Pin, of job: Int) throws -> Int64? {
        var workspace = field.workspace(), meter = budget.meter()
        let starts = firstNodes(of: first).sorted { $0.key < $1.key }.map { (node: $0.key, cost: $0.value) }, targets = firstNodes(of: second)
        let path = try field.shortestPath(net: Int32(jobs[job].net), from: starts, to: targets, in: &workspace, meter: &meter)
        try budget.spend(Int(meter.used))
        return path?.cost
    }

    /// Returns the nodes next to a pin with their least distance to its metal.
    private func firstNodes(of pin: Pin) -> [Int: Int64] {
        var nodes: [Int: Int64] = [:]
        for (process, rect) in pin.metal {
            for (index, layer) in graph.layers.enumerated() where abs(layer.process - process) <= 2 {
                let along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1), across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1)
                let tracks = max(0, layer.tracks.firstIndex(atLeast: across.0) - 1)..<min(layer.tracks.count, layer.tracks.firstIndex(atLeast: across.1 + 1) + 1)
                let positions = max(0, layer.positions.firstIndex(atLeast: along.0) - 1)..<min(layer.positions.count, layer.positions.firstIndex(atLeast: along.1 + 1) + 1)
                for track in tracks {
                    for position in positions {
                        let at = layer.positions[position], line = layer.tracks[track]
                        let distance = max(0, along.0 - at, at - along.1) + max(0, across.0 - line, line - across.1), node = graph.node(index, track: track, position: position)
                        nodes[node] = min(nodes[node] ?? .max, distance)
                    }
                }
            }
        }
        return nodes
    }
}
