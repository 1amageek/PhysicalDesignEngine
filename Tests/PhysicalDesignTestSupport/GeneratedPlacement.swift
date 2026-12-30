import PhysicalDesignModel

/// Unplaced designs of the reference process.
public enum GeneratedPlacement {
    /// Returns rows of the reference site with the instances and nets of a design.
    public static func state(rows: Int, sites: Int64, instances: [PhysicalState.Instance], nets: [PhysicalState.Net], ports: [PhysicalState.Port] = [],
                             regions: [PhysicalState.Region] = [], blockages: [PhysicalState.Blockage] = []) -> PhysicalState {
        let core = Rect(0, 0, sites * 100, Int64(rows) * 1000)
        return PhysicalState(
            designName: "generated", databaseUnitsPerMicron: 1000, die: core.expanded(x: 1000, y: 1000), core: core,
            rows: (0..<rows).map { .init(name: "R\($0)", site: "unit", origin: Point(0, Int64($0) * 1000), orientation: $0 % 2 == 0 ? .n : .fs, count: sites) },
            tracks: [.init(layer: "m1", axis: .y, start: 100, step: 200, count: Int64(rows) * 5), .init(layer: "m2", axis: .x, start: 100, step: 200, count: sites / 2)],
            regions: regions, blockages: blockages, instances: instances, ports: ports, nets: nets).canonical()
    }

    /// Returns chains of inverters whose least wirelength is known.
    ///
    /// The pins of a connection are at least 200 units apart, and a chain in one row reaches that for each.
    public static func chains(_ count: Int, length: Int, spareSites: Int64) -> (state: PhysicalState, optimum: Int64) {
        var instances: [PhysicalState.Instance] = [], nets: [PhysicalState.Net] = []
        for chain in 0..<count {
            for cell in 0..<length {
                instances.append(.init(name: "c\(chain)_\(cell)", master: "INV"))
                guard cell > 0 else { continue }
                nets.append(.init(name: "n\(chain)_\(cell)", terminals: [.pin(instance: "c\(chain)_\(cell - 1)", pin: "Y"),
                                                                         .pin(instance: "c\(chain)_\(cell)", pin: "A")], state: .unrouted))
            }
        }
        return (state(rows: count, sites: Int64(length) * 4 + spareSites, instances: instances, nets: nets), Int64(nets.count) * 200)
    }

    /// Returns a design with local random nets, a region, a blockage, a fixed cell and ports.
    public static func random(cells: Int, seed: UInt64) -> PhysicalState {
        var generator = SeededGenerator(seed: seed)
        let rows = max(4, Int((Double(cells) * 4 / 0.6 / 10).squareRoot())), sites = Int64(rows) * 10
        var instances = (0..<cells).map { PhysicalState.Instance(name: "c\($0)", master: $0 % 3 == 0 ? "BUF" : "INV") }
        instances.append(.init(name: "fixed", master: "INV", pose: .init(at: Point(sites / 2 * 100, 1000), orientation: .fs), isFixed: true))
        var nets: [PhysicalState.Net] = []
        for driver in 0..<cells {
            let loads = Set((0..<Int.random(in: 1...3, using: &generator)).map { _ in max(0, min(cells - 1, driver + Int.random(in: -20...20, using: &generator))) })
            nets.append(.init(name: "n\(driver)", terminals: [.pin(instance: "c\(driver)", pin: "Y")] + loads.sorted().map { .pin(instance: "c\($0)", pin: "A") },
                              state: .unrouted))
        }
        nets.append(.init(name: "in", terminals: [.port("in"), .pin(instance: "fixed", pin: "A"), .pin(instance: "c0", pin: "A")], state: .unrouted))
        let edge = Int64(rows) * 1000
        return state(rows: rows, sites: sites, instances: instances, nets: nets,
                     ports: [.init(name: "in", direction: .input, shapes: [LayerRect("m1", Rect(-200, 400, 0, 500))])],
                     regions: [.init(name: "left", rects: [Rect(0, edge - 2000, sites * 30, edge)], instances: (0..<min(cells / 20, Int(sites * 30 * 2 / 400 / 2))).map { "c\($0 * 7)" })],
                     blockages: [.init(layer: nil, rect: Rect(sites * 80, 0, sites * 90 + 50, 2500))])
    }
}
