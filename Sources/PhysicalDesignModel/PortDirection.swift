/// The signal direction of a port or pin.
public enum PortDirection: String, Sendable, Hashable, Codable {
    case input, output, bidirectional, feedthrough
}
