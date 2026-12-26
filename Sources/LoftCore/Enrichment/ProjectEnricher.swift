import Darwin
import Foundation

public enum ProjectEnricher {
    private static let manifestFiles = [
        "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "Package.swift"
    ]

    public static func expandProjectRoots(
        _ projectRoots: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [String] {
        projectRoots.map {
            URL(fileURLWithPath: ConfigPaths.expandTilde($0, homeDirectory: homeDirectory))
                .resolvingSymlinksInPath().path
        }
    }

    public static func enrich(
        cwd: String,
        projectRoots: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ProjectInfo? {
        enrich(
            cwd: cwd,
            expandedProjectRoots: expandProjectRoots(projectRoots, homeDirectory: homeDirectory),
            homeDirectory: homeDirectory
        )
    }

    struct EnrichedProjectManifest {
        let project: ProjectInfo
        let manifestName: String?
        let scripts: [String: String]
    }

    public static func enrich(
        cwd: String,
        expandedProjectRoots: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ProjectInfo? {
        enrichWithManifest(
            cwd: cwd,
            expandedProjectRoots: expandedProjectRoots,
            homeDirectory: homeDirectory
        )?.project
    }

    static func enrichWithManifest(
        cwd: String,
        expandedProjectRoots: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> EnrichedProjectManifest? {
        let startURL = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        guard startURL.path != "/", startURL.path != homeDirectory else { return nil }

        let rootURL = findProjectRoot(from: startURL, homeDirectory: homeDirectory) ?? startURL
        let canonicalRoot = rootURL.resolvingSymlinksInPath().path
        let isOwn = expandedProjectRoots.contains { root in
            canonicalRoot == root || canonicalRoot.hasPrefix(root.hasSuffix("/") ? root : "\(root)/")
        }

        let manifest = readPackageManifest(atPath: rootURL.path)
        let displayName = manifest.name ?? rootURL.lastPathComponent
        let branch = readGitBranch(atPath: rootURL.path)

        let project = ProjectInfo(
            rootPath: canonicalRoot,
            displayName: displayName,
            gitBranch: branch,
            availableScripts: manifest.scripts.keys.sorted(),
            isOwnProject: isOwn
        )
        return EnrichedProjectManifest(project: project, manifestName: manifest.name, scripts: manifest.scripts)
    }

    static func readPackageManifest(atPath rootPath: String) -> (name: String?, scripts: [String: String]) {
        let pkgPath = "\(rootPath)/package.json"
        guard access(pkgPath, R_OK) == 0,
              let data = try? Data(contentsOf: URL(fileURLWithPath: pkgPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, [:])
        }
        let rawName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (rawName?.isEmpty == false) ? rawName : nil
        let scripts = json["scripts"] as? [String: String] ?? [:]
        return (name, scripts)
    }

    private static func findProjectRoot(from startURL: URL, homeDirectory: String) -> URL? {
        // First pass: prefer .git root so monorepo sub-packages merge cleanly
        var cursor = startURL.path
        var firstManifestPath: String?
        while cursor != "/" && cursor != homeDirectory {
            if access("\(cursor)/.git", F_OK) == 0 {
                return URL(fileURLWithPath: cursor, isDirectory: true)
            }
            if firstManifestPath == nil, manifestFiles.contains(where: { access("\(cursor)/\($0)", F_OK) == 0 }) {
                firstManifestPath = cursor
            }
            let parent = (cursor as NSString).deletingLastPathComponent
            if parent == cursor || parent.isEmpty { break }
            cursor = parent
        }
        return firstManifestPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func readGitBranch(atPath rootPath: String) -> String? {
        let dotGitPath = "\(rootPath)/.git"
        var st = stat()
        guard stat(dotGitPath, &st) == 0 else { return nil }
        var headPath = "\(dotGitPath)/HEAD"
        if (st.st_mode & S_IFMT) == S_IFREG,
           let ptrText = try? String(contentsOfFile: dotGitPath, encoding: .utf8),
           ptrText.hasPrefix("gitdir:") {
            let gitDir = ptrText.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            headPath = URL(fileURLWithPath: gitDir, relativeTo: URL(fileURLWithPath: rootPath, isDirectory: true))
                .appendingPathComponent("HEAD").path
        }
        guard let raw = try? String(contentsOfFile: headPath, encoding: .utf8) else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref: refs/heads/") {
            return String(line.dropFirst("ref: refs/heads/".count))
        }
        return line.isEmpty ? nil : String(line.prefix(8))
    }
}
