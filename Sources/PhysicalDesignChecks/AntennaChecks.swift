import PhysicalDesignModel

/// Computes the charge that each gate can collect while the layers are built from bottom to top.
///
/// A conductor belongs to a gate only through metal of the same or a lower layer, as at the time
/// when the conductor is etched. The final connectivity would give the wrong gates.
struct AntennaChecks {
    /// A ratio of one gate pin after one layer.
    struct Measurement {
        let terminal: Terminal
        let layer: String
        let kind: AntennaRules.Kind
        let ratio: Double
        let limit: Double?
    }

    /// The declared areas of a pin, resolved for each layer.
    private struct Pin {
        struct Gate {
            let oxide: AntennaRules.Oxide
            let areas: [Double]
            let ratios: [Double?]
            let sideRatios: [Double?]
        }
        let gates: [Gate]
        /// Diffusion area on each layer, or `nil` where the pin reaches none.
        let diffusion: [Double?]
        let areas: [Double]
        let sideAreas: [Double]
        /// Whether the source tells how much gate area is behind the pin.
        let isKnown: Bool
    }

    private struct GateState {
        let node: Int
        let pin: Pin
        let gate: Pin.Gate
        var ratio = 0.0
        var sideRatio = 0.0
        var cutRatio = 0.0
        var isUnknown = false
    }

    private static let scope = "Gate pins of cells on routed signal nets, with metal and gates of this design only"

    let state: PhysicalState
    let rules: ProcessRules
    let conductors: ConductorSet
    let metal: ConductorChecks
    let limit: Int
    let budget: ExecutionBudget

