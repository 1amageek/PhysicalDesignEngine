/// The connectivity of a gate-level netlist.
public struct MappedDesign: Sendable, Hashable {
    public struct Port: Sendable, Hashable {
        public var name: String
        public var direction: PortDirection
        public var net: String
        public init(name: String, direction: PortDirection, net: String) {
            self.name = name
            self.direction = direction
            self.net = net
        }
    }

    public struct Instance: Sendable, Hashable {
        public var name: String
        public var master: String
        /// Net for each connected pin.
        public var connections: [String: String]
        public init(name: String, master: String, connections: [String: String]) {
            self.name = name
            self.master = master
            self.connections = connections
        }
    }

    public var name: String
    public var ports: [Port]
    public var instances: [Instance]

    public init(name: String, ports: [Port], instances: [Instance]) {
        self.name = name
        self.ports = ports.sorted { $0.name < $1.name }
        self.instances = instances.sorted { $0.name < $1.name }
    }

    /// The terminals of every net.
    public func terminals() -> [String: Set<Terminal>] {
        var result: [String: Set<Terminal>] = [:]
        for port in ports { result[port.net, default: []].insert(.port(port.name)) }
        for instance in instances {
            for (pin, net) in instance.connections {
                result[net, default: []].insert(.pin(instance: instance.name, pin: pin))
            }
        }
        return result
    }
}
