import Foundation

struct WatchEvent: Codable, Sendable {
    struct History: Codable, Sendable {
        let title: String
        let label: String
        let position: Int?
        let completed: Bool
        let mobile: Bool

        var isSupported: Bool {
            (1...160).contains(title.utf16.count) && label.utf16.count <= 80 &&
                (completed ? position == nil : (1...21605).contains(position ?? 0))
        }
    }

    let version: Int
    let site: String
    let seasonID: Int?
    let episodeID: Int?
    let videoID: String?
    let page: Int?
    let cid: Int
    let duration: Double
    let manual: Bool?
    let history: History?
    var historyApproved: Bool?

    var isSupported: Bool {
        let validVersion = version == 1 ? history == nil && historyApproved == nil :
            version == 2 && history?.isSupported == true && manual != true
        guard validVersion, site == "bilibili", cid > 0, duration.isFinite, (30...21600).contains(duration) else {
            return false
        }
        if let videoID, let page {
            return seasonID == nil && episodeID == nil && (1...10000).contains(page) &&
                videoID.range(of: #"^(?:BV[0-9A-Za-z]{10}|av[1-9][0-9]{0,15})$"#, options: .regularExpression) != nil
        }
        return videoID == nil && page == nil && (seasonID ?? 0) > 0 && (episodeID ?? 0) > 0
    }

    var bindingID: String {
        if let videoID { return "video.\(videoID)" }
        return String(seasonID ?? 0)
    }

    var historyID: String {
        videoID.map { "\($0)-\(cid)" } ?? "ep\(episodeID ?? 0)"
    }

    var sourceURL: URL? {
        if let videoID, let page { return URL(string: "https://www.bilibili.com/video/\(videoID)/?p=\(page)") }
        return episodeID.flatMap { URL(string: "https://www.bilibili.com/bangumi/play/ep\($0)") }
    }
}

struct WatchInbox: Sendable {
    let directory: URL

    init(directory: URL = URL.applicationSupportDirectory
        .appending(path: "io.github.xmmmmddd.bangumi-mac/Watch Inbox", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    func add(_ event: WatchEvent) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let name = "\(event.site)-\(event.episodeID ?? event.cid)-\(UUID().uuidString).json"
        let url = directory.appending(component: name)
        try JSONEncoder().encode(event).write(to: url, options: .atomic)
    }

    func addHistory(_ event: WatchEvent) throws -> Bool {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let file = directory.appending(component: "history-\(event.historyID).json")
        let receipt = historyReceipt(for: file)
        guard !manager.fileExists(atPath: receipt.path), !manager.fileExists(atPath: file.path) else { return false }
        let temporary = directory.appending(component: ".\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: temporary) }
        try JSONEncoder().encode(event).write(to: temporary)
        do {
            try manager.moveItem(at: temporary, to: file)
        } catch CocoaError.fileWriteFileExists {
            return false
        }
        if manager.fileExists(atPath: receipt.path) {
            try? manager.removeItem(at: file)
            return false
        }
        return true
    }

    func files() -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey], options: .skipsHiddenFiles)
        return (files ?? [])
            .filter {
                $0.pathExtension == "json" &&
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true &&
                (!$0.lastPathComponent.hasPrefix("history-") ||
                    !FileManager.default.fileExists(atPath: historyReceipt(for: $0).path))
            }
            .map { url in (url, (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    func event(at file: URL) throws -> WatchEvent {
        try JSONDecoder().decode(WatchEvent.self, from: Data(contentsOf: file))
    }

    func approveHistory(at file: URL) throws -> WatchEvent {
        var event = try event(at: file)
        guard event.history != nil else { throw CocoaError(.fileReadCorruptFile) }
        event.historyApproved = true
        try JSONEncoder().encode(event).write(to: file, options: .atomic)
        return event
    }

    func remove(_ file: URL) throws {
        if file.lastPathComponent.hasPrefix("history-") {
            try Data().write(to: historyReceipt(for: file), options: .atomic)
        }
        try FileManager.default.removeItem(at: file)
    }

    private func historyReceipt(for file: URL) -> URL {
        file.deletingPathExtension().appendingPathExtension("reviewed")
    }
}