    func outcome(observe: (Measurement) -> Void = { _ in }) throws -> CheckOutcome {
        let source = "LAYER ANTENNA and PIN ANTENNA statements"
        let routed = Set(state.nets.filter(\.isRouted).compactMap { conductors.netIndices[$0.name] })
        guard !routed.isEmpty else { return absent(source, "No signal net has a wire.") }
        guard rules.layers.contains(where: { !$0.antenna.isEmpty }) else { return absent(source, "The process states no antenna ratio.") }

        let offset = metal.componentCount, count = offset + conductors.terminals.count
        let pins = resolvedPins(on: routed)
        var firstLayer = [Int?](repeating: nil, count: conductors.terminals.count)
        var regions = [Rect?](repeating: nil, count: conductors.terminals.count)
        var gates: [GateState] = []
        var unknown: Set<String> = []
        for (terminal, pin) in pins.enumerated() {
            guard let pin else { continue }
            if !pin.isKnown { unknown.insert(conductors.name(of: conductors.terminals[terminal].net)) }
            gates += pin.gates.map { GateState(node: terminal, pin: pin, gate: $0) }
        }
        var cuts = [[ConductorSet.Cut]](repeating: [], count: rules.layers.count)
        for cut in conductors.cuts where routed.contains(cut.net) { cuts[cut.layer].append(cut) }

        var log = ViolationLog(limit: limit)
        var sets = DisjointSet(count: count)
        let squareMicron = Double(rules.databaseUnitsPerMicron) * Double(rules.databaseUnitsPerMicron)
        for (index, layer) in rules.layers.enumerated() {
            var areas: [Int: Double] = [:], sides: [Int: Double] = [:]
            if layer.kind == .routing {
                // Cuts to the layer below conduct now.
                for cut in cuts[..<index].joined() where cut.upper == index {
                    try budget.spend()
                    let joined = metal.components(on: cut.lower, under: cut) + metal.components(on: index, under: cut)
                    for component in joined.dropFirst() { sets.join(joined[0], component) }
                }
                var pieces: Set<Int> = []
                for (number, shape) in conductors.shapes[index].enumerated() where routed.contains(shape.net) {
                    try budget.spend()
                    let component = metal.component(of: number, on: index)
                    pieces.insert(component)
                    guard shape.terminal >= 0 else { continue }
                    sets.join(component, offset + shape.terminal)
                    if firstLayer[shape.terminal] == nil {
                        firstLayer[shape.terminal] = index
                        regions[shape.terminal] = shape.rect
                    }
                }
                // Addition in a fixed order keeps the last digits of the sums.
                for piece in pieces.sorted() {
                    let size = try metal.size(of: piece), root = sets.find(piece)
                    areas[root, default: 0] += Double(size.area) / squareMicron
                    sides[root, default: 0] += Double(size.perimeter) / Double(rules.databaseUnitsPerMicron) * (layer.thickness ?? 0)
                }
            } else {
                var seen: Set<Rect> = []
                for cut in cuts[index] where seen.insert(cut.rect).inserted {
                    try budget.spend()
                    guard let below = metal.components(on: cut.lower, under: cut).first else { continue }
                    areas[sets.find(below), default: 0] += Double(cut.rect.area) / squareMicron
                }
            }

            // What each conductor reaches at this time.
            var diffusion: [Int: Double] = [:], open: Set<Int> = []
            for (terminal, pin) in pins.enumerated() {
                guard let pin, let first = firstLayer[terminal], first <= index else { continue }
                try budget.spend()
                let root = sets.find(offset + terminal)
                if pin.areas[index] > 0 { areas[root, default: 0] += pin.areas[index] }
                if pin.sideAreas[index] > 0 { sides[root, default: 0] += pin.sideAreas[index] }
                if let area = pin.diffusion[index] { diffusion[root, default: 0] += area }
                if !pin.isKnown { open.insert(root) }
            }
            var gateAreas: [AntennaRules.Oxide: [Int: Double]] = [:]
            for gate in gates {
                guard let first = firstLayer[gate.node], first <= index else { continue }
                gateAreas[gate.gate.oxide, default: [:]][sets.find(offset + gate.node), default: 0] += gate.gate.areas[index]
            }

            for number in gates.indices {
                let gate = gates[number].gate, pin = gates[number].pin, node = gates[number].node
                try budget.spend()
                var root: Int?, area = 0.0, side = 0.0, total = 0.0
                if let first = firstLayer[node], first <= index {
                    let found = sets.find(offset + node)
                    root = found
                    area = areas[found] ?? 0
                    side = sides[found] ?? 0
                    total = gateAreas[gate.oxide]?[found] ?? 0
                    if open.contains(found) { gates[number].isUnknown = true }
                }
                if gates[number].isUnknown { continue }
                func ratio(_ area: Double) -> Double { total > 0 ? area / total : 0 }
                /// A declared ratio already contains the metal inside the cell.
                func cumulative(_ previous: Double, _ area: Double, inside: Double, declared: Double?) -> Double {
                    let sum = previous + ratio(area)
                    return declared.map { max(sum, $0 + ratio(max(0, area - inside))) } ?? sum
                }
                var measured: [(AntennaRules.Kind, Double)] = [(.area, ratio(area))]
                if layer.kind == .routing {
                    gates[number].ratio = cumulative(gates[number].ratio, area, inside: root == nil ? 0 : pin.areas[index], declared: gate.ratios[index])
                    gates[number].sideRatio = cumulative(gates[number].sideRatio, side, inside: root == nil ? 0 : pin.sideAreas[index],
                                                         declared: gate.sideRatios[index])
                    measured += [(.cumulativeArea, gates[number].ratio), (.sideArea, ratio(side)), (.cumulativeSideArea, gates[number].sideRatio)]
                } else {
                    gates[number].cutRatio = cumulative(gates[number].cutRatio, area, inside: root == nil ? 0 : pin.areas[index], declared: gate.ratios[index])
                    measured += [(.cumulativeArea, gates[number].cutRatio)]
                }
                guard let root, area > 0 else { continue }
                for (kind, value) in measured {
                    let allowed = layer.antenna[gate.oxide]?.limit(kind, diffusionArea: diffusion[root])
                    observe(.init(terminal: conductors.terminals[node].terminal, layer: layer.name, kind: kind, ratio: value, limit: allowed))
                    // Sums of areas carry rounding noise far below any stated limit.
                    guard let allowed, value > allowed + 1e-9 * max(1, allowed) else { continue }
                    log.add(.init(rule: kind.rawValue, objects: [conductors.name(of: conductors.terminals[node].net), Self.name(conductors.terminals[node].terminal)],
                                  layer: layer.name, region: regions[node], measured: Self.thousandths(value, .up), required: Self.thousandths(allowed, .down)))
                }
            }
        }
        log.checkedObjects = Set(gates.map(\.node)).count
        var outcome = log.outcome(.antennaRatio, scope: Self.scope, source: source, isRequired: false,
                                  absent: "No routed signal net has a gate pin.")
        if !unknown.isEmpty {
            let names = unknown.sorted()
            outcome.reason = "The cell abstracts state no gate area for a pin of \(names.count) nets, for example \(names[0]). Ratios of their gates are unknown."
            if outcome.outcome != .violated { outcome.outcome = .notEvaluated }
        }
        return outcome
    }

