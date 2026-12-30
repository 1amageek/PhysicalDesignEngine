import PhysicalDesignModel

/// Evaluates whether wells reach their supply.
///
/// Wells of placed cells that share an edge are one well. A pin that has a well shape and
/// metal connects the well to that metal.
struct WellChecks {
    private static let scope = "Wells that cell abstracts of placed cells describe; the p wells are one substrate"

    let state: PhysicalState
    let rules: ProcessRules
    let limit: Int
    let budget: ExecutionBudget
    /// Whether the metal of a terminal reaches a declared source of the net.
    let isSupplied: (Terminal, String) -> Bool

    private struct Shape {
        let rect: Rect
        let kind: ProcessRules.Master.Well.Kind
        let terminal: String
        let net: String?
        /// Whether the shape belongs to a pin.
        let isPin: Bool
        let isContact: Bool
    }

    func outcome() throws -> CheckOutcome {
        var log = ViolationLog(limit: limit)
        let source = "Well shapes of cell abstracts"
        // A pin with shapes on no metal is part of a well, also when no property declares the kind of its layer.
        guard rules.masters.values.contains(where: { !$0.wells.isEmpty || $0.pins.contains(where: \.isWellOnly) }) else {
            return CheckOutcome(name: .wellSupply, scope: Self.scope, source: source, isRequired: false, checkedObjects: 0,
                                outcome: .notApplicable, reason: "The cell abstracts of the process describe no well.")
        }
        var shapes: [Shape] = []
        var undescribed: Set<String> = []
        for instance in state.instances {
            guard let pose = instance.pose, let master = rules.masters[instance.master] else { continue }
            try budget.spend(master.wells.count + 1)
            // Cells of rows continue the wells of their neighbors. Macros keep their wells inside.
            if master.wells.isEmpty, master.site != nil { undescribed.insert(master.name) }
            let domain = state.domain(at: master.outline(at: pose).center)
            for well in master.wells {
                let pin = well.pin.flatMap { name in master.pins.first { $0.name == name } }
                let net = pin.flatMap { domain?.pinNets[$0.name] }
                let isContact = pin.map { !$0.shapes.isEmpty } ?? false
                shapes.append(Shape(rect: master.place(well.rect, at: pose), kind: well.kind,
                                    terminal: "\(instance.name)/\(well.pin ?? "well")", net: net, isPin: pin != nil,
                                    isContact: isContact && net.map { isSupplied(.pin(instance: instance.name, pin: well.pin ?? ""), $0) } == true))
            }
        }
        for shape in shapes where shape.isPin && shape.net == nil {
            log.add(.init(rule: "pinWithoutNet", objects: [shape.terminal], region: shape.rect))
        }
        for group in try regions(shapes) {
            log.checkedObjects += 1
            let members = group.map { shapes[$0] }
            guard let first = members.first else { continue }
            let box = members.dropFirst().reduce(first.rect) { $0.union($1.rect) }
            let name = members.first(where: \.isPin)?.terminal ?? first.terminal
            let nets = Set(members.compactMap(\.net)).sorted()
            if nets.count > 1 { log.add(.init(rule: "wellNet", objects: [name] + nets, region: box)) }
            if !members.contains(where: \.isContact) {
                log.add(.init(rule: "wellContact", objects: [name] + nets, region: box))
            }
        }
        var outcome = log.outcome(.wellSupply, scope: Self.scope, source: source, isRequired: false,
                                  absent: "No placed cell describes a well.")
        if let example = undescribed.sorted().first {
            outcome.reason = "The abstracts of \(undescribed.count) placed masters, for example \(example), describe no well on a layer that LEF58_TYPE declares as one. Wells next to them are unknown."
            if outcome.outcome != .violated { outcome.outcome = .notEvaluated }
        }
        return outcome
    }

    /// Returns the shapes of each well in the order of their first shape.
    private func regions(_ shapes: [Shape]) throws -> [[Int]] {
        var sets = DisjointSet(count: shapes.count)
        let index = SpatialIndex(shapes.map(\.rect))
        var substrate: Int?
        for (first, shape) in shapes.enumerated() {
            guard shape.kind == .n else {
                // The abstracts mark a point of the p well. Its extent is the area without n well.
                if let substrate { sets.join(substrate, first) } else { substrate = first }
                continue
            }
            let touching = index.indices(touching: shape.rect)
            try budget.spend(touching.count)
            for second in touching where second > first && shapes[second].kind == .n {
                guard let shared = shape.rect.intersection(shapes[second].rect), shared.width > 0 || shared.height > 0 else { continue }
                sets.join(first, second)
            }
        }
        var groups: [Int: [Int]] = [:]
        for number in shapes.indices { groups[sets.find(number), default: []].append(number) }
        return groups.sorted { $0.key < $1.key }.map(\.value)
    }
}
