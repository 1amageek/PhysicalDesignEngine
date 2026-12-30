import Foundation
import PhysicalDesignModel

/// Encodes with one byte form and decodes without ignoring a key.
enum CanonicalJSON {
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// Encodes with the same bytes and reports the work to `budget`.
    static func encode(_ value: some Encodable, _ budget: ExecutionBudget) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.userInfo[.executionBudget] = budget
        let data = try encoder.encode(value)
        try budget.spend(data.count / 4096 + 1)
        try budget.observe()
        return data
    }

    /// Decodes a stored document and reports the work to `budget`.
    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data, _ budget: ExecutionBudget) throws -> Value {
        try budget.spend(data.count / 4096 + 1)
        try budget.observe()
        let decoder = JSONDecoder()
        decoder.userInfo[.executionBudget] = budget
        return try decoder.decode(type, from: data)
    }

    /// Decodes a request document and refuses every key that its type does not define.
    ///
    /// - Parameter isExempt: Whether the keys of a decoded value are not examined.
    static func decodeStrictly<Value: Codable>(_ type: Value.Type, from data: Data, unless isExempt: (Value) -> Bool) throws -> Value {
        let value: Value
        do {
            value = try JSONDecoder().decode(type, from: data)
        } catch let error as DecodingError {
            throw Refusal.input("invalid_request", field: path(of: error), describe(error),
                                correction: "Supply the field as the interface reference defines it.")
        }
        if let key = JSONKeyScanner.firstRepeatedKey(in: data) {
            throw Refusal.input("repeated_field", field: key, "The field \(key) appears twice in one object.",
                                correction: "Supply each field once.")
        }
        if isExempt(value) { return value }
        let supplied = try JSONSerialization.jsonObject(with: data)
        let understood = try JSONSerialization.jsonObject(with: encode(value))
        if let key = unknownKey(supplied, understood, path: "") {
            throw Refusal.input("unknown_field", field: key, "The operation does not consume the field \(key).",
                                correction: "Remove the field.")
        }
        return value
    }

    /// Returns the path of the first supplied key that the decoded value does not encode.
    private static func unknownKey(_ supplied: Any, _ understood: Any?, path: String) -> String? {
        if let supplied = supplied as? [String: Any] {
            let known = understood as? [String: Any] ?? [:]
            for key in supplied.keys.sorted() {
                let name = path.isEmpty ? key : "\(path).\(key)"
                guard let value = supplied[key] else { continue }
                guard let match = known[key] else { return name }
                if let found = unknownKey(value, match, path: name) { return found }
            }
        } else if let supplied = supplied as? [Any], let known = understood as? [Any] {
            for (index, value) in supplied.enumerated() where index < known.count {
                if let found = unknownKey(value, known[index], path: "\(path)[\(index)]") { return found }
            }
        }
        return nil
    }

    private static func context(_ error: DecodingError) -> (DecodingError.Context, (any CodingKey)?) {
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context): (context, nil)
        case .keyNotFound(let key, let context): (context, key)
        @unknown default: (.init(codingPath: [], debugDescription: "\(error)"), nil)
        }
    }

    private static func path(of error: DecodingError) -> String {
        let (context, key) = context(error)
        let names = (context.codingPath + (key.map { [$0] } ?? [])).map { $0.intValue.map(String.init) ?? $0.stringValue }
        return names.isEmpty ? "request" : names.joined(separator: ".")
    }

    private static func describe(_ error: DecodingError) -> String {
        let (context, key) = context(error)
        return key == nil ? context.debugDescription : "The field is missing."
    }
}
