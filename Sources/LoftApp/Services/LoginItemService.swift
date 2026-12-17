import AppKit
import Darwin
import Foundation
import LoftCore
import ServiceManagement

enum LoginRegistrationStatus: String {
    case enabled = "Enabled"
    case requiresApproval = "Requires Approval in System Settings"
    case notRegistered = "Disabled"
    case unsupportedInDevBuild = "Available only in Loft.app bundle"
}

enum CLISymlinkState: Equatable {
    case missing(targetDir: String)
    case loftOwned(path: String, destination: String)
    case foreignSymlink(path: String, destination: String)
    case conflictFile(path: String)
    case conflictDirectory(path: String)

    var summaryText: String {
        switch self {
        case let .missing(dir):
            return "Not installed (will link \(dir)/loft)"
        case let .loftOwned(path, dest):
            return "\(path) -> \(dest)"
        case let .foreignSymlink(path, dest):
            return "Conflict: foreign symlink \(path) -> \(dest)"
        case let .conflictFile(path):
            return "Conflict: regular file exists at \(path)"
        case let .conflictDirectory(path):
            return "Conflict: directory exists at \(path)"
        }
    }

    var canInstallSafely: Bool {
        switch self {
        case .missing, .loftOwned: return true
        case .foreignSymlink, .conflictFile, .conflictDirectory: return false
        }
    }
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

    func apply(enabled: Bool) -> Result<LoginRegistrationStatus, LoftError> {
        guard isAppBundle else {
            return .failure(LoftError(
                code: .runtimeError,
                message: "Install Loft.app to /Applications to toggle launch at login."
            ))
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(currentStatus())
        } catch {
            return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
        }
    }

    func openSystemLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    static func installedCLISymlinkState() -> CLISymlinkState {
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin"]
        for dir in candidates {
            let link = "\(dir)/loft"
            if let state = inspectLinkPath(link) {
                return state
            }
        }
        let targetDir = FileManager.default.fileExists(atPath: "/opt/homebrew/bin")
            ? "/opt/homebrew/bin"
            : "/usr/local/bin"
        return .missing(targetDir: targetDir)
    }

    static func installCLISymlink() -> Result<String, LoftError> {
        let embeddedCLI = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/loft").path
        guard FileManager.default.isExecutableFile(atPath: embeddedCLI) else {
            return .failure(LoftError(code: .notFound, message: "Bundled loft CLI not found at '\(embeddedCLI)'."))
        }
        let current = installedCLISymlinkState()
        let linkPath: String
        switch current {
        case let .missing(dir):
            linkPath = "\(dir)/loft"
        case let .loftOwned(path, dest):
            if dest == embeddedCLI { return .success(path) }
            linkPath = path
        case .foreignSymlink, .conflictFile, .conflictDirectory:
            return .failure(LoftError(
                code: .runtimeError,
                message: "\(current.summaryText). Remove or move it manually before linking Loft."
            ))
        }

        let tempPath = "\(linkPath).tmp.\(UUID().uuidString.prefix(8))"
        do {
            try FileManager.default.createSymbolicLink(atPath: tempPath, withDestinationPath: embeddedCLI)
            if Darwin.rename(tempPath, linkPath) != 0 {
                let err = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
                try? FileManager.default.removeItem(atPath: tempPath)
                return .failure(LoftError(code: .runtimeError, message: err.localizedDescription))
            }
            return .success(linkPath)
        } catch {
            try? FileManager.default.removeItem(atPath: tempPath)
            return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
        }
    }

    private static func inspectLinkPath(_ path: String) -> CLISymlinkState? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType else {
            return nil
        }
        if type == .typeSymbolicLink {
            let dest = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
            if isLoftOwnedDestination(dest) {
                return .loftOwned(path: path, destination: dest)
            }
            return .foreignSymlink(path: path, destination: dest)
        }
        if type == .typeDirectory {
            return .conflictDirectory(path: path)
        }
        return .conflictFile(path: path)
    }

    private static func isLoftOwnedDestination(_ dest: String) -> Bool {
        let embeddedCLI = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/loft").path
        return dest == embeddedCLI || dest.contains("Loft.app/Contents/MacOS/loft")
    }
}
