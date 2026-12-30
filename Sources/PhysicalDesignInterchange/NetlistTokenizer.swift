import PhysicalDesignModel

/// Splits structural Verilog into tokens with line numbers.
enum NetlistTokenizer {
    enum Kind { case word, escaped, number, symbol, end }

    struct Token {
        let kind: Kind
        let text: String
        let line: Int
    }

    /// Words that cannot name an object. Statements that start with them are refused.
    static let keywords: Set<String> = [
        "module", "endmodule", "input", "output", "inout", "wire", "tri", "assign", "reg", "logic", "supply0", "supply1",
        "parameter", "localparam", "defparam", "always", "initial", "generate", "function", "task", "specify", "primitive",
        "and", "nand", "or", "nor", "xor", "xnor", "buf", "not", "bufif0", "bufif1", "notif0", "notif1", "signed",
    ]

    /// - Throws: `Refusal` for a byte that no supported token contains, such as one of a constant.
    static func tokens(of source: [UInt8], budget: ExecutionBudget) throws -> [Token] {
        var tokens: [Token] = []
        var index = 0, line = 1
        /// Counts long tokens and comments too, which contain no other token.
        func step() throws {
            index += 1
            if index.isMultiple(of: 4096) { try budget.spend() }
        }
        func isWord(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte == 36
        }
        func text(_ range: Range<Int>) -> String { String(decoding: source[range], as: UTF8.self) }
        func follows(_ first: UInt8, _ second: UInt8) -> Bool {
            index + 1 < source.count && source[index] == first && source[index + 1] == second
        }
        /// Skips to the end of a comment or attribute that two bytes close.
        func skip(_ first: UInt8, _ second: UInt8) throws {
            let start = line
            index += 2
            while !follows(first, second) {
                guard index < source.count else {
                    throw NetlistReader.refusal("netlist_syntax", line: start, "A comment or attribute has no end.",
                                                correction: "Close the comment or attribute.")
                }
                if source[index] == 10 { line += 1 }
                try step()
            }
            index += 2
        }
        while index < source.count {
            let byte = source[index]
            if byte == 10 { line += 1; try step(); continue }
            if byte == 32 || byte == 9 || byte == 13 { try step(); continue }
            if follows(47, 47) {
                while index < source.count, source[index] != 10 { try step() }
                continue
            }
            if follows(47, 42) { try skip(42, 47); continue }
            if follows(40, 42) { try skip(42, 41); continue }
            let start = index
            try budget.spend()
            if byte == 92 {
                index += 1
                while index < source.count, source[index] > 32 { try step() }
                guard index > start + 1 else {
                    throw NetlistReader.refusal("netlist_syntax", line: line, "An escaped name is empty.", correction: "Name the object.")
                }
                tokens.append(Token(kind: .escaped, text: text(start + 1..<index), line: line))
            } else if isWord(byte) {
                while index < source.count, isWord(source[index]) { try step() }
                let isNumber = (48...57).contains(byte)
                tokens.append(Token(kind: isNumber ? .number : .word, text: text(start..<index), line: line))
            } else if [40, 41, 44, 46, 58, 59, 91, 93, 123, 125].contains(byte) {
                index += 1
                tokens.append(Token(kind: .symbol, text: text(start..<index), line: line))
            } else {
                throw NetlistReader.refusal("netlist_syntax", line: line,
                                            "The character \(text(start..<start + 1)) starts no supported construct.",
                                            correction: "Drive constants with cells.")
            }
        }
        tokens.append(Token(kind: .end, text: "", line: line))
        return tokens
    }
}
