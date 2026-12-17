import Foundation

public struct LogFollower: Sendable {
    private var inode: UInt64?
    private var offset: UInt64
    private var pendingFragment = ""

    public init(url: URL, initialOffset: UInt64) {
        self.offset = initialOffset
        self.inode = Self.readInode(at: url)
    }

    public mutating func pollNewLines(at url: URL) -> [String] {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return []
        }
        let currentInode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        var emitted: [String] = []

        let rotated = (inode != nil && currentInode != nil && inode != currentInode) || fileSize < offset
        if rotated {
            if !pendingFragment.isEmpty {
                emitted.append(pendingFragment)
                pendingFragment = ""
            }
            offset = 0
        }
        inode = currentInode

        guard fileSize > offset, let handle = try? FileHandle(forReadingFrom: url) else {
            return emitted
        }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        let data = handle.readDataToEndOfFile()
        offset += UInt64(data.count)
        guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else {
            return emitted
        }

        let combined = pendingFragment + chunk
        let endsWithNewline = combined.hasSuffix("\n") || combined.hasSuffix("\r\n")
        var parts = combined.components(separatedBy: .newlines)
        if !endsWithNewline {
            pendingFragment = parts.removeLast()
        } else {
            pendingFragment = ""
            if parts.last?.isEmpty == true {
                parts.removeLast()
            }
        }
        emitted.append(contentsOf: parts.filter { !$0.isEmpty })
        return emitted
    }

    private static func readInode(at url: URL) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}
