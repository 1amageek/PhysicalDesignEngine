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
                   placement: PlacementScope(movable: parameters.movable.map(Set.init), density: parameters.density))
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

    /// The ratio is 1 when every chain lies in one row. Acceptance/README.md reports the ratios.
    @Test(arguments: [(10, 10), (30, 30), (50, 40)]) func chainsComeCloseToTheKnownOptimum(_ count: Int, _ length: Int) throws {
        let (base, optimum) = GeneratedPlacement.chains(count, length: length, spareSites: Int64(length))
        let candidate = try place(base, parameters(density: .init(tile: 1_000_000, maximumPPM: 1_000_000)))
        let ratio = Double(value("halfPerimeterWirelength", candidate)) / Double(optimum)
        print("known optimum \(count) x \(length): \(ratio)")
        #expect(ratio >= 1)
        #expect(ratio < 3)
    }

    @Test func aLargerWeightNeverWorsensItsTerm() throws {
        let base = GeneratedPlacement.random(cells: 500, seed: 9)
        let candidates = try [0, 1, 10, 1000].map { try place(base, parameters(congestion: $0, capacity: 120_000)) }
        let overflow = candidates.map { value("overflow", $0) }, length = candidates.map { value("halfPerimeterWirelength", $0) }
        #expect(overflow == overflow.sorted(by: >), "\(overflow)")
        // The three requests with both weights choose from the same solutions.
        #expect(length[1...].elementsEqual(length[1...].sorted()), "\(length)")
        #expect(overflow[3] < overflow[0])
    }

    @Test func onlyNamedInstancesMove() throws {
        let placed = try place(GeneratedPlacement.random(cells: 300, seed: 4), parameters()).state, movable = (0..<30).map { "c\($0)" }
        let parameters = parameters(movable: movable), candidate = try place(placed, parameters)
        #expect(try violations(candidate.state, base: placed, parameters) == [])
        let moved = zip(placed.instances, candidate.state.instances).filter { $0 != $1 }.map(\.0.name)
        #expect(!moved.isEmpty && Set(moved).isSubset(of: movable))
        #expect(try place(placed, self.parameters(movable: [])).state == placed)
    }

    @Test func impossibleDemandsAreRefused() throws {
        let base = GeneratedPlacement.random(cells: 300, seed: 5)
        #expect { try place(base, parameters(density: .init(tile: 4000, maximumPPM: 300_000))) } throws: { ($0 as? Refusal)?.reason == .infeasible }
        for change in [parameters(density: .init(tile: 0, maximumPPM: 1)), parameters(density: .init(tile: 1, maximumPPM: 500_000)), parameters(movable: ["fixed"]),
                       parameters(movable: ["c1", "c1"]), parameters(movable: ["none"]), parameters(capacity: 2_000_000), parameters(congestion: -1)] {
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
