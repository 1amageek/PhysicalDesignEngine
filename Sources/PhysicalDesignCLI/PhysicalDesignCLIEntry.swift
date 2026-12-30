import Foundation
import PhysicalDesignCLISupport

@main
struct PhysicalDesignCLIEntry {
    static func main() async throws {
        TerminationSignals.hold()
        let execution = Task { await PhysicalDesignCommand().run(Array(CommandLine.arguments.dropFirst())) }
        TerminationSignals.forward { execution.cancel() }
        let outcome = await execution.value
        try FileHandle.standardOutput.write(contentsOf: outcome.output)
        exit(outcome.exitCode)
    }
}
