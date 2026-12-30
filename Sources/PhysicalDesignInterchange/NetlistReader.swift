import PhysicalDesignModel

/// Reads one flat structural Verilog module of mapped cells.
///
/// Every token is either understood or refused with its line. Bits of a vector are
/// named `name[index]`.
public struct NetlistReader: Sendable {
    public init() {}

    /// Returns the connectivity of the module named `top`.
    ///
    /// - Throws: `Refusal` when the source contains anything but declarations and cell instances.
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
            try expect("module")
            let line = current.line
            let module = try name()
            guard module == top else {
                throw NetlistReader.refusal("design_name_mismatch", line: line, "The netlist defines \(module), not \(top).",
                                            correction: "Name the module that the netlist defines.")
            }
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
            var instances: [MappedDesign.Instance] = []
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
            guard current.kind == .end else {
                throw NetlistReader.refusal("not_flat", line: current.line, "The source continues after the module \(top).",
                                            correction: "Supply one flat module.")
            }
            return MappedDesign(name: module, ports: try ports(order), instances: instances)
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
                guard let range = declaration.range else {
                    result.append(.init(name: name, direction: direction, net: name))
                    continue
                }
                let bits = declaration.isDescending ? Array(range.reversed()) : Array(range)
                result += bits.map { .init(name: "\(name)[\($0)]", direction: direction, net: "\(name)[\($0)]") }
            }
            if let hidden = declarations.keys.sorted().first(where: { declarations[$0]?.direction != nil && !seen.contains($0) }) {
                throw Refusal.input("port_declaration", field: "inputs.design",
                                    "\(hidden) has a direction but is not in the port list.",
                                    correction: "List every port in the module header.")
            }
            return result
        }

        private mutating func instance() throws -> MappedDesign.Instance {
            let master = try name()
            let instance = try name()
            try expect("(")
            var connections: [String: String] = [:]
            if !match(")") {
                repeat {
                    try expect(".")
                    let line = current.line
                    let pin = try name()
                    try expect("(")
                    if match(")") { continue }
                    let net = try net()
                    try expect(")")
                    guard connections.updateValue(net, forKey: pin) == nil else {
                        throw NetlistReader.refusal("repeated_pin", line: line, "\(instance)/\(pin) is connected twice.",
                                                    correction: "Connect every pin once.")
                    }
                } while match(",")
                try expect(")")
            }
            try expect(";")
            return .init(name: instance, master: master, connections: connections)
        }

        private mutating func net() throws -> String {
            let line = current.line
            let isEscaped = current.kind == .escaped
            let base = try name()
            let range = declarations[base]?.range
            guard match("[") else {
                if range != nil {
                    throw NetlistReader.refusal("vector_connection", line: line, "The vector \(base) is connected to one pin.",
                                                correction: "Connect one bit to each pin.")
                }
                if isEscaped, bitNames.contains(base) {
                    throw NetlistReader.refusal("ambiguous_name", line: line, "The name \(base) is also a bit of a vector.",
                                                correction: "Rename the scalar or the vector.")
                }
                return base
            }
            let bit = try integer()
            try expect("]")
            guard let range, range.contains(bit) else {
                throw NetlistReader.refusal("undeclared_bit", line: line, "\(base)[\(bit)] is not declared.",
                                            correction: "Declare the vector with a range that contains the bit.")
            }
            return "\(base)[\(bit)]"
        }
    }
}
