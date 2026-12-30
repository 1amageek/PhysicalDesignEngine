import PhysicalDesignModel

/// Reads one flat structural Verilog module of mapped cells.
///
/// Every token is either understood or refused with its line. Bits of a vector are
/// named `name[index]`. Other modules in the source can only declare the ports of a
/// cell. They give the bit order that a connection of several nets to one vector
/// pin needs, because an abstract of the cell does not state it.
public struct NetlistReader: Sendable {
    public init() {}

    /// Returns the connectivity of the module named `top`.
    ///
    /// - Throws: `Refusal` when the source contains anything but declarations and cell instances,
    ///   or connects several nets to a pin whose bit order it does not declare.
    public func read(_ source: some Collection<UInt8>, top: String) throws -> MappedDesign {
        var parser = Parser(tokens: try NetlistTokenizer.tokens(of: Array(source)))
        return try parser.design(top: top)
    }

    static func refusal(_ code: String, line: Int, _ message: String, correction: String) -> Refusal {
        Refusal.input(code, field: "inputs.design line \(line)", message, correction: correction)
    }

    private struct Parser {
        /// A declared vector range, or `nil` for a scalar.
        private struct Declaration {
            var range: ClosedRange<Int>?
            var isDescending = true
            var direction: PortDirection?
        }

        /// A module with connections that still name the source pins.
        private struct Module {
            /// One connected pin with its nets from the most significant bit down.
            struct Connection {
                let pin: String
                let nets: [String]
                let line: Int
            }

            struct Instance {
                let name: String
                let master: String
                let connections: [Connection]
            }

            var name: String
            var line: Int
            var ports: [MappedDesign.Port]
            /// The bits of each port from the most significant one down; a scalar has its own name.
            var bits: [String: [String]]
            var instances: [Instance]
        }

        private let tokens: [NetlistTokenizer.Token]
        private var index = 0
        private var declarations: [String: Declaration] = [:]
        /// Names of vector bits, which an escaped scalar must not repeat.
        private var bitNames: Set<String> = []

        init(tokens: [NetlistTokenizer.Token]) { self.tokens = tokens }

        private var current: NetlistTokenizer.Token { tokens[index] }

        private mutating func advance() -> NetlistTokenizer.Token {
            let token = tokens[index]
            if index < tokens.count - 1 { index += 1 }
            return token
        }

        private func unexpected(_ expected: String) -> Refusal {
            NetlistReader.refusal("netlist_syntax", line: current.line,
                                  "Expected \(expected), found \(current.text.isEmpty ? "the end of the source" : current.text).",
                                  correction: "Supply a flat structural netlist of declarations and cell instances.")
        }

        private mutating func match(_ symbol: String) -> Bool {
            guard current.kind == .symbol || current.kind == .word, current.text == symbol else { return false }
            _ = advance()
            return true
        }

        private mutating func expect(_ symbol: String) throws {
            guard match(symbol) else { throw unexpected("\(symbol)") }
        }

        private mutating func name() throws -> String {
            guard current.kind == .escaped || (current.kind == .word && !NetlistTokenizer.keywords.contains(current.text)) else {
                throw unexpected("a name")
            }
            return advance().text
        }

        private mutating func integer() throws -> Int {
            guard current.kind == .number, let value = Int(current.text) else { throw unexpected("a decimal index") }
            _ = advance()
            return value
        }

        private mutating func range() throws -> (ClosedRange<Int>, Bool)? {
            guard match("[") else { return nil }
            let first = try integer()
            try expect(":")
            let last = try integer()
            try expect("]")
            return (min(first, last)...max(first, last), first >= last)
        }

