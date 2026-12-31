import PhysicalDesignChecks
@testable import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct PlacementTests {
    private static let density = DensityLimit(tile: 4000, maximumPPM: 850_000)

    private func parameters(congestion: Int64 = 0, density: DensityLimit = density, movable: [String]? = nil, capacity: Int64 = 1_000_000) -> PlacementParameters {
        PlacementParameters(movable: movable, density: density, objective: .init(wirelength: 1, congestion: congestion, timing: 0),
                            congestion: .init(tile: 2000, layers: [.init(layer: "m1", capacityPPM: capacity), .init(layer: "m2", capacityPPM: capacity)]))
    }

    private func place(_ base: PhysicalState, _ parameters: PlacementParameters) throws -> Candidate {
        try Placer(rules: ReferenceDesign.rules, budget: .ample).place(parameters, on: base)
    }

    private func violations(_ state: PhysicalState, base: PhysicalState, _ parameters: PlacementParameters) throws -> [CheckName] {
        let names: Set<CheckName> = [.cellLegality, .placementDensity, .containment, .preservation]
        return try RevisionChecker(rules: ReferenceDesign.rules, design: ReferenceDesign.design, reportLimit: 5, budget: .ample)
            .check(state, base: base, changed: [.instances, .nets],
                   scope: .placement(PlacementScope(movable: parameters.movable.map(Set.init), density: parameters.density)))
            .filter { names.contains($0.name) && $0.outcome == .violated }.map(\.name)
    }

    private func value(_ name: String, _ candidate: Candidate) -> Int64 {
        candidate.measurements.filter { $0.name == name }.reduce(0) { $0 + $1.value }
    }

    @Test(arguments: [40, 300, 700], [UInt64(1), 2, 3]) func randomDesignsBecomeLegal(_ cells: Int, _ seed: UInt64) throws {
        let base = GeneratedPlacement.random(cells: cells, seed: seed), parameters = parameters(congestion: seed == 3 ? 1 : 0, capacity: 300_000)
        let candidate = try place(base, parameters)
        #expect(try violations(candidate.state, base: base, parameters) == [])
        #expect(candidate.state.instances.allSatisfy { $0.pose != nil })
        #expect(try place(base, parameters).state == candidate.state)
    }

    /// The ratio is 1 when every chain lies in one row. A change of the row costs five times the least length of
    /// a connection. GOAL_STATUS.md records the ratios, and the bound here only detects a loss of quality.
    @Test(arguments: [(10, 10), (30, 30), (50, 40)]) func chainsComeCloseToTheKnownOptimum(_ count: Int, _ length: Int) throws {
        let (base, optimum) = GeneratedPlacement.chains(count, length: length, spareSites: Int64(length))
        let candidate = try place(base, parameters(density: .init(tile: 1_000_000, maximumPPM: 1_000_000)))
        let ratio = Double(value("halfPerimeterWirelength", candidate)) / Double(optimum)
        print("known optimum \(count) x \(length): \(ratio)")
        #expect(ratio >= 1)
        #expect(ratio < 3)
    }

    /// In both designs a later solution is shorter than the first and has clearly less overflow.
    @Test(arguments: [(150, UInt64(3)), (250, 8)]) func aLargerWeightNeverWorsensItsTerm(_ cells: Int, _ seed: UInt64) throws {
        let base = GeneratedPlacement.random(cells: cells, seed: seed)
        func values(_ wirelength: Int64, _ congestion: Int64) throws -> (length: Int64, overflow: Int64) {
            var parameters = parameters(congestion: congestion, capacity: 120_000)
            parameters.objective.wirelength = wirelength
            let candidate = try place(base, parameters)
            return (value("halfPerimeterWirelength", candidate), value("overflow", candidate))
        }
        let congestion = try [0, 1, 10, 1000].map { try values(1, $0) }, wirelength = try [0, 1, 1000].map { try values($0, 1) }
        #expect(zip(congestion, congestion.dropFirst()).allSatisfy { $0.overflow >= $1.overflow }, "\(congestion)")
        #expect(zip(wirelength, wirelength.dropFirst()).allSatisfy { $0.length >= $1.length }, "\(wirelength)")
        #expect(congestion[3].overflow < congestion[0].overflow)
    }

    /// The cells of a region begin near its center, and the design is much larger than the region.
    @Test func regionAtTheEdgeOfALargeCoreIsPlaced() throws {
        let names = (0..<60).map { "c\($0)" }
        let base = GeneratedPlacement.state(
            rows: 200, sites: 400, instances: names.map { .init(name: $0, master: "INV") }, nets: [],
            regions: [.init(name: "top", rects: [Rect(0, 199_000, 40_000, 200_000)], instances: names)])
        #expect(try violations(try place(base, parameters()).state, base: base, parameters()) == [])
    }

    // MARK: Timing

    /// Every net fails by the length beyond a limit.
    private struct LengthSlack: SlackEstimator {
        var limit: Int64

        func slacks(for trees: NetTrees) -> [CornerSlack] {
            let nets = (0..<(trees.starts.count - 1)).map { net in
                limit - trees.connections[trees.starts[net]..<trees.starts[net + 1]].reduce(0) { $0 + $1.length }
            }
            return [CornerSlack(corner: "length", worst: nets.min(), totalNegative: nets.reduce(0) { $0 + min(0, $1) }, unconstrainedEndpoints: 3, nets: nets)]
        }
    }

    @Test(arguments: [Int64(0), 1]) func aLargerTimingWeightNeverWorsensTheSlack(_ congestion: Int64) throws {
        let base = GeneratedPlacement.random(cells: 250, seed: 8)
        func slack(_ timing: Int64) throws -> Int64 {
            var parameters = parameters(congestion: congestion, capacity: 120_000)
            parameters.objective.timing = timing
            let candidate = try Placer(rules: ReferenceDesign.rules, budget: .ample, slack: LengthSlack(limit: 8000)).place(parameters, on: base)
            #expect(try violations(candidate.state, base: base, parameters) == [])
            #expect(value("unconstrainedEndpoints", candidate) == 3)
            let repeated = try Placer(rules: ReferenceDesign.rules, budget: .ample, slack: LengthSlack(limit: 8000)).place(parameters, on: base)
            #expect(repeated.state == candidate.state)
            return value("totalNegativeSetupSlack", candidate)
        }
        // With congestion, the first weight for timing changes the sequence of solutions.
        let slacks = try (congestion == 0 ? [0, 1, 10, 1000] : [1, 10, 1000]).map(slack)
        #expect(zip(slacks, slacks.dropFirst()).allSatisfy { $0 <= $1 }, "\(slacks)")
        if congestion == 0 { #expect(slacks[0] < slacks[3], "\(slacks)") }
    }

    @Test func slackNeedsASourceAndEveryPin() throws {
        var base = GeneratedPlacement.random(cells: 40, seed: 1), weighted = parameters()
        weighted.objective.timing = 1
        #expect { try place(base, weighted) } throws: { ($0 as? Refusal)?.code == "timing_corners" }
        base.ports[0].shapes = []
        #expect { try Placer(rules: ReferenceDesign.rules, budget: .ample, slack: LengthSlack(limit: 0)).place(weighted, on: base) } throws: {
            ($0 as? Refusal)?.code == "unplaced_pin"
        }
    }

    @Test func onlyNetsWithNegativeSlackGainWeight() {
        var weights = NetWeights(count: 5)
        func corner(_ nets: [Int64?]) -> CornerSlack { .init(corner: "", worst: nil, totalNegative: 0, unconstrainedEndpoints: 0, nets: nets) }
        weights.raise(for: [corner([nil, 0, 5, -100, -100]), corner([nil, 0, 5, 0, -1])])
        #expect(weights.sixteenths == [16, 16, 16, 24, 24])
        // A net that fails by far more than the others does not hide them.
        weights.raise(for: [corner([nil, nil, nil, -1_000_000, -1000])])
        #expect(weights.sixteenths[3] > 36 && weights.sixteenths[4] >= 24)
        for _ in 0..<40 { weights.raise(for: [corner([nil, nil, nil, -1, -1])]) }
        #expect(weights.sixteenths == [16, 16, 16, 256, 256])
    }

    /// Returns for each solution whether it became the best one, up to the end of the sequence.
    private func selection(_ congestion: Int64, _ timing: Int64, _ solutions: [(Int64, Int64, Int64)]) -> [Bool] {
        var selector = SolutionSelector(.init(wirelength: 1, congestion: congestion, timing: timing)), results: [Bool] = []
        for (wirelength, overflow, slack) in solutions where selector.isOpen {
            results.append(selector.add(.init(wirelength: wirelength, overflow: overflow, negativeSlack: slack)))
        }
        return results
    }

    @Test func selectionKeepsEveryWeightedTermAndEndsWithoutProgress() {
        // The second sum is the smallest, but one term is worse than in the first solution.
        let same = [(Int64, Int64, Int64)](repeating: (110, 50, 100), count: 9)
        #expect(selection(1, 1, [(100, 100, 100), (100, 0, 101), (110, 50, 100)] + same) == [true, false, true, false, false, false])
        #expect(selection(1, 1, [(100, 100, 100), (110, 50, 100)] + same) == [true, true, false, false, false, false])
        #expect(selection(0, 1, [(1, 9, 0), (1, 0, 0)]) == [true])
        #expect(selection(1, 1, [(9, 9, 0), (1, 0, 0), (1, 0, 0)]) == [true, true])
        #expect(selection(0, 0, [(1, 9, 9), (1, 0, 0)]) == [true])
    }

    /// The names decide the order of all sums, so another order gives other bits but no other quality.
    @Test func namesDoNotDecideTheQuality() throws {
        let base = GeneratedPlacement.random(cells: 700, seed: 11), length = value("halfPerimeterWirelength", try place(base, parameters()))
        for seed in UInt64(1)...3 {
            var generator = SeededGenerator(seed: seed), state = base
            let order = (0..<700).shuffled(using: &generator)
            func renamed(_ name: String) -> String { name.first == "c" ? "c\(order[Int(name.dropFirst())!])" : name }
            for index in state.instances.indices { state.instances[index].name = renamed(state.instances[index].name) }
            for index in state.regions.indices { state.regions[index].instances = state.regions[index].instances.map(renamed) }
            for index in state.nets.indices {
                state.nets[index].terminals = state.nets[index].terminals.map {
                    if case .pin(let instance, let pin) = $0 { .pin(instance: renamed(instance), pin: pin) } else { $0 }
                }
            }
            let other = value("halfPerimeterWirelength", try place(state.canonical(), parameters()))
            print("renaming \(seed): \(Double(other) / Double(length))")
            #expect(abs(Double(other) / Double(length) - 1) < 0.05)
        }
    }

    /// The nets of a moved pin lose their metal. All others keep them.
    @Test(arguments: [["u1"], ["u2"], ["u1", "u2"]]) func movedPinsLoseTheirMetal(_ movable: [String]) throws {
        var base = ReferenceDesign.state
        base.nets[0].terminals = [.pin(instance: "u1", pin: "A")]
        let parameters = parameters(density: .init(tile: 2000, maximumPPM: 1_000_000), movable: movable), candidate = try place(base, parameters).state
        #expect(try violations(candidate, base: base, parameters) == [])
        let moved = Set(zip(base.instances, candidate.instances).filter { $0 != $1 }.map(\.0.name))
        #expect(!moved.isEmpty)
        for (net, users) in zip(candidate.nets.indices, [["u1"], ["u1", "u2"], ["u2"]]) {
            let isMoved = !moved.isDisjoint(with: users)
            #expect(candidate.nets[net].isRouted == !isMoved)
            // A net with one pin needs no metal.
            #expect(candidate.nets[net].state == (isMoved && net != 0 ? .unrouted : .connected))
        }
    }

    @Test func onlyNamedInstancesMove() throws {
        let placed = try place(GeneratedPlacement.random(cells: 300, seed: 4), parameters()).state, movable = (0..<30).map { "c\($0)" }
        let parameters = parameters(movable: movable), candidate = try place(placed, parameters)
        #expect(try violations(candidate.state, base: placed, parameters) == [])
        let moved = zip(placed.instances, candidate.state.instances).filter { $0 != $1 }.map(\.0.name)
        #expect(!moved.isEmpty && Set(moved).isSubset(of: movable))
        #expect(try place(placed, self.parameters(movable: [])).state == placed)
    }

    /// Fill closes the gaps between other objects, so it goes when a cell moves and stays when none does.
    @Test func fillGoesWhenACellMoves() throws {
        var filled = try place(GeneratedPlacement.random(cells: 100, seed: 7), parameters()).state
        filled.instances.append(.init(name: "gap", master: "GAP", pose: .init(at: Point(0, 0), orientation: .n), origin: .fill, reason: "row"))
        filled.regions[0].instances.append("gap")
        filled.fill = [LayerRect("m2", Rect(0, 0, 100, 100))]
        filled = filled.canonical()
        #expect(try place(filled, parameters(movable: [])).state == filled)
        #expect(try violations(filled, base: filled, parameters(movable: [])).contains(.preservation) == false)
        let moved = try place(filled, parameters(density: .init(tile: 4000, maximumPPM: 700_000))).state
        #expect(moved.instances.map(\.pose) != filled.withoutFill().instances.map(\.pose))
        #expect(moved.fill.isEmpty && !moved.instances.contains { $0.origin == .fill } && !moved.regions[0].instances.contains("gap"))
        #expect(try violations(moved, base: filled, parameters(density: .init(tile: 4000, maximumPPM: 700_000))) == [])
        var kept = moved
        kept.fill = filled.fill
        #expect(try violations(kept, base: filled, parameters(density: .init(tile: 4000, maximumPPM: 700_000))) == [.preservation])
    }

    /// Rows and supply depend on macros, so no placement moves one.
    @Test func macrosAndPhysicalOnlyCellsStay() throws {
        var rules = ReferenceDesign.rules, base = GeneratedPlacement.random(cells: 100, seed: 8)
        rules.masters["RAM"] = .init(name: "RAM", kind: .block, width: 2000, height: 3000, site: nil, isSymmetricAboutX: false, isSymmetricAboutY: false,
                                    isSymmetricUnderRotation: false, pins: [], obstructions: [], layoutCell: "RAM", layoutOrigin: Point(0, 0))
        base.instances += [.init(name: "ram", master: "RAM", pose: .init(at: Point(1000, 0), orientation: .n)),
                           .init(name: "tap", master: "TAP", pose: .init(at: Point(0, 0), orientation: .n), origin: .physicalOnly, reason: "tap")]
        base = base.canonical()
        let placer = Placer(rules: rules, budget: .ample), placed = try placer.place(parameters(), on: base).state
        for name in ["ram", "tap"] {
            #expect(placed.instances.first { $0.name == name } == base.instances.first { $0.name == name })
            #expect { try placer.place(parameters(movable: [name]), on: base) } throws: { ($0 as? Refusal)?.code == "movable_instance" }
        }
        let outlines = placed.instances.filter { $0.name != "ram" }.compactMap { cell in cell.pose.map { rules.masters[cell.master]!.outline(at: $0) } }
        #expect(!outlines.contains { $0.overlaps(Rect(1000, 0, 3000, 3000)) })
    }

    @Test func impossibleDemandsAreRefused() throws {
        let base = GeneratedPlacement.random(cells: 300, seed: 5)
        #expect { try place(base, parameters(density: .init(tile: 4000, maximumPPM: 300_000))) } throws: { ($0 as? Refusal)?.reason == .infeasible }
        var unknownLayer = parameters(), cutLayer = parameters()
        unknownLayer.congestion.layers[0].layer = "m9"
        cutLayer.congestion.layers[0].layer = "v1"
        for change in [parameters(density: .init(tile: 0, maximumPPM: 1)), parameters(density: .init(tile: 1, maximumPPM: 500_000)), parameters(movable: ["fixed"]),
                       parameters(movable: ["c1", "c1"]), parameters(movable: ["none"]), unknownLayer, cutLayer, parameters(capacity: 2_000_000), parameters(congestion: -1)] {
            #expect { try place(base, change) } throws: { ($0 as? Refusal)?.reason == .inputContract }
        }
    }

    // MARK: Parts

    @Test func changesAgreeWithACompleteEvaluation() throws {
        let base = GeneratedPlacement.random(cells: 200, seed: 6)
        let problem = try PlacementProblem(base, movable: Set((0..<200).map { "c\($0)" }), rules: ReferenceDesign.rules, budget: .ample)
        var generator = SeededGenerator(seed: 6)
        let wished = (0..<200).map { _ in (Double.random(in: 0...20_000, using: &generator), Double.random(in: 0...10_000, using: &generator)) }
        let legal = try RowLegalizer(problem: problem, budget: .ample).legalize(x: wished.map(\.0), y: wished.map(\.1))
        var layout = try PlacementLayout(problem, legal, orientations: base.rows.map(\.orientation), core: base.core, density: .init(tile: 100_000, maximumPPM: 1_000_000),
                                         weights: (0..<problem.netCount).map { Int64($0 % 3 + 1) }, budget: .ample)
        for _ in 0..<500 {
            // Two cells of one width exchange their places.
            let a = Int.random(in: 0..<200, using: &generator), b = Int.random(in: 0..<200, using: &generator)
            guard a != b, problem.groups[a] == problem.groups[b] else { continue }
            let moves = [PlacementLayout.Move(cell: a, segment: layout.segments[b], site: layout.sites[b], isMirrored: Bool.random(using: &generator)),
                         .init(cell: b, segment: layout.segments[a], site: layout.sites[a], isMirrored: layout.isMirrored[b])]
            let before = layout.wirelength, change = try layout.change(moves)
            #expect(layout.wirelength == before)
            layout.apply(moves)
            #expect(layout.wirelength == before + change)
        }
    }

    @Test(arguments: 1...6) func assignmentHasTheLeastSum(_ count: Int) {
        var generator = SeededGenerator(seed: UInt64(count))
        func least(_ costs: [[Int64]], _ row: Int, _ used: Set<Int>) -> Int64 {
            row == costs.count ? 0 : costs.indices.filter { !used.contains($0) }.map { costs[row][$0] + least(costs, row + 1, used.union([$0])) }.min() ?? 0
        }
        for _ in 0..<30 {
            let costs = (0..<count).map { _ in (0..<count).map { _ in Int64.random(in: -50...50, using: &generator) } }
            let result = Assignment.minimum(costs)
            #expect(result.sorted() == Array(0..<count))
            #expect(result.enumerated().reduce(0) { $0 + costs[$1.offset][$1.element] } == least(costs, 0, []))
        }
    }

    @Test(arguments: [2, 8, 32]) func transformsAgreeWithTheirSums(_ side: Int) {
        var generator = SeededGenerator(seed: 1), transform = CosineTransform(side: side)
        let input = (0..<(side * side)).map { _ in Double.random(in: -1...1, using: &generator) }
        for kind in [CosineTransform.Kind.analysis, .cosines, .sines] {
            var output = input
            transform.apply(kind, to: &output)
            for row in 0..<side {
                for column in 0..<side {
                    let sum = (0..<side).reduce(0.0) { sum, other in
                        let u = kind == .analysis ? row : other, j = kind == .analysis ? other : row, angle = Double.pi * Double(u * (2 * j + 1)) / Double(2 * side)
                        return sum + input[other * side + column] * (kind == .sines ? Self.sine(angle) : Self.cosine(angle))
                    }
                    #expect(abs(output[row * side + column] - sum) < 1e-9)
                }
            }
        }
        var turned = input
        transform.transpose(&turned)
        #expect((0..<side).allSatisfy { row in (0..<side).allSatisfy { turned[$0 * side + row] == input[row * side + $0] } })
    }

    private static func cosine(_ angle: Double) -> Double { sine(angle + .pi / 2) }

    /// The Taylor series, so that the expected value uses no function of the implementation.
    private static func sine(_ angle: Double) -> Double {
        let reduced = angle.remainder(dividingBy: 2 * .pi)
        var term = reduced, sum = reduced
        for order in 1..<20 {
            term *= -reduced * reduced / Double(2 * order * (2 * order + 1))
            sum += term
        }
        return sum
    }
}
