import Foundation

/// Finds a key that one object of a JSON document contains twice.
///
/// Decoders keep one of the values and say nothing about the other one.
enum JSONKeyScanner {
    private struct Container {
        /// The keys of an object, or `nil` for an array.
        var keys: Set<String>?
        /// The path of the member that is being read.
        var member = ""
        var index = 0
        let path: String
    }

    /// Returns the path of the first repeated key.
    ///
    /// - Precondition: `data` is a valid JSON document.
    /// - Complexity: O(n) in the number of bytes.
    static func firstRepeatedKey(in data: Data) -> String? {
        let bytes = [UInt8](data)
        var open: [Container] = []
        var index = 0
        var expectsKey = false
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "{"):
                open.append(Container(keys: [], path: path(of: open.last)))
                expectsKey = true
            case UInt8(ascii: "["):
                open.append(Container(keys: nil, path: path(of: open.last)))
                expectsKey = false
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                _ = open.popLast()
                expectsKey = false
            case UInt8(ascii: ","):
                guard let last = open.indices.last else { break }
                open[last].index += 1
                expectsKey = open[last].keys != nil
            case UInt8(ascii: "\""):
                let start = index
                index += 1
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") { index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1 }
                guard expectsKey, let last = open.indices.last, index < bytes.count else { break }
                expectsKey = false
                let key = text(of: bytes[start...index])
                open[last].member = open[last].path.isEmpty ? key : "\(open[last].path).\(key)"
                if open[last].keys?.insert(key).inserted == false { return open[last].member }
            default: break
            }
            index += 1
        }
        return nil
    }

    private static func path(of container: Container?) -> String {
        guard let container else { return "" }
        return container.keys == nil ? "\(container.path)[\(container.index)]" : container.member
    }

    /// Returns the characters of a string literal, so that two spellings of a key are equal.
    private static func text(of literal: ArraySlice<UInt8>) -> String {
        do {
            return try JSONDecoder().decode(String.self, from: Data(literal))
        } catch {
            return String(decoding: literal.dropFirst().dropLast(), as: UTF8.self)
        }
    }
}
