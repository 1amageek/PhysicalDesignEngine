import PhysicalDesignModel

extension StateChecks {
    /// Compares the selected nets with the layers, vias, lengths and track use that the request of a routing allows.
    func routingLimitsOutcome(_ scope: RoutingScope?) throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        let name = "Selected nets with two or more pins", source = "routing request"
        guard let scope else { return log.outcome(.routingLimits, scope: name, source: source, absent: "The revision is no routing.") }
        // A patch also closes gaps beside the pad of a via on the layer of a pin.
        let pads = scope.vias.compactMap { rules.vias[$0] }.flatMap { [$0.lower.layer, $0.upper.layer] }
        let layers = Set(scope.capacity.layers.map(\.layer) + pads), use = try TrackUse(state, capacity: scope.capacity, rules: rules, budget: budget)
        let pins = try NetPins(state, rules: rules, budget: budget), trees = try NetTrees(pins, budget: budget)
        var crowded: Set<[Int]> = []
        let wireRules = Dictionary(state.wireRules.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func addCrowdedTiles(_ tiles: [Int], _ layer: Int, _ net: String) {
            for tile in tiles where crowded.insert([layer, tile]).inserted {
                log.add(.init(rule: "trackCapacity", objects: [net], layer: use.layers[layer].name, region: use.rect(ofTile: tile),
                              measured: use.use[layer][tile], required: use.layers[layer].limits[tile]))
            }
        }
        for (index, net) in state.nets.enumerated() where scope.selects(net) && net.terminals.count > 1 {
            try budget.spend(net.wires.count + net.vias.count + 1)
            log.checkedObjects += 1
            if net.state != .connected { log.add(.init(rule: "connected", objects: [net.name])) }
            var length: Int64 = 0
            let rule = net.rule.flatMap { wireRules[$0] }
            for wire in net.wires {
                length += abs(wire.from.x - wire.to.x) + abs(wire.from.y - wire.to.y)
                guard let layer = scope.capacity.layers.firstIndex(where: { $0.layer == wire.layer }) else {
                    log.add(.init(rule: "routingLayer", objects: [net.name], layer: wire.layer, region: wire.rect))
                    continue
                }
                addCrowdedTiles(use.excess(under: wire, rule), layer, net.name)
            }
            for patch in net.patches where !layers.contains(patch.layer) { log.add(.init(rule: "routingLayer", objects: [net.name], layer: patch.layer, region: patch.rect)) }
            for via in net.vias where !scope.vias.contains(via.definition) { log.add(.init(rule: "routingVia", objects: [net.name, via.definition])) }
            let tree = trees.connections[trees.starts[index]..<trees.starts[index + 1]].reduce(Int64(0)) { $0 + $1.length } / 2
            if length > tree + scope.maximumDetour {
                log.add(.init(rule: "maximumDetour", objects: [net.name], measured: length, required: tree + scope.maximumDetour))
            }
        }
        for net in state.supplyNets {
            for shield in net.shields where scope.nets?.contains(shield.net) ?? true {
                try budget.spend(shield.shapes.count + 1)
                for shape in shield.shapes {
                    guard let layer = scope.capacity.layers.firstIndex(where: { $0.layer == shape.layer }) else { continue }
                    addCrowdedTiles(use.excess(underShield: shape), layer, shield.net)
                }
            }
        }
        try addRuleViolations(scope, to: &log)
        return log.outcome(.routingLimits, scope: name, source: source, absent: "The routing selects no net with two pins.")
    }

    /// Reports cells on selected nets that are no protection cells of the request.
    func addForeignProtection(_ scope: RoutingScope, to log: inout ViolationLog) throws {
        let inserted = Dictionary(state.instances.lazy.filter { $0.origin == .physicalOnly }.map { ($0.name, $0.master) }, uniquingKeysWith: { first, _ in first })
        for net in state.nets where scope.selects(net) {
            try budget.spend(net.terminals.count + 1)
            for case .pin(let instance, _) in net.terminals {
                guard let master = inserted[instance], master != scope.protection else { continue }
                log.add(.init(rule: "protectionMaster", objects: [instance, master]))
            }
        }
    }
}
