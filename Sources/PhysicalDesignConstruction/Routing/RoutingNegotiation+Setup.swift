import PhysicalDesignModel

// The fixed metal, the pins of the nets and the order in which pins join.
extension RoutingNegotiation {
    /// Adds metal that no net can move.
    private func fix(_ layer: Int?, _ rect: Rect, net: Int32, instance: Int = -1, condition: ProcessRules.Master.SpacingCondition? = nil,
                     clearance: Int64 = 0, supply: Int = -1) {
        guard var fixed = fixedShape(layer, rect, net: net, instance: instance, condition: condition) else { return }
        (fixed.shape.clearance, fixed.shape.supply) = (clearance, Int32(supply))
        _ = field.fix(fixed.shape, on: fixed.layer)
    }

    /// Returns a shape that no net can move, or `nil` when no wire can come near its layer.
    func fixedShape(_ layer: Int?, _ rect: Rect, net: Int32, instance: Int, condition: ProcessRules.Master.SpacingCondition? = nil) -> (layer: Int, shape: MetalStore.Shape)? {
        guard let layer, field.store.holds(layer) else { return nil }
        var shape = MetalStore.Shape(rect: rect, net: net, width: rect.shortSide, statedSpacing: nil, instance: Int32(instance), isFixed: true)
        switch condition {
        case .minimumSpacing(let value): shape.statedSpacing = value
        case .effectiveWidth(let value): shape.width = value
        case nil: break
        }
        return (layer, shape)
    }

