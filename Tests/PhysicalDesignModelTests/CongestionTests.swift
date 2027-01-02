@testable import PhysicalDesignModel
import PhysicalDesignTestSupport
import Testing

@Suite struct CongestionTests {
    /// Prim's method over all pairs of pins.
    private func leastLength(_ x: [Int64], _ y: [Int64]) -> Int64 {
        var distance = [Int64](repeating: .max, count: x.count), open = Set(1..<x.count), current = 0, sum: Int64 = 0
        while !open.isEmpty {
            for pin in open { distance[pin] = min(distance[pin], abs(x[pin] - x[current]) + abs(y[pin] - y[current])) }
            current = open.min { (distance[$0], $0) < (distance[$1], $1) }!
            open.remove(current)
            sum += distance[current]
        }
        return sum
    }

    @Test(arguments: [2, 3, 5, 9, 40, 200], [Int64(3), 40, 100_000]) func spanningTreesHaveTheLeastLength(_ count: Int, _ extent: Int64) {
        var generator = SeededGenerator(seed: UInt64(count)), tree = SpanningTree()
        for _ in 0..<40 {
            let x = (0..<count).map { _ in Int64.random(in: -extent...extent, using: &generator) }, y = (0..<count).map { _ in Int64.random(in: -extent...extent, using: &generator) }
            var sum: Int64 = 0, edges = 0
            tree.connect(x[...], y[...]) { a, b in
                sum += abs(x[a] - x[b]) + abs(y[a] - y[b])
                edges += 1
            }
            #expect(edges == count - 1)
            #expect(sum == leastLength(x, y))
        }
    }

    /// Five tracks of 1000 units in each direction of one tile of 1000 units, without supply metal.
    private func map(_ state: PhysicalState, capacity: Int64 = 1_000_000) throws -> CongestionMap {
        try CongestionMap(state, capacity: .init(tile: 1000, layers: [.init(layer: "m1", capacityPPM: capacity), .init(layer: "m2", capacityPPM: capacity)]),
                          rules: ReferenceDesign.rules, budget: .ample)
    }

    private func grid() -> PhysicalState {
        let area = Rect(0, 0, 3000, 1000)
        return PhysicalState(designName: "tiles", databaseUnitsPerMicron: 1000, die: area, core: area,
                             tracks: [.init(layer: "m1", axis: .y, start: 100, step: 200, count: 5), .init(layer: "m2", axis: .x, start: 100, step: 200, count: 15)])
    }

    @Test func demandAndCapacityMatchAHandCalculation() throws {
        var map = try map(grid(), capacity: 100_000)
        // One connection from (500, 500) to (2500, 500): 500 + 1000 + 500 units on tracks of 500 units in each tile.
        try map.setDemand(starts: [0, 2], x: [1000, 5000], y: [1000, 1000], budget: .ample)
        #expect(map.use(of: 0) == 1)
        #expect(map.use(of: 1) == 2)
        #expect(map.overflow == [.init(layer: "m1", length: 500, tiles: 1, maximumUsePPM: 2_000_000), .init(layer: "m2", length: 0, tiles: 0, maximumUsePPM: 0)])
        // A bend puts half of each direction on both paths.
        try map.setDemand(starts: [0, 2], x: [1000, 1000], y: [200, 1800], budget: .ample)
        #expect(map.overflow[1] == .init(layer: "m2", length: 300, tiles: 1, maximumUsePPM: 1_600_000))
    }

    @Test func supplyMetalTakesTracks() throws {
        var state = grid()
        // The strap covers the track at 500 and its spacing keeps the tracks at 300 and 700 free.
        state.supplyNets = [.init(name: "P", use: .power, sources: [], shapes: [.init(layer: "m1", rect: Rect(0, 450, 1000, 550), role: .strap)], vias: [])]
        var map = try map(state)
        try map.setDemand(starts: [0, 2], x: [0, 2000], y: [1000, 1000], budget: .ample)
        #expect(map.use(of: 0) == 0.25)
    }

    private func free(_ state: PhysicalState, _ rules: ProcessRules = ReferenceDesign.rules) throws -> Int64 {
        try FreeTracks(state, layer: rules.layers[0], isHorizontal: true, rules: rules, budget: .ample).lengths(in: TileGrid(area: state.die, side: 1000))[0]
    }

    @Test func overlappingObstaclesCountOnce() throws {
        var state = grid()
        func strap(_ rect: Rect) -> PhysicalState.SupplyNet.Shape { .init(layer: "m1", rect: rect, role: .strap) }
        state.supplyNets = [.init(name: "P", use: .power, sources: [], shapes: [strap(Rect(0, 450, 600, 550))], vias: [])]
        let once = try free(state)
        #expect(once < 5000)
        state.supplyNets[0].shapes += [strap(Rect(0, 450, 500, 550)), strap(Rect(100, 450, 600, 550))]
        #expect(try free(state) == once)
    }

    @Test func padsOfSupplyViasTakeTracks() throws {
        var state = grid()
        state.supplyNets = [.init(name: "P", use: .power, sources: [], shapes: [], vias: [.init(definition: "V", at: Point(500, 500))])]
        let margin = ReferenceDesign.rules.layers[0].width / 2 + ReferenceDesign.rules.layers[0].spacing(width: 100, parallelRunLength: 100)
        #expect(try free(state) == 5000 - (100 + 2 * margin))
    }
}
