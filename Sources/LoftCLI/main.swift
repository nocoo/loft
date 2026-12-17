import Darwin
import Foundation
import LoftCore

@main
enum LoftCLIMain {
    static func main() async {
        let result = await CLIApplication.run(arguments: Array(CommandLine.arguments.dropFirst()))
        if !result.stdout.isEmpty {
            FileHandle.standardOutput.write(Data(result.stdout.utf8))
        }
        if !result.stderr.isEmpty {
            FileHandle.standardError.write(Data(result.stderr.utf8))
        }
        Darwin.exit(result.exitCode)
    }
}
