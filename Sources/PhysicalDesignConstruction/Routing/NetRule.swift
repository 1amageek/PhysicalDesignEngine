import PhysicalDesignModel

/// The nondefault widths and distances of one rule on the layers of a track graph.
struct RuleProfile: Sendable {
    struct Values: Sendable {
        let width: Int64
        let spacing: Int64
        /// The width of the shield and its distance from the wire.
        let shield: (width: Int64, distance: Int64)?
    }

    let rule: RoutingRule
    /// The values of each layer of the graph, or `nil` where the process counts.
    let layers: [Values?]

    init(_ rule: RoutingRule, graph: TrackGraph, rules: ProcessRules) {
        self.rule = rule
        layers = graph.layers.map { layer in
            let name = rules.layers[layer.process].name
            guard let values = rule.layers.first(where: { $0.layer == name }) else { return nil }
            return Values(width: values.width, spacing: values.spacing, shield: rule.shield?.layers.first { $0.layer == name }.map { ($0.width, $0.spacing) })
        }
    }
}

/// The rule of one net with the surroundings of its pins, in which wires follow the process.
struct NetRule: Sendable {
    /// The number of the profile, which has its own marks of occupancy.
    let number: Int
    let profile: RuleProfile
    /// For each pin the box around its shapes, grown by the distance of the taper.
    let zones: [Rect]
    /// The index of the supply net of the shield, or -1.
    let supply: Int32

    static func zone(of metal: [(layer: Int, rect: Rect)], taper: Int64) -> Rect {
        metal.dropFirst().reduce(metal[0].rect) { $0.union($1.rect) }.expanded(x: taper, y: taper)
    }

    /// Returns whether the surroundings of one pin hold both points.
    func isTapered(_ first: Point, _ second: Point) -> Bool {
        zones.contains { $0.holds(first) && $0.holds(second) }
    }
}

extension Rect {
    /// Returns whether a point lies inside or on the edge.
    func holds(_ point: Point) -> Bool { point.x >= x0 && point.x <= x1 && point.y >= y0 && point.y <= y1 }
}
