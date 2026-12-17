import Foundation

public struct LogFollower: Sendable {
    private var inode: UInt64?
    private var offset: UInt64
    private var pendingBytes = Data()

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
            if !pendingBytes.isEmpty {
                let flushed = decodeLine(pendingBytes)
                if !flushed.isEmpty { emitted.append(flushed) }
                pendingBytes.removeAll(keepingCapacity: false)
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
        guard !data.isEmpty else { return emitted }
        offset += UInt64(data.count)
        pendingBytes.append(data)

        var startIdx = pendingBytes.startIndex
        while let nlIdx = pendingBytes[startIdx...].firstIndex(of: 0x0A) {
            var lineSlice = pendingBytes[startIdx..<nlIdx]
            if lineSlice.last == 0x0D {
                lineSlice = lineSlice.dropLast()
            }
            let line = decodeLine(Data(lineSlice))
            if !line.isEmpty {
                emitted.append(line)
            }
            startIdx = pendingBytes.index(after: nlIdx)
        }
        if startIdx > pendingBytes.startIndex {
            pendingBytes = Data(pendingBytes[startIdx...])
        }
        return emitted
    }

    private func decodeLine(_ raw: Data) -> String {
        if let valid = String(bytes: raw, encoding: .utf8) {
            return valid
        }
        return String(bytes: raw.map { $0 < 0x80 ? $0 : 0x3F }, encoding: .ascii) ?? ""
    }

    private static func readInode(at url: URL) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
    }
}
