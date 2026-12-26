import Foundation

public struct ProjectScriptOption: Sendable, Codable, Equatable, Identifiable {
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
    public let gitRootPath: String?
    public let suggestedID: String
    public let suggestedName: String
    public let suggestedCommand: [String]
    public let suggestedPorts: [Int]
    public let fallbackPorts: [Int]
    public let scriptOptions: [ProjectScriptOption]
    public let githubRepo: GitHubRepoSlug?
    public let localLogo: LogoDescriptor

    public init(
        rootPath: String,
        gitRootPath: String? = nil,
        suggestedID: String,
        suggestedName: String,
        suggestedCommand: [String],
        suggestedPorts: [Int],
        fallbackPorts: [Int] = [],
        scriptOptions: [ProjectScriptOption],
        githubRepo: GitHubRepoSlug?,
        localLogo: LogoDescriptor
    ) {
        self.rootPath = rootPath
        self.gitRootPath = gitRootPath
        self.suggestedID = suggestedID
        self.suggestedName = suggestedName
        self.suggestedCommand = suggestedCommand
        self.suggestedPorts = suggestedPorts
        self.fallbackPorts = fallbackPorts
        self.scriptOptions = scriptOptions
        self.githubRepo = githubRepo
        self.localLogo = localLogo
    }
}

public enum ProjectRegistrationInspector {
    private static let trustedLaunchScripts = ["start", "dev", "serve", "preview"]

    public static func inspect(
        directory: String,
        caddyRoutes: [CaddyRoute] = [],
        projectRoots: [String] = [],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> ProjectRegistrationPreview {
        inspect(
            directory: directory,
            caddyRoutes: caddyRoutes,
            expandedProjectRoots: ProjectEnricher.expandProjectRoots(projectRoots, homeDirectory: homeDirectory),
            homeDirectory: homeDirectory
        )
    }

    static func inspect(
        directory: String,
        caddyRoutes: [CaddyRoute],
        expandedProjectRoots: [String],
        homeDirectory: String
    ) -> ProjectRegistrationPreview {
        let executionPath = ServiceMatcher.canonicalPath(directory)
        let executionURL = URL(fileURLWithPath: executionPath, isDirectory: true)
        let enriched = ProjectEnricher.enrichWithManifest(
            cwd: executionPath,
            expandedProjectRoots: expandedProjectRoots,
            homeDirectory: homeDirectory
        )
        let enclosingProject = enriched?.project
        let gitRootPath = enclosingProject?.rootPath
        let folderName = executionURL.lastPathComponent
        let manifest: (name: String?, scripts: [String: String]) = if let enriched, gitRootPath == executionPath {
            (enriched.manifestName, enriched.scripts)
        } else {
            ProjectEnricher.readPackageManifest(atPath: executionPath)
        }
        let fallbackName = folderName.isEmpty ? (enclosingProject?.displayName ?? "service") : folderName
        let displayName = manifest.name ?? fallbackName
        let slug = sanitizeSlug(folderName.isEmpty ? displayName : folderName)
        let githubRepo = GitRemoteParser.parseGitHubOrigin(at: executionPath)
            ?? (gitRootPath != executionPath ? gitRootPath.flatMap { GitRemoteParser.parseGitHubOrigin(at: $0) } : nil)
        let scriptOptions = buildScriptOptions(at: executionURL, scripts: manifest.scripts)
        let suggestedCommand = chooseDefaultCommand(at: executionURL, scriptOptions: scriptOptions)
        let selectedScript = scriptOptions.first { $0.command == suggestedCommand }
        let fallbackPorts = detectBasePorts(at: executionURL, slug: slug, caddyRoutes: caddyRoutes)
        let suggestedPorts = selectedScript?.detectedPort.map { [$0] } ?? fallbackPorts
        let localLogo = resolveLocalLogo(
            executionPath: executionPath,
            gitRootPath: gitRootPath,
            commandLine: suggestedCommand.joined(separator: " ")
        )
        return ProjectRegistrationPreview(
            rootPath: executionPath,
            gitRootPath: gitRootPath,
            suggestedID: slug,
            suggestedName: displayName,
            suggestedCommand: suggestedCommand,
            suggestedPorts: suggestedPorts,
            fallbackPorts: fallbackPorts,
            scriptOptions: scriptOptions,
            githubRepo: githubRepo,
            localLogo: localLogo
        )
    }

    public static func sanitizeSlug(_ raw: String, maxLength: Int = 64) -> String {
        let limit = max(1, min(64, maxLength))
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
            if out.count >= limit { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return ServiceStore.isValidServiceID(out) ? out : "service"
    }

    private static func resolveLocalLogo(
        executionPath: String,
        gitRootPath: String?,
        commandLine: String
    ) -> LogoDescriptor {
        let local = LogoEnricher.resolve(
            customLogoPath: nil,
            projectRoot: executionPath,
            appBundlePath: nil,
            commandLine: commandLine
        )
        if case .projectAsset = local {
            return local
        }
        if let gitRootPath, gitRootPath != executionPath {
            let parent = LogoEnricher.resolve(
                customLogoPath: nil,
                projectRoot: gitRootPath,
                appBundlePath: nil,
                commandLine: commandLine
            )
            if case .projectAsset = parent {
                return parent
            }
        }
        return local
    }

    private static func buildScriptOptions(
        at rootURL: URL,
        scripts: [String: String]
    ) -> [ProjectScriptOption] {
        guard !scripts.isEmpty else { return [] }
        let runner = detectJSRunner(at: rootURL)
        let orderedKeys = trustedLaunchScripts.filter { scripts[$0] != nil }
            + scripts.keys.filter { !trustedLaunchScripts.contains($0) }.sorted()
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
        if let trusted = scriptOptions.first(where: { trustedLaunchScripts.contains($0.name) }) {
            return trusted.command
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: rootURL.appendingPathComponent("package.json").path) {
            return detectJSRunner(at: rootURL) + ["start"]
        }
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

    private static func detectBasePorts(
        at rootURL: URL,
        slug: String,
        caddyRoutes: [CaddyRoute]
    ) -> [Int] {
        for envFile in [".env.local", ".env"] {
            let envURL = rootURL.appendingPathComponent(envFile)
            if let text = try? String(contentsOf: envURL, encoding: .utf8),
               let port = extractPortFromEnv(text) {
                return [port]
            }
        }
        var caddyPorts: [Int] = []
        for route in caddyRoutes where route.scope == .local {
            guard let port = route.upstreamPort else { continue }
            let hostPrefix = route.host.split(separator: ".").first.map { String($0).lowercased() } ?? ""
            let matchesSlug = hostPrefix == slug || hostPrefix == slug.replacingOccurrences(of: "-", with: "")
            if matchesSlug, !caddyPorts.contains(port) {
                caddyPorts.append(port)
            }
        }
        return caddyPorts.sorted()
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
