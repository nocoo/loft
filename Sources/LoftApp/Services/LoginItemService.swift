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
    case inspectionFailed(path: String, error: String)

    var summaryText: String {
        switch self {
        case let .missing(dir):
            return "Not installed (will link \(dir)/loft)"
        case let .loftOwned(path, dest):
            return "\(path) -> \(dest)"
        case let .foreignSymlink(path, dest):
            return "Conflict: external symlink \(path) -> \(dest)"
        case let .conflictFile(path):
            return "Conflict: regular file exists at \(path)"
        case let .conflictDirectory(path):
            return "Conflict: directory exists at \(path)"
        case let .inspectionFailed(path, error):
            return "Unable to inspect \(path): \(error)"
        }
    }

    var canInstallSafely: Bool {
        switch self {
        case .missing, .loftOwned: return true
        case .foreignSymlink, .conflictFile, .conflictDirectory, .inspectionFailed: return false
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
        let embeddedCLI = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/loft").path
        return inspectCLISymlinkState(
            directories: ["/opt/homebrew/bin", "/usr/local/bin"],
            expectedDestination: embeddedCLI
        )
    }

    static func inspectCLISymlinkState(
        directories: [String],
        expectedDestination: String
    ) -> CLISymlinkState {
        for dir in directories {
            let link = "\(dir)/loft"
            if let state = inspectLinkPath(link, expectedDestination: expectedDestination) {
                return state
            }
        }
        let targetDir = directories.first { FileManager.default.fileExists(atPath: $0) } ?? directories[0]
        return .missing(targetDir: targetDir)
    }

    static func installCLISymlink(
        directories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
        expectedDestination: String? = nil
    ) -> Result<String, LoftError> {
        let embeddedCLI = expectedDestination
            ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/loft").path
        guard FileManager.default.isExecutableFile(atPath: embeddedCLI) else {
            return .failure(LoftError(code: .notFound, message: "Bundled loft CLI not found at '\(embeddedCLI)'."))
        }
        let current = inspectCLISymlinkState(directories: directories, expectedDestination: embeddedCLI)
        switch current {
        case let .missing(dir):
            let linkPath = "\(dir)/loft"
            do {
                try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: embeddedCLI)
                return .success(linkPath)
            } catch {
                return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
            }
        case let .loftOwned(path, dest):
            if canonicalPath(dest) == canonicalPath(embeddedCLI) { return .success(path) }
            return replaceOwnedSymlink(at: path, destination: embeddedCLI)
        case .foreignSymlink, .conflictFile, .conflictDirectory, .inspectionFailed:
            return .failure(LoftError(
                code: .runtimeError,
                message: "\(current.summaryText). Remove or move it manually before linking Loft."
            ))
        }
    }

    private static func replaceOwnedSymlink(at linkPath: String, destination: String) -> Result<String, LoftError> {
        var st = stat()
        guard lstat(linkPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else {
            return .failure(LoftError(code: .runtimeError, message: "Target changed before symlink replacement."))
        }
        let tempPath = "\(linkPath).tmp.\(UUID().uuidString.prefix(8))"
        do {
            try FileManager.default.createSymbolicLink(atPath: tempPath, withDestinationPath: destination)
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

    private static func inspectLinkPath(_ path: String, expectedDestination: String) -> CLISymlinkState? {
        var st = stat()
        if lstat(path, &st) != 0 {
            if errno == ENOENT { return nil }
            let msg = String(cString: strerror(errno))
            return .inspectionFailed(path: path, error: msg)
        }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                return .inspectionFailed(path: path, error: "Could not resolve symlink target.")
            }
            if canonicalPath(dest) == canonicalPath(expectedDestination) {
                return .loftOwned(path: path, destination: dest)
            }
            return .foreignSymlink(path: path, destination: dest)
        }
        if mode == S_IFDIR {
            return .conflictDirectory(path: path)
        }
        return .conflictFile(path: path)
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
