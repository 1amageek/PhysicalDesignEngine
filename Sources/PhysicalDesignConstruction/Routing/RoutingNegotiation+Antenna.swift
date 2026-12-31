import PhysicalDesignModel

// Layer changes that keep the charge of long wires away from gates.
extension RoutingNegotiation {
    /// Raises the layer on which nets with too large a ratio may leave the surroundings of a gate.
    ///
    /// A gate collects the charge of the metal that lower layers already join to it. When a wire leaves
    /// the surroundings of the gate only on a higher layer, the rest of the net joins it later, together with its driver.
    ///
    /// - Returns: The nets to route again.
    func raiseGuards(_ candidates: [Int]) throws -> [Int] {
        let check = NetAntenna(rules: rules), top = graph.layers[graph.layers.count - 1].process
        var changed: Set<Int> = []
        for job in candidates {
            try budget.spend(jobs[job].metal.shapes.count + 1)
            var isChanged = false
            for violation in check.violations(jobs[job].terminals, jobs[job].metal.shapes) {
                RoutingTrace.write("ANT \(state.nets[jobs[job].net].name) terminal \(violation.terminal) layer \(rules.layers[violation.layer].name) guards \(jobs[job].guards) length \(jobs[job].length)")
                let last = jobs[job].guards[violation.terminal], level = max(violation.layer, (last ?? -1) + 1)
                if level < top {
                    jobs[job].guards[violation.terminal] = level
                } else if !jobs[job].avoidsTop {
                    // The wires on the last layer collect the charge themselves, so only the way to the gate uses it.
                    jobs[job].guards[violation.terminal] = top - 1
                    jobs[job].avoidsTop = true
                } else if let moved = try protect(violation.terminal, of: job) {
                    // The metal of the cell can stand where other nets have theirs.
                    changed.formUnion(moved)
                } else { continue }
                isChanged = true
            }
            guard isChanged else { continue }
            jobs[job].guarded = jobs[job].guards.reduce(into: []) { $0.formUnion(crossings(around: jobs[job].pins[$1.key], upTo: $1.value)) }
            changed.insert(job)
        }
        return changed.sorted()
    }

    /// Returns the edges and jogs up to a process layer that leave the surroundings of a pin.
    private func crossings(around pin: Pin, upTo level: Int) -> [Int] {
        var near = pin.reach
        for access in pin.accesses {
            for leave in access.leaves {
                let at = graph.point(leave.layer, track: leave.track, at: graph.layers[leave.layer].positions[leave.position])
                near = near.union(Rect(at.x, at.y, at.x, at.y).expanded(x: 2 * unit, y: 2 * unit))
            }
        }
        // The next layers need a place inside at which their tracks meet.
        let pitch = graph.layers.enumerated().filter { $0.offset == 0 || graph.layers[$0.offset - 1].process <= level }
            .map { $0.element.tracks.count > 1 ? $0.element.tracks[1] - $0.element.tracks[0] : 0 }.max() ?? 0
        near = near.expanded(x: pitch, y: pitch)
        var found: [Int] = []
        for (index, layer) in graph.layers.enumerated() where layer.process <= level {
            let along = layer.isHorizontal ? (near.x0, near.x1) : (near.y0, near.y1), across = layer.isHorizontal ? (near.y0, near.y1) : (near.x0, near.x1)
            let tracks = layer.tracks.firstIndex(atLeast: across.0)..<layer.tracks.firstIndex(atLeast: across.1 + 1)
            let positions = layer.positions.firstIndex(atLeast: along.0)..<layer.positions.firstIndex(atLeast: along.1 + 1)
            for track in tracks {
                for position in [positions.lowerBound - 1, positions.upperBound - 1] where position >= 0 && position + 1 < layer.positions.count {
                    found.append(graph.node(index, track: track, position: position))
                }
            }
            for position in positions {
                for track in [tracks.lowerBound - 1, tracks.upperBound - 1] where track >= 0 && track + 1 < layer.tracks.count {
                    found.append(graph.firstJog + graph.node(index, track: track, position: position))
                }
            }
        }
        return found
    }
}
