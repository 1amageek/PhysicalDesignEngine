/// A connection point of a net.
public enum Terminal: Sendable, Hashable, Codable, Comparable {
    case port(String)
    case pin(instance: String, pin: String)

    private var key: (Int, String, String) {
        switch self {
        case .port(let name): (0, name, "")
        case .pin(let instance, let pin): (1, instance, pin)
        }
    }

    public static func < (left: Terminal, right: Terminal) -> Bool { left.key < right.key }

    private enum CodingKeys: String, CodingKey { case port, instance, pin }

    public init(from decoder: any Decoder) throws {
        try decoder.spendWork()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let port = try values.decodeIfPresent(String.self, forKey: .port) {
            self = .port(port)
        } else {
            self = .pin(instance: try values.decode(String.self, forKey: .instance),
                        pin: try values.decode(String.self, forKey: .pin))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.spendWork()
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .port(let name): try values.encode(name, forKey: .port)
        case .pin(let instance, let pin):
            try values.encode(instance, forKey: .instance)
            try values.encode(pin, forKey: .pin)
        }
    }
}
