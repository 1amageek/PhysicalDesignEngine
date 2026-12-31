import Foundation
@testable import PhysicalDesignConstruction
import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

/// Measures the counted work of a routing for generated designs of one local density.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ROUTING_SCALING_CELLS"] != nil, "Needs ROUTING_SCALING_CELLS."))
struct RoutingScalingTests {
    /// The bound is the one of ACCEPTANCE_PROFILE.md. Run it in release configuration.
    @Test func workForEachCellStaysBounded() async throws {
        let largest = try #require(ProcessInfo.processInfo.environment["ROUTING_SCALING_CELLS"].flatMap(Int.init))
        var first: Double?, cells = 1000
        while cells <= largest {
            let base = GeneratedRouting.random(cells: cells, seed: 1), budget = ExecutionBudget(.init(seconds: 3600, work: .max, memoryBytes: 24_000_000_000)), clock = ContinuousClock()
            let parameters = RoutingParameters(layers: ["m1", "m2", "m3"].map { .init(layer: $0, capacityPPM: 1_000_000) }, tile: 2000, maximumDetour: 1_000_000, vias: ["V", "W"])
            let time = try await clock.measure { _ = try await Router(rules: GeneratedRouting.rules(), budget: budget).route(parameters, on: base) }
            let work = Double(budget.usedWork) / Double(base.nets.count), reference = first ?? work
            first = reference
            print("scaling \(cells) cells: \(time), \(Int(work)) units for each net, \((work / reference * 100).rounded() / 100) of the smallest")
            #expect(work <= 1.5 * reference)
            cells *= 2
        }
    }
}
