import PhysicalDesignModel

/// Measures the wires and vias of the signal nets.
struct RoutingMeasurement {
    let rules: ProcessRules

    func measurements(of state: PhysicalState, parameters: RoutingParameters) -> [Measurement] {
        var lengths: [String: Int64] = [:], single: [String: Int64] = [:], multiple: [String: Int64] = [:]
        let definitions = rules.vias.merging(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for net in state.nets {
            for wire in net.wires { lengths[wire.layer, default: 0] += abs(wire.from.x - wire.to.x) + abs(wire.from.y - wire.to.y) }
            for via in net.vias {
                guard let definition = definitions[via.definition] else { continue }
                if definition.cuts.count > 1 { multiple[definition.cutLayer, default: 0] += 1 } else { single[definition.cutLayer, default: 0] += 1 }
            }
        }
        return lengths.sorted { $0 < $1 }.map { Measurement(name: "wireLength", subject: $0.key, unit: "dbu", value: $0.value) }
            + single.sorted { $0 < $1 }.map { Measurement(name: "singleCutVias", subject: $0.key, unit: "count", value: $0.value) }
            + multiple.sorted { $0 < $1 }.map { Measurement(name: "multiCutVias", subject: $0.key, unit: "count", value: $0.value) }
    }
}
