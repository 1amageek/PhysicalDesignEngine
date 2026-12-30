import Foundation
import PhysicalDesignEngine
import PhysicalDesignModel
import PhysicalDesignPublication

/// The `physical-design` command without its process boundary.
public struct PhysicalDesignCommand: Sendable {
    /// The text and exit status of one invocation.
    public struct Outcome: Sendable, Hashable {
        public let output: Data
        public let exitCode: Int32
    }

    /// A document that ended before a run could be identified.
    private struct Rejection: Encodable {
        let schemaVersion = 1
        let status = PhysicalDesignResult.Status.blocked
        let publication = PhysicalDesignResult.Publication.none
        let refusal: Refusal
    }

    static let help = """
    usage: physical-design --request <file> --project-root <directory>

    Executes the operation of one request document and prints its result as JSON.
    Revisions and run outcomes are stored in <directory>/.physical-design.

      --request <file>            the request document
      --project-root <directory>  the directory that contains every input file
      --help                      print this text

    exit status: 0 completed, 1 blocked, 2 failed, 3 cancelled
    """

    public init() {}

    /// Executes the command that `arguments` describe.
    public func run(_ arguments: [String]) async -> Outcome {
        do {
            if arguments == ["--help"] { return Outcome(output: Data((Self.help + "\n").utf8), exitCode: 0) }
            let options = try Self.options(arguments)
            let document: Data
            do {
                document = try Data(contentsOf: URL(filePath: options.request))
            } catch {
                throw Refusal.input("unreadable_request", field: "--request", "\(options.request) cannot be read.",
                                    correction: "Supply an existing request document.")
            }
            let request = try PhysicalDesignEngine.request(from: document)
            let root = URL(filePath: options.root, directoryHint: .isDirectory)
            let store = RevisionStore(root: root.appending(path: ".physical-design"))
            let result = await PhysicalDesignEngine(projectRoot: root, store: store).execute(request)
            let code: Int32 = switch result.status {
            case .completed: 0
            case .blocked: 1
            case .failed: 2
            case .cancelled: 3
            }
            return Outcome(output: try PhysicalDesignEngine.data(of: result) + Data("\n".utf8), exitCode: code)
        } catch let refusal as Refusal {
            return Self.rejection(refusal)
        } catch {
            return Outcome(output: Data("{\"status\":\"failed\",\"publication\":\"unknown\"}\n".utf8), exitCode: 2)
        }
    }

    private static func rejection(_ refusal: Refusal) -> Outcome {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return Outcome(output: try encoder.encode(Rejection(refusal: refusal)) + Data("\n".utf8), exitCode: 1)
        } catch {
            return Outcome(output: Data("{\"status\":\"failed\",\"publication\":\"none\"}\n".utf8), exitCode: 2)
        }
    }

    private static func options(_ arguments: [String]) throws -> (request: String, root: String) {
        var values: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let option = arguments[index]
            guard option == "--request" || option == "--project-root" else {
                throw Refusal.input("unknown_option", field: option, "The command has no option \(option).",
                                    correction: "Use --request, --project-root or --help.")
            }
            guard index + 1 < arguments.count, values.updateValue(arguments[index + 1], forKey: option) == nil else {
                throw Refusal.input("option_value", field: option, "The option has no value or appears twice.",
                                    correction: "Supply the option once with one value.")
            }
            index += 2
        }
        guard let request = values["--request"], let root = values["--project-root"] else {
            throw Refusal.input("missing_option", field: values["--request"] == nil ? "--request" : "--project-root",
                                "The option is missing.", correction: "Supply --request and --project-root.")
        }
        return (request, root)
    }
}
