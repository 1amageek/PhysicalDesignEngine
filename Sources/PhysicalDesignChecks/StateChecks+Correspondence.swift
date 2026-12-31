import PhysicalDesignModel

extension StateChecks {
    func correspondenceOutcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        if state.designName != design.name {
            log.add(.init(rule: "designName", objects: [state.designName, design.name]))
        }
        try budget.spend(design.instances.count + design.ports.count)
        let expected = Dictionary(design.instances.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var found: Set<String> = []
        var bufferPins: [String: Set<Terminal>] = [:]
        // How many nets each protection cell joins.
        var protections: [String: Int] = [:]
        for instance in state.instances {
            try budget.spend()
            log.checkedObjects += 1
            switch instance.origin {
            case .mapped:
                found.insert(instance.name)
                guard let original = expected[instance.name] else {
                    log.add(.init(rule: "unknownInstance", objects: [instance.name]))
                    continue
                }
                if original.master != instance.master {
                    log.add(.init(rule: "master", objects: [instance.name, instance.master, original.master]))
                }
            case .buffer, .physicalOnly, .fill:
                if expected[instance.name] != nil {
                    log.add(.init(rule: "insertedIdentity", objects: [instance.name]))
                }
                if instance.reason.isEmpty { log.add(.init(rule: "insertionReason", objects: [instance.name])) }
                if instance.origin == .physicalOnly, rules.masters[instance.master]?.protectionPin != nil { protections[instance.name] = 0 }
                if instance.origin == .buffer {
                    bufferPins[instance.name] = []
                    if !bufferMasters.contains(instance.master) {
                        log.add(.init(rule: "bufferFunction", objects: [instance.name, instance.master]))
                    }
                }
            }
        }
        for instance in design.instances where !found.contains(instance.name) {
            log.add(.init(rule: "missingInstance", objects: [instance.name]))
        }
        let ports = Dictionary(state.ports.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for port in design.ports {
            log.checkedObjects += 1
            if ports[port.name]?.direction != port.direction {
                log.add(.init(rule: "port", objects: [port.name, port.direction.rawValue]))
            }
        }
        let designPorts = Set(design.ports.map(\.name))
        for port in state.ports where !designPorts.contains(port.name) {
            log.add(.init(rule: "unknownPort", objects: [port.name]))
        }

        // Contract each buffer output net into the net that drives the buffer.
        let nets = Dictionary(state.nets.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var contracted: [String: Set<Terminal>] = [:]
        for net in state.nets {
            var root = net.name
            var visited: Set<String> = [root]
            while let parent = nets[root]?.parent {
                try budget.spend()
                guard nets[parent] != nil, visited.insert(parent).inserted else {
                    log.add(.init(rule: "parentNet", objects: [net.name, parent]))
                    break
                }
                root = parent
            }
            var kept: Set<Terminal> = []
            for terminal in net.terminals {
                try budget.spend()
                if case .pin(let instance, _) = terminal, bufferPins[instance] != nil {
                    bufferPins[instance]?.insert(terminal)
                } else if case .pin(let instance, _) = terminal, let count = protections[instance] {
                    // Its only signal pin drives nothing, so removing it changes no function.
                    protections[instance] = count + 1
                } else if !kept.insert(terminal).inserted {
                    log.add(.init(rule: "repeatedTerminal", objects: [net.name, Self.describe(terminal)]))
                }
            }
            contracted[root, default: []].formUnion(kept)
        }
        for (name, count) in protections.sorted(by: { $0.key < $1.key }) where count != 1 {
            log.add(.init(rule: "protectionCell", objects: [name], measured: Int64(count), required: 1))
        }
        let golden = design.terminals()
        for name in Set(golden.keys).union(contracted.keys).sorted() {
            log.checkedObjects += 1
            if golden[name] == nil { log.add(.init(rule: "unknownNet", objects: [name])) }
            let expected = golden[name] ?? [], actual = contracted[name] ?? []
            try budget.spend(expected.count + 1)
            for terminal in expected.subtracting(actual).sorted() {
                log.add(.init(rule: "missingConnection", objects: [name, Self.describe(terminal)]))
            }
            for terminal in actual.subtracting(expected).sorted() {
                log.add(.init(rule: "addedConnection", objects: [name, Self.describe(terminal)]))
            }
        }
        try checkBuffers(bufferPins, nets: nets, &log)
        return log.outcome(.designCorrespondence, scope: "Instances, masters, ports and signal connections after contraction",
                           source: "mapped design")
    }

    /// A buffer joins its input net to an output net whose parent is that input net.
    private func checkBuffers(_ pins: [String: Set<Terminal>], nets: [String: PhysicalState.Net],
                              _ log: inout ViolationLog) throws {
        guard !pins.isEmpty else { return }
        var netOf: [Terminal: String] = [:]
        for net in state.nets { for terminal in net.terminals { netOf[terminal] = net.name } }
        let masters = Dictionary(state.instances.map { ($0.name, $0.master) }, uniquingKeysWith: { first, _ in first })
        let parents = nets.compactMapValues(\.parent)
        var driven: Set<String> = []
        for name in pins.keys.sorted() {
            try budget.spend()
            let master = masters[name].flatMap { rules.masters[$0] }
            func attached(_ direction: PortDirection) -> [String] {
                (master?.pins ?? []).filter { $0.direction == direction && ($0.use == .signal || $0.use == .clock) }
                    .compactMap { netOf[.pin(instance: name, pin: $0.name)] }
            }
            let inputs = attached(.input), outputs = attached(.output)
            guard inputs.count == 1, outputs.count == 1, parents[outputs[0]] == inputs[0] else {
                log.add(.init(rule: "bufferConnection", objects: [name] + inputs + outputs))
                continue
            }
            driven.insert(outputs[0])
        }
        for net in state.nets where net.parent != nil && !driven.contains(net.name) {
            log.add(.init(rule: "parentWithoutBuffer", objects: [net.name]))
        }
    }

    static func describe(_ terminal: Terminal) -> String {
        switch terminal {
        case .port(let name): "port \(name)"
        case .pin(let instance, let pin): "\(instance)/\(pin)"
        }
    }
}
