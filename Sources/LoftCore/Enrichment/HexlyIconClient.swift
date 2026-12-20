import Foundation

public struct GitHubRepoSlug: Sendable, Equatable, Hashable {
    public let owner: String
    public let repo: String

    public var fullName: String { "\(owner)/\(repo)" }

    public init(owner: String, repo: String) {
        self.owner = owner.lowercased()
        self.repo = repo.lowercased()
    }

    public static func parse(_ raw: String) -> GitHubRepoSlug? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pairText: String
        if trimmed.hasPrefix("git@github.com:") {
            pairText = String(trimmed.dropFirst("git@github.com:".count))
        } else if let range = trimmed.range(of: "github.com/") {
            pairText = String(trimmed[range.upperBound...])
        } else if !trimmed.contains("://") && !trimmed.contains("@") {
            pairText = trimmed
        } else {
            return nil
        }

        let cleaned = pairText
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .replacingOccurrences(of: ".git", with: "", options: [.anchored, .backwards])
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0]).lowercased()
        let repo = String(parts[1]).lowercased()
        guard isValidOwner(owner), isValidRepo(repo) else { return nil }
        return GitHubRepoSlug(owner: owner, repo: repo)
    }

    private static func isValidOwner(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 39 else { return false }
        let bytes = Array(value.utf8)
        guard let first = bytes.first, let last = bytes.last, isAlphaNum(first), isAlphaNum(last) else {
            return false
        }
        return bytes.allSatisfy { isAlphaNum($0) || $0 == 45 }
    }

    private static func isValidRepo(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100 else { return false }
        let bytes = Array(value.utf8)
        guard let first = bytes.first, isAlphaNum(first) || first == 95 || first == 45 else { return false }
        return bytes.allSatisfy { isAlphaNum($0) || $0 == 95 || $0 == 45 || $0 == 46 }
    }

    private static func isAlphaNum(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 122)
    }
}

public enum GitRemoteParser {
    public static func parseGitHubOrigin(at projectRoot: String) -> GitHubRepoSlug? {
        let rootURL = URL(fileURLWithPath: projectRoot, isDirectory: true)
        guard let configURL = resolveGitConfigURL(at: rootURL),
              let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return nil
        }
        var inOrigin = false
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                inOrigin = line.lowercased() == "[remote \"origin\"]"
                continue
            }
            guard inOrigin, line.lowercased().hasPrefix("url") else { continue }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let urlValue = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
            if let slug = GitHubRepoSlug.parse(urlValue) {
                return slug
            }
        }
        return nil
    }

    private static func resolveGitConfigURL(at rootURL: URL) -> URL? {
        let dotGit = rootURL.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else {
            return nil
        }
        if isDir.boolValue {
            return dotGit.appendingPathComponent("config")
        }
        guard let ptr = try? String(contentsOf: dotGit, encoding: .utf8),
              ptr.hasPrefix("gitdir:") else {
            return nil
        }
        let rel = ptr.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let gitDir = URL(fileURLWithPath: rel, relativeTo: rootURL).standardizedFileURL
        let direct = gitDir.appendingPathComponent("config")
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        let commondirFile = gitDir.appendingPathComponent("commondir")
        if let commonRel = try? String(contentsOf: commondirFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !commonRel.isEmpty {
            return URL(fileURLWithPath: commonRel, relativeTo: gitDir).appendingPathComponent("config")
        }
        return nil
    }
}

public struct HexlyProjectIdentity: Sendable, Equatable {
    public let id: String
    public let owner: String
    public let repo: String
    public let title: String
    public let website: String?
    public let smallIconURL: String
    public let largeIconURL: String

    public init(
        id: String,
        owner: String,
        repo: String,
        title: String,
        website: String? = nil,
        smallIconURL: String,
        largeIconURL: String
    ) {
        self.id = id
        self.owner = owner
        self.repo = repo
        self.title = title
        self.website = website
        self.smallIconURL = smallIconURL
        self.largeIconURL = largeIconURL
    }
}

public struct HexlyIconFetchResult: Sendable, Equatable {
    public let identity: HexlyProjectIdentity
    public let localIconPath: String

    public init(identity: HexlyProjectIdentity, localIconPath: String) {
        self.identity = identity
        self.localIconPath = localIconPath
    }
}

public protocol HexlyHTTPTransport: Sendable {
    func fetch(url: URL, timeoutSec: TimeInterval) async throws -> (Data, Int)
}

