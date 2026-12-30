import PhysicalDesignModel

/// Reads one flat structural Verilog module of mapped cells.
///
/// Every token is either understood or refused with its line. Bits of a vector are
/// named `name[index]`. Other modules in the source can only declare the ports of a
/// cell. They give the bit order that a connection of several nets to one vector
/// pin needs, because an abstract of the cell does not state it.
///
/// A module is read completely before its names are resolved, so a declaration has the same
/// meaning before and after its uses.
public struct NetlistReader: Sendable {
    private let budget: ExecutionBudget

    public init(budget: ExecutionBudget) { self.budget = budget }

    /// Returns the connectivity of the module named `top`.
    ///
    /// - Throws: `Refusal` when the source contains anything but declarations and cell instances,
    ///   or connects several nets to a pin whose bit order it does not declare.
    public func read(_ source: some Collection<UInt8>, top: String) throws -> MappedDesign {
        var parser = Parser(tokens: try NetlistTokenizer.tokens(of: Array(source), budget: budget), budget: budget)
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

            /// Whether an index selects a bit of the vector.
            func contains(_ index: Int) -> Bool { range?.contains(index) ?? false }
        }

        /// A net, a vector or a part of a vector as a connection names it.
        private struct Operand {
            let base: String
            let part: (first: Int, last: Int)?
            let line: Int
        }

        /// A module with connections that still name the source pins.
        private struct Module {
            /// One connected pin with its operands from the most significant bit down.
            struct Connection {
                let pin: String
                let operands: [Operand]
                let line: Int
            }

            struct Instance {
                let name: String
                let master: String
                let connections: [Connection]
            }

            var name: String
            var line: Int
            /// The names of the header in their order.
            var ports: [String]
            var declarations: [String: Declaration]
            var instances: [Instance]
        }

        private let tokens: [NetlistTokenizer.Token]
        private var index = 0
        private var declarations: [String: Declaration] = [:]
        private let budget: ExecutionBudget

