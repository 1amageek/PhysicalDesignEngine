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

    /// Returns the metal of an element on a process layer.
    func metal(of element: Int, on layer: Int) -> [Rect] {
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