public struct URLSessionHexlyTransport: HexlyHTTPTransport {
    private static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: cfg)
    }()

    public init() {}

    public func fetch(url: URL, timeoutSec: TimeInterval) async throws -> (Data, Int) {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSec
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (data, response) = try await Self.sharedSession.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

public protocol HexlyIconFetching: Sendable {
    func fetchIdentity(owner: String, repo: String) async -> Result<HexlyProjectIdentity, LoftError>
    func fetchAndCacheIcon(
        owner: String,
        repo: String,
        targetSlug: String,
        iconsDir: URL
    ) async -> Result<HexlyIconFetchResult, LoftError>
}

public struct HexlyIconClient: HexlyIconFetching {
    public static let defaultBaseOrigin = "https://hexly.ai"
    private static let allowedIconHosts: Set<String> = ["hexly.ai", "h.no.mt"]
    private static let maxIconBytes = 2_097_152

    private let transport: any HexlyHTTPTransport
    private let baseOrigin: String
    private let timeoutSec: TimeInterval

    public init(
        transport: any HexlyHTTPTransport = URLSessionHexlyTransport(),
        baseOrigin: String = HexlyIconClient.defaultBaseOrigin,
        timeoutSec: TimeInterval = 5.0
    ) {
        self.transport = transport
        self.baseOrigin = baseOrigin.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.timeoutSec = timeoutSec
    }

    public func fetchIdentity(owner: String, repo: String) async -> Result<HexlyProjectIdentity, LoftError> {
        guard let slug = GitHubRepoSlug.parse("\(owner)/\(repo)") else {
            return .failure(LoftError(code: .invalidArgs, message: "Invalid GitHub owner/repo '\(owner)/\(repo)'."))
        }
        guard let url = URL(string: "\(baseOrigin)/api/projects/\(slug.owner)/\(slug.repo)") else {
            return .failure(LoftError(code: .invalidArgs, message: "Invalid hexly.ai project API URL."))
        }
        do {
            let (data, status) = try await transport.fetch(url: url, timeoutSec: timeoutSec)
            if status == 404 {
                let msg = "Project '\(slug.fullName)' not found on hexly.ai."
                return .failure(LoftError(code: .notFound, message: msg))
            }
            guard (200...299).contains(status) else {
                return .failure(LoftError(code: .runtimeError, message: "hexly.ai API returned HTTP \(status)."))
            }
            let payload = try JSONDecoder().decode(HexlyProjectAPIResponse.self, from: data)
            let identity = HexlyProjectIdentity(
                id: payload.id,
                owner: payload.owner,
                repo: payload.repo,
                title: payload.title,
                website: payload.website,
                smallIconURL: payload.icons.small,
                largeIconURL: payload.icons.large
            )
            return .success(identity)
        } catch let err as LoftError {
            return .failure(err)
        } catch {
            let msg = "hexly.ai request failed: \(error.localizedDescription)"
            return .failure(LoftError(code: .runtimeError, message: msg))
        }
    }

    public func fetchAndCacheIcon(
        owner: String,
        repo: String,
        targetSlug: String,
        iconsDir: URL
    ) async -> Result<HexlyIconFetchResult, LoftError> {
        let identityResult = await fetchIdentity(owner: owner, repo: repo)
        guard case let .success(identity) = identityResult else {
            if case let .failure(err) = identityResult { return .failure(err) }
            return .failure(LoftError(code: .runtimeError, message: "Failed to fetch hexly.ai identity."))
        }
        let chosen = identity.smallIconURL.isEmpty ? identity.largeIconURL : identity.smallIconURL
        guard let iconURL = URL(string: chosen),
              iconURL.scheme?.lowercased() == "https",
              let host = iconURL.host?.lowercased(),
              Self.allowedIconHosts.contains(host) else {
            return .failure(LoftError(code: .runtimeError, message: "Untrusted or missing hexly.ai icon URL."))
        }
        do {
            let (data, status) = try await transport.fetch(url: iconURL, timeoutSec: timeoutSec)
            guard (200...299).contains(status) else {
                return .failure(LoftError(code: .runtimeError, message: "Icon download returned HTTP \(status)."))
            }
            guard !data.isEmpty, data.count <= Self.maxIconBytes else {
                let msg = "Downloaded icon exceeds 2 MB limit or is empty."
                return .failure(LoftError(code: .runtimeError, message: msg))
            }
            guard let ext = Self.detectImageExtension(data) else {
                let msg = "Downloaded icon has unsupported image format."
                return .failure(LoftError(code: .runtimeError, message: msg))
            }
            let fileURL = iconsDir.appendingPathComponent("\(ConfigPaths.sanitizeFilename(targetSlug)).\(ext)")
            try AtomicFileWriter.write(data, to: fileURL, permissions: 0o644)
            return .success(HexlyIconFetchResult(identity: identity, localIconPath: fileURL.path))
        } catch let err as LoftError {
            return .failure(err)
        } catch {
            let msg = "Icon download failed: \(error.localizedDescription)"
            return .failure(LoftError(code: .runtimeError, message: msg))
        }
    }

    static func detectImageExtension(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 4, bytes[0] == 0x69, bytes[1] == 0x63, bytes[2] == 0x6E, bytes[3] == 0x73 {
            return "icns"
        }
        return nil
    }
}

private struct HexlyProjectAPIResponse: Decodable {
    struct Icons: Decodable {
        let small: String
        let large: String
    }

    let id: String
    let owner: String
    let repo: String
    let title: String
    let website: String?
    let icons: Icons
}
