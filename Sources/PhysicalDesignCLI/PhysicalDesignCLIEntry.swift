import Foundation
import PhysicalDesignCLISupport

@main
struct PhysicalDesignCLIEntry {
    static func main() async throws {
        let outcome = await PhysicalDesignCommand().run(Array(CommandLine.arguments.dropFirst()))
        try FileHandle.standardOutput.write(contentsOf: outcome.output)
        exit(outcome.exitCode)
    }
}
