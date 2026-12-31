import PhysicalDesignModel

/// Finds the gates of one net that collect too much charge while its layers are built from bottom to top.
///
/// The rules are those of the `antennaRatio` check, applied to a net that is not yet part of a state.
struct NetAntenna {
    struct Terminal {
        let antenna: LayeredPinAntenna
        /// The conducting shapes of the pin with their process layers.
        let shapes: [(layer: Int, rect: Rect)]
    }

    struct Violation {
        let terminal: Int
        /// The process layer after which the ratio is too large.
        let layer: Int
    }

    private struct Gate {
        let terminal: Int
        let gate: LayeredPinAntenna.Gate
        var ratio = 0.0
        var sideRatio = 0.0
        var cutRatio = 0.0
    }

    let rules: ProcessRules

    /// Returns the first layer on which each gate exceeds a limit.
    func violations(_ terminals: [Terminal?], _ metal: [(layer: Int, shape: MetalStore.Shape)]) -> [Violation] {
        var gates = terminals.enumerated().flatMap { index, terminal in (terminal?.antenna.gates ?? []).map { Gate(terminal: index, gate: $0) } }
        guard !gates.isEmpty else { return [] }
        let layerCount = rules.layers.count, micron = Double(rules.databaseUnitsPerMicron)
        var rects = [[Rect]](repeating: [], count: layerCount)
        for entry in metal { rects[entry.layer].append(entry.shape.rect) }
        for terminal in terminals.compactMap(\.self) { for shape in terminal.shapes { rects[shape.layer].append(shape.rect) } }
        for layer in rects.indices { rects[layer] = Array(Set(rects[layer])).sorted() }

        // The metal comes first, then one node for each terminal.
        var starts: [Int] = [], count = 0
        for layer in rects { starts.append(count); count += layer.count }
        var sets = DisjointSet(count: count + terminals.count), firstLayer = [Int?](repeating: nil, count: terminals.count)
        var found: [Int: Int] = [:]
        for (index, layer) in rules.layers.enumerated() {
            var areas: [Int: Double] = [:], sides: [Int: Double] = [:]
            if layer.kind == .routing {
                for (cut, below, above) in joints(rects, upTo: index) where above == index {
                    let joined = [below, above].flatMap { layer in rects[layer].indices.filter { rects[layer][$0].overlaps(cut) }.map { starts[layer] + $0 } }
                    for node in joined.dropFirst() { sets.join(joined[0], node) }
                }
                let own = rects[index]
                var pieces = DisjointSet(count: own.count)
                for (number, rect) in own.enumerated() {
                    for other in (number + 1)..<max(number + 1, own.count) {
                        guard own[other].x0 <= rect.x1 else { break }
                        if let shared = rect.intersection(own[other]), rect.touches(own[other]), shared.width > 0 || shared.height > 0 {
                            pieces.join(number, other)
                            sets.join(starts[index] + number, starts[index] + other)
                        }
                    }
                }
                for (number, terminal) in terminals.enumerated() {
                    for shape in terminal?.shapes ?? [] where shape.layer == index {
                        if firstLayer[number] == nil { firstLayer[number] = index }
                        for piece in own.indices where own[piece].overlaps(shape.rect) { sets.join(starts[index] + piece, count + number) }
                    }
                }
                var members: [Int: [Rect]] = [:]
                for number in own.indices { members[pieces.find(number), default: []].append(own[number]) }
                for (piece, rects) in members.sorted(by: { $0.key < $1.key }) {
                    let metal = LocalMetal(rects), root = sets.find(starts[index] + piece)
                    areas[root, default: 0] += Double(metal.area) / micron / micron
                    sides[root, default: 0] += Double(metal.perimeter) / micron * (layer.thickness ?? 0)
                }
            } else if let below = rules.neighbors(ofCut: index)?.below {
                for cut in rects[index] {
                    guard let piece = rects[below].firstIndex(where: { $0.overlaps(cut) }) else { continue }
                    areas[sets.find(starts[below] + piece), default: 0] += Double(cut.area) / micron / micron
                }
            }
            var diffusion: [Int: Double] = [:], gateAreas: [AntennaRules.Oxide: [Int: Double]] = [:]
            for (number, terminal) in terminals.enumerated() {
                guard let antenna = terminal?.antenna, firstLayer[number] != nil else { continue }
                let root = sets.find(count + number)
                if antenna.areas[index] > 0 { areas[root, default: 0] += antenna.areas[index] }
                if antenna.sideAreas[index] > 0 { sides[root, default: 0] += antenna.sideAreas[index] }
                if let area = antenna.diffusion[index] { diffusion[root, default: 0] += area }
                for gate in antenna.gates { gateAreas[gate.oxide, default: [:]][root, default: 0] += gate.areas[index] }
            }
            for number in gates.indices where firstLayer[gates[number].terminal] != nil {
                let gate = gates[number].gate, terminal = gates[number].terminal, root = sets.find(count + terminal)
                guard let antenna = terminals[terminal]?.antenna else { continue }
                let total = gateAreas[gate.oxide]?[root] ?? 0, area = areas[root] ?? 0, side = sides[root] ?? 0
                func ratio(_ area: Double) -> Double { total > 0 ? area / total : 0 }
                func cumulative(_ previous: Double, _ area: Double, inside: Double, declared: Double?) -> Double {
                    let sum = previous + ratio(area)
                    return declared.map { max(sum, $0 + ratio(max(0, area - inside))) } ?? sum
                }
                var measured: [(AntennaRules.Kind, Double)] = [(.area, ratio(area))]
                if layer.kind == .routing {
                    gates[number].ratio = cumulative(gates[number].ratio, area, inside: antenna.areas[index], declared: gate.ratios[index])
                    gates[number].sideRatio = cumulative(gates[number].sideRatio, side, inside: antenna.sideAreas[index], declared: gate.sideRatios[index])
                    measured += [(.cumulativeArea, gates[number].ratio), (.sideArea, ratio(side)), (.cumulativeSideArea, gates[number].sideRatio)]
                } else {
                    gates[number].cutRatio = cumulative(gates[number].cutRatio, area, inside: antenna.areas[index], declared: gate.ratios[index])
                    measured.append((.cumulativeArea, gates[number].cutRatio))
                }
                guard area > 0, found[terminal] == nil else { continue }
                let isOver = measured.contains { kind, value in
                    layer.antenna[gate.oxide]?.limit(kind, diffusionArea: diffusion[root]).map { value > $0 + 1e-9 * max(1, $0) } ?? false
                }
                if isOver { found[terminal] = index }
            }
        }
        return found.sorted { $0.key < $1.key }.map { Violation(terminal: $0.key, layer: $0.value) }
    }

    /// Returns the cuts below a layer with the routing layers that they join.
    private func joints(_ rects: [[Rect]], upTo end: Int) -> [(cut: Rect, below: Int, above: Int)] {
        rules.layers.indices[..<end].filter { rules.layers[$0].kind == .cut }.flatMap { index in
            rules.neighbors(ofCut: index).map { near in rects[index].map { ($0, near.below, near.above) } } ?? []
        }
    }
}
