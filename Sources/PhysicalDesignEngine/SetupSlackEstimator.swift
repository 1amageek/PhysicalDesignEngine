import Foundation
import PDKCore
import PhysicalDesignConstruction
import PhysicalDesignModel
import SetupAnalysis
import TimingCore

/// Measures the setup slack of a state with the analysis of TimingEngine.
struct SetupSlackEstimator: SlackEstimator {
    private struct Corner {
        let name: String
        let analyzer: SetupAnalyzer
        /// Ohm and farad for each unit of a tree, which is half a database unit.
        let resistance: Double
        let capacitance: Double
    }

    private let corners: [Corner]
    private let budget: ExecutionBudget

    /// Reads the sources and binds them to the nets of `state`.
    init(_ parameters: TimingParameters, state: PhysicalState, top: String, manifest: PDKManifest, directory: String, loader: InputLoader,
         budget: ExecutionBudget) throws {
        try parameters.validate()
        self.budget = budget
        let field = "parameters.timing"
        let constraints = try loader.bytes(parameters.constraints, field: "\(field).constraints")
        let netlist = try Self.netlist(of: state, top: top, budget)
        let cells = Set(netlist.instances.map(\.cell)), units = 2 * Double(state.databaseUnitsPerMicron)
        corners = try parameters.corners.enumerated().map { index, corner in
            let field = "\(field).corners[\(index)].libraries"
            let views = try corner.libraries.enumerated().map { number, name in
                let source = try loader.asset(name, manifest, directory, formats: [.liberty], field: "\(field)[\(number)]").data
                try budget.spend(source.count)
                do {
                    return try LibertyParser().timingView(of: source, cells: cells)
                } catch let error as TimingError {
                    throw Refusal(.unsupportedStatement, code: "unreadable_timing_view", subject: name, "The timing view cannot be read: \(error)")
                }
            }
            // The constraints have no units of their own, so libraries with different ones give them no meaning.
            if let other = views.firstIndex(where: { $0.timeUnit != views[0].timeUnit || $0.capacitanceUnit != views[0].capacitanceUnit }) {
                throw Refusal(.unsupportedStatement, code: "different_units", subject: corner.libraries[other],
                              "The units of time or capacitance differ from those of \(corner.libraries[0]).")
            }
            do {
                let limits = try SetupConstraints(sdc: constraints, timeUnit: views[0].timeUnit, capacitanceUnit: views[0].capacitanceUnit)
                return Corner(name: corner.name, analyzer: try SetupAnalyzer(netlist: netlist, views: views, constraints: limits),
                              resistance: Double(corner.resistance) * 1e-3 / units, capacitance: Double(corner.capacitance) * 1e-18 / units)
            } catch let error as SetupAnalysisError {
                throw Self.refusal(for: error, libraries: field)
            }
        }
        try budget.observe()
    }

    func slacks(for trees: NetTrees) throws -> [CornerSlack] {
        try corners.map { corner in
            try budget.spend(trees.connections.count + trees.starts.count)
            try budget.observe()
            var wires = WireEstimate()
            wires.reserveCapacity(netCount: trees.starts.count - 1, segmentCount: trees.connections.count)
            for net in 0..<(trees.starts.count - 1) {
                wires.appendNet(trees.connections[trees.starts[net]..<trees.starts[net + 1]].lazy.map {
                    .init(from: $0.from, to: $0.to, resistance: Double($0.length) * corner.resistance, capacitance: Double($0.length) * corner.capacitance)
                })
            }
            let report = try corner.analyzer.report(for: wires)
            func femtoseconds(_ time: Double) throws -> Int64 {
                guard let value = Int64(exactly: (time * 1e15).rounded()) else {
                    throw Refusal(.infeasible, code: "slack_range", subject: corner.name, "A slack is outside the range of the result.")
                }
                return value
            }
            return CornerSlack(corner: corner.name, worst: try report.worstSlack.map(femtoseconds),
                               totalNegative: try femtoseconds(report.totalNegativeSlack),
                               unconstrainedEndpoints: Int64(report.unconstrainedEndpoints.count), nets: try report.netSlacks.map { try $0.map(femtoseconds) })
        }
    }

    /// Returns the connected instances with the nets and terminals in the order of the state.
    private static func netlist(of state: PhysicalState, top: String, _ budget: ExecutionBudget) throws -> SetupNetlist {
        let ports = Dictionary(uniqueKeysWithValues: state.ports.enumerated().map { ($1.name, $0) })
        let masters = Dictionary(uniqueKeysWithValues: state.instances.map { ($0.name, $0.master) })
        func missing(_ object: String, _ net: String) -> Refusal {
            Refusal(.unsupportedOperation, code: "timing_netlist", subject: net, "The net names \(object), which the revision does not have.")
        }
        var instances: [SetupNetlist.Instance] = [], indices: [String: Int] = [:]
        let nets = try state.nets.map { net in
            try budget.spend(net.terminals.count + 1)
            return SetupNetlist.Net(name: net.name, terminals: try net.terminals.map { terminal in
                switch terminal {
                case .port(let name):
                    guard let port = ports[name] else { throw missing(name, net.name) }
                    return .port(port)
                case .pin(let name, let pin):
                    guard let master = masters[name] else { throw missing(name, net.name) }
                    let index = indices[name] ?? instances.count
                    if index == instances.count {
                        indices[name] = index
                        instances.append(.init(name: name, cell: master))
                    }
                    return .pin(instance: index, name: pin)
                }
            })
        }
        let directions = state.ports.map { port -> SetupNetlist.Direction? in
            switch port.direction {
            case .input: .input
            case .output: .output
            case .bidirectional, .feedthrough: nil
            }
        }
        for (port, direction) in zip(state.ports, directions) where direction == nil {
            throw Refusal(.unsupportedOperation, code: "timing_port_direction", subject: port.name,
                          "Setup analysis has no meaning for a port of direction \(port.direction.rawValue).")
        }
        return SetupNetlist(name: top, ports: zip(state.ports, directions).map { .init(name: $0.name, direction: $1 ?? .input) }, instances: instances, nets: nets)
    }

    /// Names the source that a fact belongs to.
    private static func refusal(for error: SetupAnalysisError, libraries: String) -> Refusal {
        let message = error.errorDescription ?? "\(error)"
        switch error {
        case .constraint, .unknownObject, .differentDesign:
            return .input("timing_constraints", field: "parameters.timing.constraints", message, correction: "Supply constraints of this design.")
        case .unsupportedConstraint, .clocksWithoutCommonPeriod, .tooManyClocks:
            return Refusal(.unsupportedStatement, code: "unsupported_constraint", subject: "parameters.timing.constraints", message)
        case .undeclaredCell, .ambiguousCell, .unknownTerminal:
            return .input("timing_libraries", field: libraries, message, correction: "Name the assets that together declare each connected cell once.")
        case .repeatedTerminal, .unsupportedDirection, .severalDrivers, .combinationalLoop, .invalidWires:
            return Refusal(.unsupportedOperation, code: "timing_netlist", subject: "design.netlist", message)
        }
    }
}