        mutating func design(top: String) throws -> MappedDesign {
            var modules: [String: Module] = [:]
            repeat {
                let module = try module()
                guard modules.updateValue(module, forKey: module.name) == nil else {
                    throw NetlistReader.refusal("repeated_module", line: module.line, "Module \(module.name) is defined twice.",
                                                correction: "Define every module once.")
                }
            } while current.kind != .end
            guard let design = modules.removeValue(forKey: top) else {
                throw Refusal.input("design_name_mismatch", field: "inputs.design",
                                    "The netlist defines \(modules.keys.sorted().joined(separator: ", ")), not \(top).",
                                    correction: "Name the module that the netlist defines.")
            }
            if let hierarchical = modules.values.filter({ !$0.instances.isEmpty }).min(by: { $0.line < $1.line }) {
                throw NetlistReader.refusal("not_flat", line: hierarchical.line, "Module \(hierarchical.name) contains instances.",
                                            correction: "Supply one flat module. Other modules can only declare the ports of a cell.")
            }
            let instances = try design.instances.map { instance in
                var connections: [String: String] = [:]
                for connection in instance.connections {
                    let bits = try bits(of: connection, on: instance, interface: modules[instance.master])
                    for (bit, net) in zip(bits, connection.nets) {
                        guard connections.updateValue(net, forKey: bit) == nil else {
                            throw NetlistReader.refusal("repeated_pin", line: connection.line, "\(instance.name)/\(bit) is connected twice.",
                                                        correction: "Connect every pin once.")
                        }
                    }
                }
                return MappedDesign.Instance(name: instance.name, master: instance.master, connections: connections)
            }
            return MappedDesign(name: design.name, ports: design.ports, instances: instances)
        }

        /// Returns the pin bits that the nets of a connection belong to, in the same order.
        private func bits(of connection: Module.Connection, on instance: Module.Instance, interface: Module?) throws -> [String] {
            guard let interface else {
                guard connection.nets.count == 1 else {
                    throw NetlistReader.refusal(
                        "undeclared_bit_order", line: connection.line,
                        "\(connection.nets.count) nets are connected to \(instance.name)/\(connection.pin), and the source does not declare the bits of the pin.",
                        correction: "Add an empty module \(instance.master) that declares its ports.")
                }
                return [connection.pin]
            }
            guard let bits = interface.bits[connection.pin] else {
                throw NetlistReader.refusal("undeclared_pin", line: connection.line, "Module \(instance.master) declares no port \(connection.pin).",
                                            correction: "Connect a declared port.")
            }
            guard bits.count == connection.nets.count else {
                throw NetlistReader.refusal("connection_width", line: connection.line,
                                            "\(connection.nets.count) nets are connected to the \(bits.count) bits of \(instance.name)/\(connection.pin).",
                                            correction: "Connect as many nets as the port has bits.")
            }
            return bits
        }

        private mutating func module() throws -> Module {
            declarations = [:]
            bitNames = []
            try expect("module")
            let line = current.line
            let module = try name()
            var order: [String] = []
            if match("("), !match(")") {
                var direction: PortDirection?
                var vector: (ClosedRange<Int>, Bool)?
                repeat {
                    if let declared = try portDirection() {
                        direction = declared
                        vector = try range()
                    }
                    let line = current.line
                    let port = try name()
                    order.append(port)
                    if let direction { try declare(port, direction: direction, vector, line: line) }
                } while match(",")
                try expect(")")
            }
            try expect(";")
            var instances: [Module.Instance] = []
            var names: Set<String> = []
            while !match("endmodule") {
                if let direction = try portDirection() {
                    try declarationList(direction)
                } else if match("wire") || match("tri") {
                    try declarationList(nil)
                } else {
                    let line = current.line
                    let instance = try instance()
                    guard names.insert(instance.name).inserted else {
                        throw NetlistReader.refusal("repeated_instance", line: line, "Instance \(instance.name) is defined twice.",
                                                    correction: "Give every instance its own name.")
                    }
                    instances.append(instance)
                }
            }
            let ports = try ports(order)
            let bits = Dictionary(uniqueKeysWithValues: order.map { ($0, bits(of: $0)) })
            return Module(name: module, line: line, ports: ports, bits: bits, instances: instances)
        }

        /// Returns the bits of a declared name from the most significant one down.
        private func bits(of name: String) -> [String] {
            guard let declaration = declarations[name], let range = declaration.range else { return [name] }
            return (declaration.isDescending ? Array(range.reversed()) : Array(range)).map { "\(name)[\($0)]" }
        }

        private mutating func portDirection() throws -> PortDirection? {
            let direction: PortDirection
            if match("input") { direction = .input } else if match("output") { direction = .output }
            else if match("inout") { direction = .bidirectional } else { return nil }
            _ = match("wire")
            return direction
        }

