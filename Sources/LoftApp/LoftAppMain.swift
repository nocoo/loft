import AppKit
import Darwin
import Foundation
import LoftCore

@main
struct LoftAppEntry {
    static func main() {
        if shouldRunCLI() {
            unsetenv("LOFT_CLI_DISPATCH")
            runCLIMode()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    private static func shouldRunCLI() -> Bool {
        if let flag = getenv("LOFT_CLI_DISPATCH"), String(cString: flag) == "1" {
            return true
        }
        let invoked = CommandLine.arguments.first.map(PathString.lastComponent) ?? ""
        return invoked == "loft"
    }

    private static func runCLIMode() -> Never {
        let args = Array(CommandLine.arguments.dropFirst())
        Task.detached(priority: .userInitiated) {
            let result = await CLIApplication.run(arguments: args)
            if !result.stdout.isEmpty {
                FileHandle.standardOutput.write(Data(result.stdout.utf8))
            }
            if !result.stderr.isEmpty {
                FileHandle.standardError.write(Data(result.stderr.utf8))
            }
            Darwin.exit(result.exitCode)
        }
        dispatchMain()
    }
}
