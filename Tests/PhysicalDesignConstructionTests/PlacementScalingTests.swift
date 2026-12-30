import Foundation
@testable import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Measures the counted work of a placement for generated designs of one local density.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLACEMENT_SCALING_CELLS"] != nil, "Needs PLACEMENT_SCALING_CELLS."))
struct PlacementScalingTests {
    /// The bound is the one of ACCEPTANCE_PROFILE.md. Run it in release configuration.
    @Test func workForEachCellStaysBounded() throws {
        let largest = try #require(ProcessInfo.processInfo.environment["PLACEMENT_SCALING_CELLS"].flatMap(Int.init))
        var first: Double?, cells = 1000
        while cells <= largest {
            let base = GeneratedPlacement.random(cells: cells, seed: 1), budget = ExecutionBudget(.init(seconds: 3600, work: .max, memoryBytes: 24_000_000_000)), clock = ContinuousClock()
            let parameters = PlacementParameters(
                density: .init(tile: 10_000, maximumPPM: 850_000), objective: .init(wirelength: 1, congestion: 0, timing: 0),
                congestion: .init(tile: 10_000, layers: [.init(layer: "m1", capacityPPM: 1_000_000)]))
            let time = try clock.measure { _ = try Placer(rules: ReferenceDesign.rules, budget: budget).place(parameters, on: base) }
            let work = Double(budget.usedWork) / Double(cells), reference = first ?? work
            first = reference
            print("scaling \(cells) cells: \(time), \(Int(work)) units for each cell, \((work / reference * 100).rounded() / 100) of the smallest")
            #expect(work <= 1.5 * reference)
            cells *= 2
        }
    }
}