    func addFixedMetal(routed: Set<Int>) throws {
        var owner: [Terminal: Int32] = [:]
        for (index, net) in state.nets.enumerated() {
            try budget.spend(net.terminals.count + 1)
            for terminal in net.terminals { owner[terminal] = Int32(index) }
        }
        let none = MetalStore.noNet
        // A frame around the die keeps all metal inside it.
        let die = state.die, far: Int64 = 10 * unit
        for layer in graph.layers {
            for rect in [Rect(die.x0 - far, die.y0 - far, die.x0 - 1, die.y1 + far), Rect(die.x1 + 1, die.y0 - far, die.x1 + far, die.y1 + far),
                         Rect(die.x0 - far, die.y0 - far, die.x1 + far, die.y0 - 1), Rect(die.x0 - far, die.y1 + 1, die.x1 + far, die.y1 + far)] {
                fix(layer.process, rect, net: none, condition: .minimumSpacing(1))
            }
        }
        for port in state.ports {
            for shape in port.shapes { fix(rules.layerIndex(shape.layer), shape.rect, net: owner[.port(port.name)] ?? none, instance: state.instances.count) }
        }
        for (index, instance) in state.instances.enumerated() {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try budget.spend(master.obstructions.count + master.pins.reduce(1) { $0 + $1.shapes.count })
            for pin in master.pins {
                let net = owner[.pin(instance: instance.name, pin: pin.name)] ?? none
                for shape in pin.shapes { fix(rules.layerIndex(shape.layer), master.place(shape.rect, at: pose), net: net, instance: index) }
            }
            for obstruction in master.obstructions {
                fix(rules.layerIndex(obstruction.shape.layer), master.place(obstruction.shape.rect, at: pose), net: none, instance: index,
                    condition: obstruction.condition)
            }
        }
        for blockage in state.blockages { if let layer = blockage.layer { fix(rules.layerIndex(layer), blockage.rect, net: none) } }
        let definitions = rules.vias.merging(state.viaDefinitions.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        func fixVias(_ placed: [PhysicalState.Via], net: Int32) {
            for via in placed {
                guard let definition = definitions[via.definition] else { continue }
                fix(rules.layerIndex(definition.lower.layer), definition.lower.rect.offset(by: via.at), net: net)
                fix(rules.layerIndex(definition.upper.layer), definition.upper.rect.offset(by: via.at), net: net)
                for cut in definition.cuts { fix(rules.layerIndex(definition.cutLayer), cut.offset(by: via.at), net: net) }
            }
        }
        for (index, net) in state.supplyNets.enumerated() {
            try budget.spend(net.shapes.count + net.vias.count)
            for shape in net.shapes { fix(rules.layerIndex(shape.layer), shape.rect, net: none, supply: index) }
            fixVias(net.vias, net: none)
            // The shields of other nets go with their nets, so no shield of this request can rely on them.
            for shield in net.shields {
                try budget.spend(shield.shapes.count + shield.vias.count)
                for shape in shield.shapes { fix(rules.layerIndex(shape.layer), shape.rect, net: none) }
                fixVias(shield.vias, net: none)
            }
        }
        let wireRules = Dictionary(uniqueKeysWithValues: state.wireRules.map { ($0.name, $0) })
        for (index, net) in state.nets.enumerated() where !routed.contains(index) {
            let rule = net.rule.flatMap { wireRules[$0] }
            for wire in net.wires { fix(rules.layerIndex(wire.layer), wire.rect, net: Int32(index), clearance: rule?.values(of: wire)?.spacing ?? 0) }
            for patch in net.patches { fix(rules.layerIndex(patch.layer), patch.rect, net: Int32(index)) }
            fixVias(net.vias, net: Int32(index))
        }
    }

    func addJobs(_ nets: [Int]) throws {
        let placed = PlacedTerminals(state.instances, ports: state.ports, rules: rules)
        for net in nets {
            let ends = try state.nets[net].terminals.map { terminal in
                let shapes = placed.shapes(of: terminal)
                guard let center = NetPins.center(of: shapes) else {
                    throw Refusal(.inputContract, code: "unplaced_pin", subject: state.nets[net].name, "The pin \(Self.name(terminal)) has no position.",
                                  nets: [state.nets[net].name])
                }
                return (center: center, first: shapes[0], terminal: terminal)
            }.sorted { ($0.center, $0.first, $0.terminal) < ($1.center, $1.first, $1.terminal) }.map(\.terminal)
            let pins = try ends.enumerated().map { index, terminal in
                guard let pin = try pin(ifReachable: index, terminal, in: placed, net: net) else {
                    throw Refusal(.infeasible, code: "pin_access", subject: state.nets[net].name,
                                  "No track of the selected layers reaches the pin \(Self.name(terminal)) with a listed via.", nets: [state.nets[net].name])
                }
                return pin
            }
            jobs.append(Job(net: net, rule: ruleOfNet[net], pins: pins.map(\.pin), ends: ends, terminals: pins.map(\.antenna)))
            orderPins(of: jobs.count - 1)
        }
        // Short nets have the fewest ways, so they choose first.
        jobs.sort { ($0.extent, $0.pins.count, $0.pins[0].center, $0.net) < ($1.extent, $1.pins.count, $1.pins[0].center, $1.net) }
    }

    /// Returns a placed pin with its antenna values, or `nil` when no track reaches it.
    ///
    /// - Parameter everywhere: Whether to find every place of an access instead of some for each track.
    func pin(ifReachable index: Int, _ terminal: Terminal, in terminals: PlacedTerminals, net: Int,
             everywhere: Bool = false) throws -> (pin: Pin, antenna: NetAntenna.Terminal?)? {
        let shapes = terminals.shapes(of: terminal)
        guard let center = NetPins.center(of: shapes) else { return nil }
        let antenna = terminals.masterPin(of: terminal).flatMap { master, pin in
            let key = "\(master.name)/\(pin.name)", antenna = pinAntennas[key] ?? LayeredPinAntenna(pin, rules: rules)
            pinAntennas[key] = antenna
            return antenna
        }
        let placed = shapes.compactMap { shape in rules.layerIndex(shape.layer).map { (layer: $0, rect: shape.rect) } }
        let finder = PinAccessFinder(graph: graph, rules: rules, vias: vias, store: field.store, leaveMetal: leaveMetal, viaPrice: field.prices.via,
                                     isOpen: { [occupancy = field.occupancy] node, net in occupancy.isOpen(node, for: net) })
        var found = finder.accesses(terminal: index, net: Int32(net), shapes: placed, everywhere: everywhere)
        // Only a search of every place proves that none fits.
        if found.isEmpty, !everywhere { found = finder.accesses(terminal: index, net: Int32(net), shapes: placed, everywhere: true) }
        try budget.spend(found.count + 1)
        guard !found.isEmpty else { return nil }
        if let number = ruleOfNet[net] {
            found = accesses(found, inside: NetRule.zone(of: placed, taper: profiles[number].rule.taper), of: profiles[number])
            guard !found.isEmpty else { throw unreachableRule(terminal, net: net) }
        }
        let places = found.map { graph.point($0.layer, across: $0.across, at: $0.at) }
        let largestVia = vias.flatMap { [$0.lower.rect, $0.upper.rect] }.flatMap { [-$0.x0, -$0.y0, $0.x1, $0.y1] }.max() ?? 0
        var reach = places.dropFirst().reduce(Rect(places[0].x, places[0].y, places[0].x, places[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
            .expanded(x: largestVia + 2 * unit, y: largestVia + 2 * unit)
        for access in found { for leave in access.leaves where leave.hasMetal { for (_, metal) in leaveMetal.shapes(access, leave) { reach = reach.union(metal) } } }
        return (Pin(accesses: found, history: found.map { Array(repeating: 0, count: max(1, $0.vias.count)) },
                    leaveHistory: found.map { Array(repeating: 0, count: $0.leaves.count) }, center: Point(center.x / 2, center.y / 2), twiceCenter: center, metal: placed, reach: reach),
                antenna.map { NetAntenna.Terminal(antenna: $0, shapes: placed) })
    }

    /// Returns the ways from a pin whose wires on the layers of a rule stay in the surroundings of the pin.
    private func accesses(_ all: [PinAccess], inside zone: Rect, of profile: RuleProfile) -> [PinAccess] {
        all.compactMap { access in
            var access = access
            access.leaves.removeAll { leave in
                let turn = graph.point(access.layer, across: access.across, at: leave.turn)
                let node = graph.point(leave.layer, track: leave.track, at: graph.layers[leave.layer].positions[leave.position])
                let isNear = profile.layers[access.layer] == nil || zone.holds(graph.point(access.layer, across: access.across, at: access.at)) && zone.holds(turn)
                return !isNear || profile.layers[leave.layer] != nil && !zone.holds(node)
            }
            return access.leaves.isEmpty ? nil : access
        }
    }

    func unreachableRule(_ terminal: Terminal, net: Int) -> Refusal {
        let name = state.nets[net].name
        return Refusal(.unresolved, code: "unreachable_rule", subject: name,
                       "The search found no way from \(Self.name(terminal)) to a wire with the rule of the net inside the distance of the taper.", nets: [name])
    }

    /// Returns the rule of a net with the surroundings of its present pins.
    func rule(of job: Int) -> NetRule? {
        jobs[job].rule.map { number in
            NetRule(number: number, profile: profiles[number], zones: jobs[job].pins.map { NetRule.zone(of: $0.metal, taper: profiles[number].rule.taper) },
                    supply: Int32(profiles[number].rule.shield.flatMap { shield in state.supplyNets.firstIndex { $0.name == shield.supply } } ?? -1))
        }
    }

    static func name(_ terminal: Terminal) -> String {
        switch terminal {
        case .port(let port): "port \(port)"
        case .pin(let instance, let pin): "\(instance)/\(pin)"
        }
    }

    /// Sets the order in which the pins of a net join, its extent and its largest length.
    func orderPins(of job: Int) {
        let centers = jobs[job].pins.map(\.center), xs = centers.map(\.x), ys = centers.map(\.y)
        jobs[job].extent = (xs.max() ?? 0) - (xs.min() ?? 0) + (ys.max() ?? 0) - (ys.min() ?? 0)
        jobs[job].order = Self.order(centers)
        let exact = jobs[job].pins.map(\.twiceCenter)
        jobs[job].longest = maximumDetour + NetTrees.connections(of: exact).reduce(Int64(0)) { sum, pair in
            sum + abs(exact[pair.0].x - exact[pair.1].x) + abs(exact[pair.0].y - exact[pair.1].y)
        } / 2
    }

    /// Orders pins from the one nearest to the middle outward along a spanning tree.
    static func order(_ centers: [Point]) -> [Join] {
        let box = centers.reduce(Rect(centers[0].x, centers[0].y, centers[0].x, centers[0].y)) { $0.union(Rect($1.x, $1.y, $1.x, $1.y)) }
        func distance(_ a: Point, _ b: Point) -> Int64 { abs(a.x - b.x) + abs(a.y - b.y) }
        let first = centers.indices.min { (distance(centers[$0], box.center), centers[$0], $0) < (distance(centers[$1], box.center), centers[$1], $1) } ?? 0
        var neighbors = Array(repeating: [Int](), count: centers.count)
        for (a, b) in NetTrees.connections(of: centers) {
            neighbors[a].append(b)
            neighbors[b].append(a)
        }
        // The nearest pin that borders the tree joins next.
        var order = [Join(pin: first, near: first)], seen = Set([first]), heap = MinimumHeap()
        var near = Array(repeating: first, count: centers.count)
        func open(_ pin: Int) {
            for other in neighbors[pin] where !seen.contains(other) {
                near[other] = pin
                heap.push(.init(total: distance(centers[pin], centers[other]), rest: 0, node: Int32(other)))
            }
        }
        open(first)
        while let next = heap.pop() {
            guard seen.insert(Int(next.node)).inserted else { continue }
            order.append(Join(pin: Int(next.node), near: near[Int(next.node)]))
            open(Int(next.node))
        }
        return order
    }
}
