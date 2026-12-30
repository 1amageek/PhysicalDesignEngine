import CryptoKit
import Foundation

/// The SHA-256 digest that identifies stored bytes.
public struct ObjectID: Sendable, Hashable, Codable, CustomStringConvertible {
    public let hexadecimal: String

    /// Computes the identity of `data`.
    public init(of data: Data) { self.init(SHA256.hash(data: data)) }

    /// Computes the identity of `data` in blocks of 1 MiB.
    public init(of data: Data, _ progress: RegularFile.Progress) throws {
        var hash = SHA256()
        var start = data.startIndex
        while start < data.endIndex {
            let end = min(start + (1 << 20), data.endIndex)
            hash.update(data: data[start..<end])
            try progress((end - start) / 4096 + 1)
            start = end
        }
        self.init(hash.finalize())
    }

    private init(_ digest: SHA256.Digest) {
        hexadecimal = digest.map { byte in
            let text = String(byte, radix: 16)
            return text.count == 1 ? "0" + text : text
        }.joined()
    }

    /// Creates an identity from 64 lowercase hexadecimal digits, or returns `nil`.
    public init?(_ text: String) {
        guard text.utf8.count == 64, text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        hexadecimal = text
    }

    public var description: String { hexadecimal }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        let text = try value.decode(String.self)
        guard let identity = ObjectID(text) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "An identity has 64 lowercase hexadecimal digits.")
        }
        self = identity
    }

    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(hexadecimal)
    }
}