    private func absent(_ source: String, _ reason: String) -> CheckOutcome {
        CheckOutcome(name: .antennaRatio, scope: Self.scope, source: source, isRequired: false, checkedObjects: 0, outcome: .notApplicable, reason: reason)
    }

    // MARK: Pins

    /// Returns the declared areas of every terminal on the nets, or `nil` for ports and other nets.
    private func resolvedPins(on nets: Set<Int>) -> [Pin?] {
        let masters = Dictionary(state.instances.map { ($0.name, $0.master) }, uniquingKeysWith: { first, _ in first })
        var known: [String: Pin] = [:]
        return conductors.terminals.map { entry in
            // Metal and gates outside the design are unknown to every tool that reads only the design.
            guard nets.contains(entry.net), case .pin(let instance, let name) = entry.terminal, let master = masters[instance],
                  let pin = rules.masters[master]?.pins.first(where: { $0.name == name }) else { return nil }
            if let resolved = known["\(master)/\(name)"] { return resolved }
            let resolved = resolve(pin)
            known["\(master)/\(name)"] = resolved
            return resolved
        }
    }

    private func resolve(_ pin: ProcessRules.Master.Pin) -> Pin {
        let antenna = pin.antenna ?? PinAntenna()
        /// The value of the closest declared layer at or below each layer.
        func carried(_ values: PinAntenna.Values) -> [Double?] {
            var last = values.common
            return rules.layers.map { layer in
                if let value = values.layers[layer.name] { last = value }
                return last
            }
        }
        func partial(_ layer: ProcessRules.Layer, _ metal: PinAntenna.Values, _ cut: PinAntenna.Values) -> Double {
            let values = layer.kind == .routing ? metal : cut
            return values.layers[layer.name] ?? values.common ?? 0
        }
        let gates = AntennaRules.Oxide.allCases.compactMap { oxide -> Pin.Gate? in
            guard let areas = antenna.gateAreas[oxide], !areas.isEmpty else { return nil }
            return Pin.Gate(oxide: oxide, areas: carried(areas).map { $0 ?? 0 },
                            ratios: rules.layers.map { ($0.kind == .routing ? antenna.metalRatios : antenna.cutRatios)[oxide]?[$0.name] },
                            sideRatios: rules.layers.map { $0.kind == .routing ? antenna.metalSideRatios[oxide]?[$0.name] : nil })
        }
        var diffusion = carried(antenna.diffusionArea)
        // The standard gives a driving pin without a declared area a diffusion of zero area.
        if pin.direction == .output || pin.direction == .bidirectional { diffusion = diffusion.map { $0 ?? 0 } }
        return Pin(gates: gates, diffusion: diffusion, areas: rules.layers.map { partial($0, antenna.metalArea, antenna.cutArea) },
                   sideAreas: rules.layers.map { $0.kind == .routing ? partial($0, antenna.metalSideArea, .init()) : 0 },
                   isKnown: !gates.isEmpty || !antenna.diffusionArea.isEmpty || pin.direction == .output)
    }

    private static func name(_ terminal: Terminal) -> String {
        switch terminal {
        case .port(let name): name
        case .pin(let instance, let pin): "\(instance)/\(pin)"
        }
    }

    private static func thousandths(_ ratio: Double, _ rule: FloatingPointRoundingRule) -> Int64 {
        Int64(min(ratio * 1000 - (rule == .up ? 1e-6 : 0), 1e18).rounded(rule))
    }
}
