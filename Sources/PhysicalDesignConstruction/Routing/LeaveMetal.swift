import PhysicalDesignModel

/// The metal that joins a pin access to the nodes of its leaves.
struct LeaveMetal {
    let graph: TrackGraph
    let rules: ProcessRules
    /// The via master above each layer of the graph but the last.
    let vias: [ViaDefinition]

    /// Returns the wires, pads and cuts of a leave with their process layers.
    func shapes(_ access: PinAccess, _ leave: PinAccess.Leave) -> [(layer: Int, rect: Rect)] {
        let layer = graph.layers[access.layer], landing = graph.layers[leave.layer]
        let track = landing.tracks[leave.track], node = landing.positions[leave.position]
        var found: [(layer: Int, rect: Rect)] = []
        if leave.turn != access.at {
            found.append((layer.process, graph.metal(access.layer, across: access.across, from: min(access.at, leave.turn), to: max(access.at, leave.turn))))
        }
        guard leave.layer == access.layer else {
            // The wire of the other layer runs along its track, which crosses the access at the turn.
            let via = vias[min(access.layer, leave.layer)], at = graph.point(access.layer, across: access.across, at: leave.turn)
            for part in [via.lower, via.upper] { if let process = rules.layerIndex(part.layer) { found.append((process, part.rect.offset(by: at))) } }
            if let process = rules.layerIndex(via.cutLayer) { found += via.cuts.map { (process, $0.offset(by: at)) } }
            if node != access.across {
                found.append((landing.process, graph.metal(leave.layer, across: track, from: min(node, access.across), to: max(node, access.across))))
            }
            return found
        }
        if track != access.across {
            found.append((layer.process, graph.crossMetal(access.layer, at: leave.turn, from: min(track, access.across), to: max(track, access.across))))
        }
        if node != leave.turn { found.append((layer.process, graph.metal(access.layer, across: track, from: min(leave.turn, node), to: max(leave.turn, node)))) }
        return found
    }
}
