import PhysicalDesignModel

/// The signal connections of a physical design without its geometry.
public struct PhysicalConnectivity: Sendable, Hashable, Codable {
    public struct Cell: Sendable, Hashable, Codable {
        public var id: String
        public var master: String
        public init(id: String, master: String) {
            self.id = id
            self.master = master
        }
    }

    /// A pin of a cell, or a port of the design when `cellID` is absent.
    public struct Pin: Sendable, Hashable, Codable {
        public var id: String
        public var cellID: String?
        public var name: String
        public var netID: String?
        public var direction: PortDirection
        public init(id: String, cellID: String? = nil, name: String, netID: String?, direction: PortDirection) {
            self.id = id
            self.cellID = cellID
            self.name = name
            self.netID = netID
            self.direction = direction
        }
    }

    public struct Net: Sendable, Hashable, Codable {
        public var id: String
        public var pinIDs: [String]
        public init(id: String, pinIDs: [String]) {
            self.id = id
            self.pinIDs = pinIDs
        }
    }

    public var topCell: String
    public var cells: [Cell]
    public var pins: [Pin]
    public var nets: [Net]

    public init(topCell: String, cells: [Cell] = [], pins: [Pin] = [], nets: [Net] = []) {
        self.topCell = topCell
        self.cells = cells
        self.pins = pins
        self.nets = nets
    }

    /// Creates the connections of `state`.
    ///
    /// Cells without a signal connection, such as taps, carry no logic and are left out.
    /// So are protection cells, whose pin drives nothing.
    /// Cell pins are named `cell/pin`. Ports keep their name.
    ///
    /// - Throws: `PhysicalLogicHandoffError` for a terminal without a master pin or port.
    public init(_ state: PhysicalState, masters: [String: ProcessRules.Master]) throws(PhysicalLogicHandoffError) {
        let state = state.canonical()
        self.init(topCell: state.designName)
        let instances = Dictionary(state.instances.map { ($0.name, $0.master) }, uniquingKeysWith: { first, _ in first })
        let ports = Dictionary(state.ports.map { ($0.name, $0.direction) }, uniquingKeysWith: { first, _ in first })
        let protections = Set(state.instances.lazy.filter { $0.origin == .physicalOnly && masters[$0.master]?.protectionPin != nil }.map(\.name))
        var used: Set<String> = []
        for net in state.nets {
            var members: [String] = []
            for terminal in net.terminals {
                let pin: Pin
                switch terminal {
                case .pin(let instance, _) where protections.contains(instance): continue
                case .pin(let instance, let name):
                    guard let master = instances[instance],
                          let definition = masters[master]?.pins.first(where: { $0.name == name }) else {
                        throw .invalidMapping("No master pin for \(instance)/\(name)")
                    }
                    pin = Pin(id: "\(instance)/\(name)", cellID: instance, name: name, netID: net.name, direction: definition.direction)
                    if used.insert(instance).inserted { cells.append(Cell(id: instance, master: master)) }
                case .port(let name):
                    guard let direction = ports[name] else { throw .invalidMapping("No port \(name)") }
                    pin = Pin(id: name, name: name, netID: net.name, direction: direction)
                }
                pins.append(pin)
                members.append(pin.id)
            }
            nets.append(Net(id: net.name, pinIDs: members))
        }
    }
}
