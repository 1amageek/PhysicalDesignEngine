import PhysicalDesignModel

extension ConductorChecks {
    /// Compares the wires of nets with a nondefault rule with the width and the spacing of the rule.
    func wireRulesOutcome(_ state: PhysicalState) throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        let wireRules = Dictionary(state.wireRules.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for net in state.nets {
            try budget.spend(net.wires.count + 1)
            let rule = net.rule.flatMap { wireRules[$0] }, own = conductors.netIndices[net.name] ?? ConductorSet.noNet
            if rule != nil { log.checkedObjects += 1 }
            for wire in net.wires {
                guard let index = rules.layerIndex(wire.layer) else { continue }
                if wire.role == .taper {
                    guard rule?.layers.contains(where: { $0.layer == wire.layer }) == true else {
                        log.add(.init(rule: "taperWithoutRule", objects: [net.name], layer: wire.layer, region: wire.rect))
                        continue
                    }
                    if wire.width != rules.layers[index].width {
                        log.add(.init(rule: "taperWidth", objects: [net.name], layer: wire.layer, region: wire.rect, measured: wire.width, required: rules.layers[index].width))
                    }
                    continue
                }
                guard let values = rule?.values(of: wire) else { continue }
                if wire.width != values.width {
                    log.add(.init(rule: "ruleWidth", objects: [net.name], layer: wire.layer, region: wire.rect, measured: wire.width, required: values.width))
                }
                let near = indices[index].indices(touching: wire.rect.expanded(x: values.spacing, y: values.spacing))
                try budget.spend(near.count)
                for shape in near.sorted() {
                    let other = conductors.shapes[index][shape]
                    // Metal that touches the wire is a short.
                    guard other.net != own || own == ConductorSet.noNet, other.shielded == ConductorSet.noNet || other.shielded != own,
                          !wire.rect.touches(other.rect) else { continue }
                    let gap = wire.rect.gap(to: other.rect)
                    guard gap.x * gap.x + gap.y * gap.y < values.spacing * values.spacing else { continue }
                    log.add(.init(rule: "ruleSpacing", objects: [net.name, conductors.name(of: other.net)], layer: wire.layer,
                                  region: RectCover.region(between: wire.rect, other.rect), measured: max(gap.x, gap.y), required: values.spacing))
                }
            }
        }
        return log.outcome(.wireRules, scope: "Wires of nets with a nondefault rule", source: "wire rules of the state", absent: "No net has a nondefault rule.")
    }
}
