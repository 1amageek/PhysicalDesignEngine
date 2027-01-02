import PhysicalDesignModel

// The nondefault rules and shields that a routing request states.
extension StateChecks {
    /// Compares the rules, tapers and shields of the selected nets with the request.
    func addRuleViolations(_ scope: RoutingScope, to log: inout ViolationLog) throws {
        var requested: [String: RoutingRule] = [:]
        for rule in scope.rules { for net in rule.nets { requested[net] = rule } }
        let recorded = Dictionary(state.wireRules.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var shields: [String: [(supply: String, shield: Shield)]] = [:]
        for net in state.supplyNets { for shield in net.shields { shields[shield.net, default: []].append((net.name, shield)) } }
        let instances = Dictionary(state.instances.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let ports = Dictionary(state.ports.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        /// Returns the box around the shapes of a pin.
        func box(_ terminal: Terminal) -> Rect? {
            let rects: [Rect]
            switch terminal {
            case .port(let name): rects = ports[name]?.shapes.map(\.rect) ?? []
            case .pin(let name, let pin):
                guard let instance = instances[name], let pose = instance.pose, let master = rules.masters[instance.master] else { return nil }
                rects = master.pins.first { $0.name == pin }?.shapes.map { master.place($0.rect, at: pose) } ?? []
            }
            return rects.first.map { rects.dropFirst().reduce($0) { $0.union($1) } }
        }

        for net in state.nets where scope.selects(net) {
            try budget.spend(net.wires.count + 1)
            // A net without wires needs no rule.
            let rule = net.terminals.count > 1 ? requested[net.name] : nil
            let isSame = if let rule { net.rule == rule.name && recorded[rule.name].map { $0.layers.sorted() } == rule.wireRule.layers } else { net.rule == nil }
            if !isSame { log.add(.init(rule: "requestedRule", objects: [net.name, rule?.name ?? "none", net.rule ?? "none"])) }
            let tapered = net.wires.filter { $0.role == .taper }
            if let rule, !tapered.isEmpty {
                let places = net.terminals.compactMap { box($0)?.expanded(x: rule.taper, y: rule.taper) }
                for wire in tapered where !places.contains(where: { $0.contains(Rect(wire.from.x, wire.from.y, wire.from.x, wire.from.y)) && $0.contains(Rect(wire.to.x, wire.to.y, wire.to.x, wire.to.y)) }) {
                    log.add(.init(rule: "taperDistance", objects: [net.name], layer: wire.layer, region: wire.rect, required: rule.taper))
                }
            }
            try addShieldViolations(net, rule, shields[net.name] ?? [], scope, to: &log)
        }
    }

    /// Reports metal of a shield that is not at its place beside a wire, and a shield that covers too little.
    private func addShieldViolations(_ net: PhysicalState.Net, _ rule: RoutingRule?, _ shields: [(supply: String, shield: Shield)], _ scope: RoutingScope,
                                     to log: inout ViolationLog) throws {
        for entry in shields where entry.supply != rule?.shield?.supply {
            log.add(.init(rule: "requestedShield", objects: [net.name, rule?.shield?.supply ?? "none", entry.supply]))
        }
        guard let rule, let shielding = rule.shield else { return }
        let shield = shields.first { $0.supply == shielding.supply }?.shield ?? Shield(net: net.name, shapes: [], vias: [])
        for via in shield.vias where !scope.vias.contains(via.definition) { log.add(.init(rule: "routingVia", objects: [net.name, shielding.supply, via.definition])) }
        var isPlaced = Array(repeating: false, count: shield.shapes.count), covered: Int64 = 0, total: Int64 = 0
        for wire in net.wires where wire.role != .taper {
            total += abs(wire.from.x - wire.to.x) + abs(wire.from.y - wire.to.y)
            guard let values = shielding.layers.first(where: { $0.layer == wire.layer }), let layer = rules.layer(wire.layer) else { continue }
            let isHorizontal = layer.direction == .horizontal
            guard isHorizontal ? wire.from.y == wire.to.y : wire.from.x == wire.to.x else { continue }
            try budget.spend(shield.shapes.count + 1)
            let metal = wire.rect
            /// Returns the parts of the wire beside which the shield lies on one side.
            func parts(isAbove: Bool) -> [(low: Int64, high: Int64)] {
                let edge = isHorizontal ? (isAbove ? metal.y1 : metal.y0) : (isAbove ? metal.x1 : metal.x0)
                let across = isAbove ? (edge + values.spacing, edge + values.spacing + values.width) : (edge - values.spacing - values.width, edge - values.spacing)
                let ends = isHorizontal ? (wire.from.x, wire.to.x) : (wire.from.y, wire.to.y), low = min(ends.0, ends.1), high = max(ends.0, ends.1)
                var found: [(low: Int64, high: Int64)] = []
                for (index, shape) in shield.shapes.enumerated() where shape.layer == wire.layer {
                    let rect = shape.rect, along = isHorizontal ? (rect.x0, rect.x1) : (rect.y0, rect.y1)
                    guard (isHorizontal ? (rect.y0, rect.y1) : (rect.x0, rect.x1)) == across, along.0 <= high, along.1 >= low else { continue }
                    isPlaced[index] = true
                    found.append((max(low, along.0), min(high, along.1)))
                }
                return found.sorted { $0 < $1 }
            }
            covered += Self.commonLength(parts(isAbove: false), parts(isAbove: true))
        }
        for (index, shape) in shield.shapes.enumerated() where !isPlaced[index] {
            log.add(.init(rule: "shieldPlace", objects: [net.name, shielding.supply], layer: shape.layer, region: shape.rect))
        }
        if covered.multipliedFullWidth(by: 1_000_000) < total.multipliedFullWidth(by: shielding.coveragePPM) {
            log.add(.init(rule: "shieldCoverage", objects: [net.name], measured: Int64(Double(covered) / Double(total) * 1e6), required: shielding.coveragePPM))
        }
    }

    /// Returns the length that two sorted lists of intervals both cover.
    private static func commonLength(_ first: [(low: Int64, high: Int64)], _ second: [(low: Int64, high: Int64)]) -> Int64 {
        func joined(_ parts: [(low: Int64, high: Int64)]) -> [(low: Int64, high: Int64)] {
            var found: [(low: Int64, high: Int64)] = []
            for part in parts {
                if let last = found.last, part.low <= last.high { found[found.count - 1].high = max(last.high, part.high) } else { found.append(part) }
            }
            return found
        }
        let first = joined(first), second = joined(second)
        var sum: Int64 = 0, one = 0, other = 0
        while one < first.count, other < second.count {
            sum += max(0, min(first[one].high, second[other].high) - max(first[one].low, second[other].low))
            if first[one].high < second[other].high { one += 1 } else { other += 1 }
        }
        return sum
    }
}