        private mutating func declarationList(_ direction: PortDirection?) throws {
            let vector = try range()
            repeat {
                let line = current.line
                try declare(try name(), direction: direction, vector, line: line)
            } while match(",")
            try expect(";")
        }

        private mutating func declare(_ name: String, direction: PortDirection?, _ vector: (ClosedRange<Int>, Bool)?,
                                      line: Int) throws {
            var declaration = Declaration(range: vector?.0, isDescending: vector?.1 ?? true, direction: direction)
            if let existing = declarations[name] {
                // A port can also be declared as a wire with the same range.
                guard existing.range == declaration.range, existing.direction == nil || direction == nil else {
                    throw NetlistReader.refusal("repeated_declaration", line: line, "\(name) is declared twice.",
                                                correction: "Declare every name once.")
                }
                declaration.direction = existing.direction ?? direction
            } else if let range = declaration.range {
                for bit in range { bitNames.insert("\(name)[\(bit)]") }
            }
            declarations[name] = declaration
            guard declaration.range != nil || !bitNames.contains(name) else {
                throw NetlistReader.refusal("ambiguous_name", line: line, "The name \(name) is also a bit of a vector.",
                                            correction: "Rename the scalar or the vector.")
            }
        }

        private func ports(_ order: [String]) throws -> [MappedDesign.Port] {
            var result: [MappedDesign.Port] = []
            var seen: Set<String> = []
            for name in order {
                guard let declaration = declarations[name], let direction = declaration.direction, seen.insert(name).inserted else {
                    throw Refusal.input("port_declaration", field: "inputs.design",
                                        "Port \(name) has no direction or appears twice in the port list.",
                                        correction: "Declare the direction of every port once.")
                }
                result += bits(of: name).map { .init(name: $0, direction: direction, net: $0) }
            }
            if let hidden = declarations.keys.sorted().first(where: { declarations[$0]?.direction != nil && !seen.contains($0) }) {
                throw Refusal.input("port_declaration", field: "inputs.design",
                                    "\(hidden) has a direction but is not in the port list.",
                                    correction: "List every port in the module header.")
            }
            return result
        }

        private mutating func instance() throws -> Module.Instance {
            let master = try name()
            let instance = try name()
            try expect("(")
            var connections: [Module.Connection] = []
            if !match(")") {
                repeat {
                    try expect(".")
                    let line = current.line
                    let pin = try name()
                    try expect("(")
                    if match(")") { continue }
                    connections.append(.init(pin: pin, nets: try nets(), line: line))
                    try expect(")")
                } while match(",")
                try expect(")")
            }
            try expect(";")
            return .init(name: instance, master: master, connections: connections)
        }

        /// Reads a net, a vector, a part of a vector or a concatenation of these, from the most significant bit down.
        private mutating func nets() throws -> [String] {
            guard match("{") else { return try operand() }
            var nets: [String] = []
            repeat { nets += try operand() } while match(",")
            try expect("}")
            return nets
        }

        private mutating func operand() throws -> [String] {
            let line = current.line
            let isEscaped = current.kind == .escaped
            let base = try name()
            guard match("[") else {
                if isEscaped, declarations[base]?.range == nil, bitNames.contains(base) {
                    throw NetlistReader.refusal("ambiguous_name", line: line, "The name \(base) is also a bit of a vector.",
                                                correction: "Rename the scalar or the vector.")
                }
                return bits(of: base)
            }
            let first = try integer()
            let last = match(":") ? try integer() : first
            try expect("]")
            guard let declaration = declarations[base], let range = declaration.range, range.contains(first), range.contains(last) else {
                throw NetlistReader.refusal("undeclared_bit", line: line, "\(base)[\(first)\(last == first ? "" : ":\(last)")] is not declared.",
                                            correction: "Declare the vector with a range that contains the bits.")
            }
            guard first == last || (first > last) == declaration.isDescending else {
                throw NetlistReader.refusal("reversed_part", line: line, "\(base)[\(first):\(last)] runs against the declared range.",
                                            correction: "Select the bits in the declared order.")
            }
            return stride(from: first, through: last, by: first <= last ? 1 : -1).map { "\(base)[\($0)]" }
        }
    }
}
