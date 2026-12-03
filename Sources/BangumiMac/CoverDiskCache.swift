import CryptoKit
import Foundation

actor CoverDiskCache {
    struct Entry {
        let data: Data
        let isFresh: Bool
    }

    private struct File {
        let url: URL
        let bytes: Int
        let modified: Date
    }

    private let directory: URL
    private let byteLimit: Int
    private let maxAge: TimeInterval
    private let manager = FileManager.default
    private var totalBytes: Int?

    init(directory: URL, byteLimit: Int = 128 * 1024 * 1024, maxAge: TimeInterval = 30 * 24 * 60 * 60) {
        self.directory = directory
        self.byteLimit = byteLimit
        self.maxAge = maxAge
    }

    func entry(for origin: URL) -> Entry? {
        let file = fileURL(for: origin)
        guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              let data = try? Data(contentsOf: file) else { return nil }
        return Entry(data: data, isFresh: Date().timeIntervalSince(modified) < maxAge)
    }

    func store(_ data: Data, for origin: URL) {
        guard !data.isEmpty, data.count <= byteLimit else { return }
        let file = fileURL(for: origin)
        let previousBytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            return
        }

        if let totalBytes, totalBytes + data.count - previousBytes <= byteLimit {
            self.totalBytes = totalBytes + data.count - previousBytes
        } else {
            trim()
        }
    }

    private func fileURL(for origin: URL) -> URL {
        let digest = SHA256.hash(data: Data(origin.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("cover")
    }

    private func trim() {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let urls = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                          options: .skipsHiddenFiles) else { return }
        let files = urls.compactMap { url -> File? in
            guard url.pathExtension == "cover", let info = try? url.resourceValues(forKeys: keys),
                  info.isRegularFile == true, let bytes = info.fileSize else { return nil }
            return File(url: url, bytes: bytes, modified: info.contentModificationDate ?? .distantPast)
        }
        var bytes = files.reduce(0) { $0 + $1.bytes }
        if bytes > byteLimit {
            for file in files.sorted(by: { $0.modified < $1.modified }) {
                if (try? manager.removeItem(at: file.url)) != nil { bytes -= file.bytes }
                if bytes <= byteLimit { break }
            }
        }
        totalBytes = bytes
    }
}