        init(tokens: [NetlistTokenizer.Token], budget: ExecutionBudget) {
            self.tokens = tokens
            self.budget = budget
        }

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
                    var nets: [String] = []
                    for operand in connection.operands { try append(operand, of: design, to: &nets) }
                    let bits = try bits(of: connection, width: nets.count, on: instance, interface: modules[instance.master])
                    for (bit, net) in zip(bits, nets) {
                        guard connections.updateValue(net, forKey: bit) == nil else {
                            throw NetlistReader.refusal("repeated_pin", line: connection.line, "\(instance.name)/\(bit) is connected twice.",
                                                        correction: "Connect every pin once.")
                        }
                    }
                }
                return MappedDesign.Instance(name: instance.name, master: instance.master, connections: connections)
            }
            var ports: [MappedDesign.Port] = []
            for name in design.ports {
                guard let direction = design.declarations[name]?.direction else { continue }
                ports += try bits(of: name, in: design).map { .init(name: $0, direction: direction, net: $0) }
            }
            return MappedDesign(name: design.name, ports: ports, instances: instances)
        }

        /// Returns the pin bits that the nets of a connection belong to, in the same order.
        private func bits(of connection: Module.Connection, width: Int, on instance: Module.Instance, interface: Module?) throws -> [String] {
            guard let interface else {
                guard width == 1 else {
                    throw NetlistReader.refusal(
                        "undeclared_bit_order", line: connection.line,
                        "\(width) nets are connected to \(instance.name)/\(connection.pin), and the source does not declare the bits of the pin.",
                        correction: "Add an empty module \(instance.master) that declares its ports.")
                }
                return [connection.pin]
            }
            guard interface.ports.contains(connection.pin) else {
                throw NetlistReader.refusal("undeclared_pin", line: connection.line, "Module \(instance.master) declares no port \(connection.pin).",
                                            correction: "Connect a declared port.")
            }
            let bits = try bits(of: connection.pin, in: interface)
            guard bits.count == width else {
                throw NetlistReader.refusal("connection_width", line: connection.line,
                                            "\(width) nets are connected to the \(bits.count) bits of \(instance.name)/\(connection.pin).",
                                            correction: "Connect as many nets as the port has bits.")
            }
            return bits
        }

        /// Returns the bits of a name from the most significant one down; a scalar has its own name.
        private func bits(of name: String, in module: Module) throws -> [String] {
            guard let declaration = module.declarations[name], let range = declaration.range else { return [name] }
            var bits: [String] = []
            func add(_ index: Int) throws {
                try budget.spend()
                bits.append("\(name)[\(index)]")
            }
            if declaration.isDescending { for index in range.reversed() { try add(index) } } else { for index in range { try add(index) } }
            return bits
        }

        /// Appends the nets of an operand from the most significant bit down.
        private func append(_ operand: Operand, of module: Module, to nets: inout [String]) throws {
            let declaration = module.declarations[operand.base]
            guard let (first, last) = operand.part else {
                // Without a declaration, the name is a scalar net.
                if declaration == nil { try requireUnambiguous(operand.base, module, line: operand.line) }
                nets += try bits(of: operand.base, in: module)
                return
            }
            guard let declaration, declaration.contains(first), declaration.contains(last) else {
                throw NetlistReader.refusal("undeclared_bit", line: operand.line,
                                            "\(operand.base)[\(first)\(last == first ? "" : ":\(last)")] is not declared.",
                                            correction: "Declare the vector with a range that contains the bits.")
            }
            guard first == last || (first > last) == declaration.isDescending else {
                throw NetlistReader.refusal("reversed_part", line: operand.line, "\(operand.base)[\(first):\(last)] runs against the declared range.",
                                            correction: "Select the bits in the declared order.")
            }
            let range = min(first, last)...max(first, last)
            func add(_ index: Int) throws {
                try budget.spend()
                nets.append("\(operand.base)[\(index)]")
            }
            if first > last { for index in range.reversed() { try add(index) } } else { for index in range { try add(index) } }
        }

        /// Refuses a scalar with the name of a vector bit, because both would become one net.
        private func requireUnambiguous(_ name: String, _ module: Module, line: Int) throws {
            guard name.hasSuffix("]"), let bracket = name.lastIndex(of: "[") else { return }
            let index = name[name.index(after: bracket)...].dropLast()
            guard let value = Int(index), String(value) == index, let vector = module.declarations[String(name[..<bracket])],
                  vector.contains(value) else { return }
            throw NetlistReader.refusal("ambiguous_name", line: line, "The name \(name) is also a bit of a vector.",
                                        correction: "Rename the scalar or the vector.")
        }

        private mutating func module() throws -> Module {
            declarations = [:]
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
            try requireDirections(of: order)
            let result = Module(name: module, line: line, ports: order, declarations: declarations, instances: instances)
            for (name, declaration) in declarations where declaration.range == nil {
                try requireUnambiguous(name, result, line: line)
            }
            return result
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
            }
            declarations[name] = declaration
        }

        /// Requires that the header and the declarations name the same ports.
        private func requireDirections(of order: [String]) throws {
            var seen: Set<String> = []
            for name in order {
                guard declarations[name]?.direction != nil, seen.insert(name).inserted else {
                    throw Refusal.input("port_declaration", field: "inputs.design",
                                        "Port \(name) has no direction or appears twice in the port list.",
                                        correction: "Declare the direction of every port once.")
                }
            }
            if let hidden = declarations.keys.sorted().first(where: { declarations[$0]?.direction != nil && !seen.contains($0) }) {
                throw Refusal.input("port_declaration", field: "inputs.design",
                                    "\(hidden) has a direction but is not in the port list.",
                                    correction: "List every port in the module header.")
            }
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
                    connections.append(.init(pin: pin, operands: try operands(), line: line))
                    try expect(")")
                } while match(",")
                try expect(")")
            }
            try expect(";")
            return .init(name: instance, master: master, connections: connections)
        }

        /// Reads a net, a vector, a part of a vector or a concatenation of these, from the most significant bit down.
        private mutating func operands() throws -> [Operand] {
            guard match("{") else { return [try operand()] }
            var operands: [Operand] = []
            repeat { operands.append(try operand()) } while match(",")
            try expect("}")
            return operands
        }

        private mutating func operand() throws -> Operand {
            let line = current.line
            let base = try name()
            guard match("[") else { return Operand(base: base, part: nil, line: line) }
            let first = try integer()
            let last = match(":") ? try integer() : first
            try expect("]")
            return Operand(base: base, part: (first, last), line: line)
        }
    }
}
