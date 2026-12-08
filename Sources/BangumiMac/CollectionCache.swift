import CryptoKit
import Foundation
import Observation

struct CachedCollectionRow: Codable, Identifiable, Sendable {
    let id: Int
    let subject: Anime?
    let epStatus: Int

    init(_ collection: AnimeCollection) {
        id = collection.subjectId
        subject = collection.subject
        epStatus = collection.epStatus
    }
}

struct CollectionSnapshot: Codable, Sendable {
    static let refreshInterval: TimeInterval = 5 * 60

    let refreshedAt: Date
    var items: [CachedCollectionRow] = []
    var nextOffset: Int? = 0

    func isFresh(after lastEdit: Date, now: Date = .now) -> Bool {
        refreshedAt > lastEdit && now.timeIntervalSince(refreshedAt) < Self.refreshInterval
    }

    func visibleItems(in type: CollectionStatus, edits: CollectionEdits, now: Date = .now) -> [CachedCollectionRow] {
        items.filter { (edits.confirmedStatus(forSubject: $0.id, readAt: refreshedAt, now: now) ?? type) == type }
    }

    mutating func append(_ page: BangumiPage<AnimeCollection>) throws {
        guard page.offset == nextOffset, page.total >= 0,
              !page.data.isEmpty || page.offset >= page.total else { throw BangumiAPI.Failure.invalidData }
        var known = Set(items.map(\.id))
        items.append(contentsOf: page.data.filter { known.insert($0.id).inserted }.map(CachedCollectionRow.init))
        nextOffset = page.nextOffset
    }
}

actor CollectionCache {
    static let shared = CollectionCache(directory: URL.cachesDirectory
        .appending(path: "io.github.xmmmmddd.bangumi-mac/Collections", directoryHint: .isDirectory))

    struct Key: Hashable, Sendable {
        let username: String
        let type: CollectionStatus
    }

    private let directory: URL
    private var snapshots: [Key: CollectionSnapshot] = [:]
    private var episodeProgressByUser: [String: [Int: DatedEpisodeProgress]] = [:]

    init(directory: URL) { self.directory = directory }

    func read(_ key: Key) -> CollectionSnapshot? {
        if let snapshot = snapshots[key] { return snapshot }
        guard let data = try? Data(contentsOf: file(for: key)),
              let snapshot = try? JSONDecoder().decode(CollectionSnapshot.self, from: data) else { return nil }
        snapshots[key] = snapshot
        return snapshot
    }

    func store(_ snapshot: CollectionSnapshot, for key: Key) {
        if let current = read(key) {
            if current.refreshedAt > snapshot.refreshedAt { return }
            if current.refreshedAt == snapshot.refreshedAt,
               (current.nextOffset ?? .max) >= (snapshot.nextOffset ?? .max) { return }
        }
        snapshots[key] = snapshot
        write(snapshot, to: file(for: key))
    }

    private func file(for key: Key) -> URL {
        file(for: key.username, name: String(key.type.rawValue))
    }

    func overview(for username: String) -> OverviewSnapshot? {
        let url = file(for: username, name: "overview")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OverviewSnapshot.self, from: data)
    }

    func storeOverview(_ snapshot: OverviewSnapshot, for username: String) {
        if let stored = overview(for: username) {
            guard snapshot.dataCheckedAt >= stored.dataCheckedAt else { return }
            if snapshot.dataCheckedAt == stored.dataCheckedAt,
               let lastUpdates = stored.updates,
               (snapshot.updates?.checkedAt ?? .distantPast) < lastUpdates.checkedAt { return }
        }
        write(snapshot, to: file(for: username, name: "overview"))
    }

    func episodeProgress(for username: String) -> [Int: DatedEpisodeProgress] {
        if let progress = episodeProgressByUser[username] { return progress }
        let url = file(for: username, name: "dated-episodes")
        let progress = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode([Int: DatedEpisodeProgress].self, from: $0) } ?? [:]
        episodeProgressByUser[username] = progress
        return progress
    }

    func storeEpisodeProgress(_ changes: [Int: DatedEpisodeProgress], for username: String) {
        var progress = episodeProgress(for: username)
        progress.merge(changes) { old, new in old.checkedAt > new.checkedAt ? old : new }
        episodeProgressByUser[username] = progress
        write(progress, to: file(for: username, name: "dated-episodes"))
    }

    private func file(for username: String, name: String) -> URL {
        let id = SHA256.hash(data: Data(username.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(component: "\(id)-\(name).json")
    }

    private func write(_ value: some Encodable, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        } catch {
            // If the cache directory is unavailable, the current view still has its data.
        }
    }
}

@MainActor
@Observable
final class CollectionResults {
    enum Load { case automatic, refresh, nextPage }

    private(set) var snapshot: CollectionSnapshot?
    private(set) var loading = false
    private(set) var error: String?
    private(set) var retry: Load = .automatic
    private var key: CollectionCache.Key?
    private var requestID = UUID()

    func load(account: AccountSession, type: CollectionStatus, mode: Load = .automatic) async {
        guard !Task.isCancelled, let user = account.user else { return }
        let key = CollectionCache.Key(username: user.username, type: type)
        let generation = account.generation
        let editedAt = account.collectionEdits.date(for: type)
        let request = UUID()
        if self.key != key {
            self.key = key
            snapshot = nil
        }
        requestID = request
        retry = mode
        loading = true
        error = nil
        defer { if requestID == request { loading = false } }

        func isCurrent() -> Bool {
            requestID == request && account.generation == generation &&
                account.collectionEdits.date(for: type) == editedAt && !Task.isCancelled
        }

        let cache = CollectionCache.shared
        if snapshot == nil {
            let stored = await cache.read(key)
            guard isCurrent() else { return }
            snapshot = stored
        }
        let api = account.api
        var replacement: CollectionSnapshot?

        do {
            if mode == .refresh || snapshot?.isFresh(after: editedAt) != true {
                let count = snapshot?.items.count ?? 0
                var updated = CollectionSnapshot(refreshedAt: .now)
                while let offset = updated.nextOffset {
                    let page = try await api.collection(for: user, type: type, offset: offset)
                    guard isCurrent() else { return }
                    try updated.append(page)
                    if updated.items.count >= count { break }
                }
                replacement = updated
            }
            if mode == .nextPage, var updated = replacement ?? snapshot, let offset = updated.nextOffset {
                let page = try await api.collection(for: user, type: type, offset: offset)
                guard isCurrent() else { return }
                try updated.append(page)
                replacement = updated
            }
        } catch {
            guard isCurrent() else { return }
            self.error = error.localizedDescription
        }
        if let replacement {
            snapshot = replacement
            await cache.store(replacement, for: key)
        }
    }
}
