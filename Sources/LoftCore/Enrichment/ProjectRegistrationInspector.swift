import Foundation

public struct ProjectScriptOption: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let command: [String]
    public let detectedPort: Int?

    public init(name: String, command: [String], detectedPort: Int? = nil) {
        self.name = name
        self.command = command
        self.detectedPort = detectedPort
    }
}

public struct ProjectRegistrationPreview: Sendable, Equatable {
    public let rootPath: String
    public let suggestedID: String
    public let suggestedName: String
    public let suggestedCommand: [String]
    public let suggestedPorts: [Int]
    public let scriptOptions: [ProjectScriptOption]
    public let githubRepo: GitHubRepoSlug?
    public let localLogo: LogoDescriptor

    public init(
        rootPath: String,
        suggestedID: String,
        suggestedName: String,
        suggestedCommand: [String],
        suggestedPorts: [Int],
        scriptOptions: [ProjectScriptOption],
        githubRepo: GitHubRepoSlug?,
        localLogo: LogoDescriptor
    ) {
        self.rootPath = rootPath
        self.suggestedID = suggestedID
        self.suggestedName = suggestedName
        self.suggestedCommand = suggestedCommand
        self.suggestedPorts = suggestedPorts
        self.scriptOptions = scriptOptions
        self.githubRepo = githubRepo
        self.localLogo = localLogo
    }
}

public enum ProjectRegistrationInspector {
    private static let preferredScripts = ["start", "dev", "serve", "preview"]

    public static func inspect(
        directory: String,
        caddyRoutes: [CaddyRoute] = [],
        projectRoots: [String] = [],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ProjectRegistrationPreview {
        let canonical = ServiceMatcher.canonicalPath(directory)
        let project = ProjectEnricher.enrich(
            cwd: canonical,
            projectRoots: projectRoots,
            homeDirectory: homeDirectory
        )
        let rootPath = project?.rootPath ?? canonical
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        let folderName = rootURL.lastPathComponent
        let displayName = project?.displayName ?? folderName
        let slug = sanitizeSlug(folderName.isEmpty ? displayName : folderName)
        let githubRepo = GitRemoteParser.parseGitHubOrigin(at: rootPath)
        let scriptOptions = detectPackageScripts(at: rootURL)
        let suggestedCommand = chooseDefaultCommand(at: rootURL, scriptOptions: scriptOptions)
        let ports = detectPorts(
            at: rootURL,
            slug: slug,
            selectedScript: scriptOptions.first { $0.command == suggestedCommand },
            caddyRoutes: caddyRoutes
        )
        let logo = LogoEnricher.resolve(
            customLogoPath: nil,
            projectRoot: rootPath,
            appBundlePath: nil,
            commandLine: suggestedCommand.joined(separator: " ")
        )
        return ProjectRegistrationPreview(
            rootPath: rootPath,
            suggestedID: slug,
            suggestedName: displayName,
            suggestedCommand: suggestedCommand,
            suggestedPorts: ports,
            scriptOptions: scriptOptions,
            githubRepo: githubRepo,
            localLogo: logo
        )
    }

    public static func sanitizeSlug(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var out = ""
        var prevHyphen = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                prevHyphen = false
            } else if !prevHyphen && !out.isEmpty {
                out.append("-")
                prevHyphen = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return ServiceStore.isValidServiceID(out) ? out : "service"
    }

    private static func detectPackageScripts(at rootURL: URL) -> [ProjectScriptOption] {
        let pkgURL = rootURL.appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: pkgURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = json["scripts"] as? [String: String],
              !scripts.isEmpty else {
            return []
        }
        let runner = detectJSRunner(at: rootURL)
        let orderedKeys = preferredScripts.filter { scripts[$0] != nil }
            + scripts.keys.filter { !preferredScripts.contains($0) }.sorted()
        return orderedKeys.compactMap { name in
            guard let body = scripts[name] else { return nil }
            return ProjectScriptOption(
                name: name,
                command: runner + [name],
                detectedPort: extractPortFromText(body)
            )
        }
    }

    private static func detectJSRunner(at rootURL: URL) -> [String] {
        let fm = FileManager.default
        if fm.fileExists(atPath: rootURL.appendingPathComponent("bun.lock").path)
            || fm.fileExists(atPath: rootURL.appendingPathComponent("bun.lockb").path) {
            return ["bun", "run"]
        }
        if fm.fileExists(atPath: rootURL.appendingPathComponent("pnpm-lock.yaml").path) {
            return ["pnpm", "run"]
        }
        if fm.fileExists(atPath: rootURL.appendingPathComponent("yarn.lock").path) {
            return ["yarn"]
        }
        return ["npm", "run"]
    }

    private static func chooseDefaultCommand(at rootURL: URL, scriptOptions: [ProjectScriptOption]) -> [String] {
        if let first = scriptOptions.first { return first.command }
        let fm = FileManager.default
        if fm.fileExists(atPath: rootURL.appendingPathComponent("Package.swift").path) {
            return ["swift", "run"]
        }
        if fm.fileExists(atPath: rootURL.appendingPathComponent("go.mod").path) {
            return ["go", "run", "."]
        }
        if fm.fileExists(atPath: rootURL.appendingPathComponent("Cargo.toml").path) {
            return ["cargo", "run"]
        }
        if fm.fileExists(atPath: rootURL.appendingPathComponent("pyproject.toml").path) {
            return ["uv", "run", "python", "-m", "app"]
        }
        return ["bun", "run", "start"]
    }

    private static func detectPorts(
        at rootURL: URL,
        slug: String,
        selectedScript: ProjectScriptOption?,
        caddyRoutes: [CaddyRoute]
    ) -> [Int] {
        var found: [Int] = []
        if let port = selectedScript?.detectedPort {
            found.append(port)
        }
        for envFile in [".env.local", ".env"] {
            let envURL = rootURL.appendingPathComponent(envFile)
            if let text = try? String(contentsOf: envURL, encoding: .utf8),
               let port = extractPortFromEnv(text),
               !found.contains(port) {
                found.append(port)
            }
        }
        for route in caddyRoutes where route.scope == .local {
            guard let port = route.upstreamPort else { continue }
            let hostPrefix = route.host.split(separator: ".").first.map { String($0).lowercased() } ?? ""
            let matchesSlug = hostPrefix == slug || hostPrefix == slug.replacingOccurrences(of: "-", with: "")
            if matchesSlug, !found.contains(port) {
                found.append(port)
            }
        }
        return found
    }

    private static func extractPortFromEnv(_ text: String) -> Int? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#") else { continue }
            if line.hasPrefix("PORT="),
               let port = Int(line.dropFirst("PORT=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))),
               (1...65535).contains(port) {
                return port
            }
        }
        return nil
    }

    static func extractPortFromText(_ text: String) -> Int? {
        let tokens = text.split { $0.isWhitespace || $0 == "=" }
        for idx in tokens.indices {
            let tok = tokens[idx].lowercased()
            if tok == "--port" || tok == "-p" || tok == "port" {
                let nextIdx = tokens.index(after: idx)
                if nextIdx < tokens.endIndex,
                   let port = Int(tokens[nextIdx]),
                   (1...65535).contains(port) {
                    return port
                }
            }
        }
        return nil
    }
}
