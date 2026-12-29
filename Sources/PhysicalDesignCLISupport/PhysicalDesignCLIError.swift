import Foundation

/// A rejected command-line invocation or request document.
public enum PhysicalDesignCLIError: Error, LocalizedError, Sendable, Hashable {
    case missingValue(String)
    case unknownOption(String)
    case unreadableRequest(path: String, reason: String)
    case invalidRequest(reason: String)

    public var code: String {
        switch self {
        case .missingValue:
            return "missing_option_value"
        case .unknownOption:
            return "unknown_option"
        case .unreadableRequest:
            return "request_unreadable"
        case .invalidRequest:
            return "request_invalid"
        }
    }

    /// The correction of the rejected input.
    public var suggestedActions: [String] {
        switch self {
        case .missingValue:
            return ["provide_the_option_value"]
        case .unknownOption:
            return ["use_a_documented_option"]
        case .unreadableRequest:
            return ["provide_a_readable_request_file"]
        case .invalidRequest:
            return ["provide_a_valid_request_document"]
        }
    }

    public var errorDescription: String? {
        switch self {
        case .missingValue(let option):
            return "Option \(option) requires a value."
        case .unknownOption(let option):
            return "Unknown option \(option)."
        case .unreadableRequest(let path, let reason):
            return "Request file \(path) is unreadable: \(reason)"
        case .invalidRequest(let reason):
            return "Request document is invalid: \(reason)"
        }
    }
}
