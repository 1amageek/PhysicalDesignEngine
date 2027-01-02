import PhysicalDesignModel

// The metal of the elements of the graph.
extension RoutingField {
    /// Returns the edges of a process layer whose center lines lie inside a rectangle.
    func edges(on process: Int, under rect: Rect) -> [Int] {
        guard let index = graph.layers.firstIndex(where: { $0.process == process }) else { return [] }
        let layer = graph.layers[index]
        let across = layer.isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1), along = layer.isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
        let first = max(0, layer.positions.firstIndex(atLeast: along.0) - 1), end = min(layer.positions.count - 1, layer.positions.firstIndex(atLeast: along.1))
        let tracks = layer.tracks.firstIndex(atLeast: across.0)..<layer.tracks.firstIndex(atLeast: across.1 + 1)
        return tracks.flatMap { track in (first..<max(first, end)).map { graph.node(index, track: track, position: $0) } }
    }

    /// Returns the metal of an element on a process layer, with the shield of a rule.
    func metal(of element: Int, on layer: Int, _ rule: NetRule?) -> [Rect] {
        if let rule, let ends = graph.ends(of: element), graph.layers[ends.layer].process == layer, let values = rule.profile.layers[ends.layer],
           !rule.isTapered(ends.first, ends.second) {
            let place = graph.layers[ends.layer], box = Rect(ends.first.x, ends.first.y, ends.second.x, ends.second.y), half = values.width / 2
            let wire = box.expanded(x: half, y: half)
            guard let shield = values.shield, case .edge = graph.element(element) else { return [wire] }
            let reach = half + shield.distance + shield.width
            return [wire, place.isHorizontal ? box.expanded(x: 0, y: reach) : box.expanded(x: reach, y: 0)]
        }
        switch graph.element(element) {
        case .edge(let index, let track, let position):
            let place = graph.layers[index]
            return place.process == layer ? [graph.metal(index, track: track, from: place.positions[position], to: place.positions[position + 1])] : []
        case .jog(let index, let track, let position):
            let place = graph.layers[index]
            return place.process == layer ? [graph.crossMetal(index, at: place.positions[position], from: place.tracks[track], to: place.tracks[track + 1])] : []
        case .via(let index, _, _):
            let at = graph.point(ofVia: element - graph.nodeCount), via = vias[builder.assumed[index]]
            if graph.layers[index].process == layer { return [via.lower.rect.offset(by: at)] }
            if graph.layers[index + 1].process == layer { return [via.upper.rect.offset(by: at)] }
            return rules.layerIndex(via.cutLayer) == layer ? via.cuts.map { $0.offset(by: at) } : []
        }
    }
}
