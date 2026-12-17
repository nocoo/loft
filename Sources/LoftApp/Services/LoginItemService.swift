import AppKit
import Foundation
import LoftCore
import ServiceManagement

enum LoginRegistrationStatus: String {
    case enabled = "Enabled"
    case requiresApproval = "Requires Approval in System Settings"
    case notRegistered = "Disabled"
    case unsupportedInDevBuild = "Available only in Loft.app bundle"
}

@MainActor
final class LoginItemService {
    static let shared = LoginItemService()

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func currentStatus() -> LoginRegistrationStatus {
        guard isAppBundle else { return .unsupportedInDevBuild }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        default: return .notRegistered
        }
    }

    func apply(enabled: Bool) -> String? {
        guard isAppBundle else { return "Install Loft.app to /Applications to toggle launch at login." }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func openSystemLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func installedCLISymlinkTarget() -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let link = "\(dir)/loft"
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: link) {
                return "\(link) -> \(dest)"
            }
        }
        return nil
    }

    static func installCLISymlink() -> Result<String, LoftError> {
        let embeddedCLI = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/loft").path
        guard FileManager.default.isExecutableFile(atPath: embeddedCLI) else {
            return .failure(LoftError(code: .notFound, message: "Bundled loft CLI not found at '\(embeddedCLI)'."))
        }
        let targetDir = FileManager.default.fileExists(atPath: "/opt/homebrew/bin")
            ? "/opt/homebrew/bin"
            : "/usr/local/bin"
        let linkPath = "\(targetDir)/loft"
        do {
            try? FileManager.default.removeItem(atPath: linkPath)
            try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: embeddedCLI)
            return .success(linkPath)
        } catch {
            return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
        }
    }
}
