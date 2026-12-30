/// A part of the state that an operation can change.
public enum StatePart: String, Sendable, Hashable, CaseIterable {
    case frame, instances, ports, nets, supply, viaDefinitions, fill
}
