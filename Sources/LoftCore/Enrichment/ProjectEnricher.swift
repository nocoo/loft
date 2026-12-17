import Foundation

public enum ProjectEnricher {
    private static let manifestFiles = [
        "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "Package.swift"
    ]

    public static func enrich(
        cwd: String,
        projectRoots: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ProjectInfo? {
        let fm = FileManager.default
        let startURL = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        guard startURL.path != "/", startURL.path != homeDirectory else { return nil }

        let rootURL = findProjectRoot(from: startURL, homeDirectory: homeDirectory, fileManager: fm)
            ?? startURL
        let canonicalRoot = rootURL.resolvingSymlinksInPath().path
        let expandedRoots = projectRoots.map {
            URL(fileURLWithPath: ConfigPaths.expandTilde($0, homeDirectory: homeDirectory))
                .resolvingSymlinksInPath().path
        }
        let isOwn = expandedRoots.contains { root in
            canonicalRoot == root || canonicalRoot.hasPrefix(root.hasSuffix("/") ? root : "\(root)/")
        }

        let pkgInfo = readPackageJSON(at: rootURL)
        let displayName = pkgInfo.name ?? rootURL.lastPathComponent
        let branch = readGitBranch(at: rootURL)

        return ProjectInfo(
            rootPath: canonicalRoot,
            displayName: displayName,
            gitBranch: branch,
            availableScripts: pkgInfo.scripts,
            isOwnProject: isOwn
        )
    }

    private static func findProjectRoot(
        from startURL: URL,
        homeDirectory: String,
        fileManager: FileManager
    ) -> URL? {
        // First pass: prefer .git root so monorepo sub-packages merge cleanly
        var cursor = startURL
        var firstManifestURL: URL?
        while cursor.path != "/" && cursor.path != homeDirectory {
            let gitPath = cursor.appendingPathComponent(".git").path
            if fileManager.fileExists(atPath: gitPath) {
                return cursor
            }
            if firstManifestURL == nil {
                let hasManifest = manifestFiles.contains {
                    fileManager.fileExists(atPath: cursor.appendingPathComponent($0).path)
                }
                if hasManifest { firstManifestURL = cursor }
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return firstManifestURL
    }

    private static func readGitBranch(at rootURL: URL) -> String? {
        let dotGit = rootURL.appendingPathComponent(".git")
        var headURL = dotGit.appendingPathComponent("HEAD")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir), !isDir.boolValue,
           let ptrText = try? String(contentsOf: dotGit, encoding: .utf8),
           ptrText.hasPrefix("gitdir:") {
            let gitDir = ptrText.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            headURL = URL(fileURLWithPath: gitDir, relativeTo: rootURL).appendingPathComponent("HEAD")
        }
        guard let raw = try? String(contentsOf: headURL, encoding: .utf8) else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref: refs/heads/") {
            return String(line.dropFirst("ref: refs/heads/".count))
        }
        return line.isEmpty ? nil : String(line.prefix(8))
    }

    private static func readPackageJSON(at rootURL: URL) -> (name: String?, scripts: [String]) {
        let url = rootURL.appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, [])
        }
        let rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false) ? rawName : nil
        let scriptsDict = json["scripts"] as? [String: Any] ?? [:]
        return (name, scriptsDict.keys.sorted())
    }
}
