import Foundation
import Observation

extension BilibiliFollowSnapshot.Item.Status {
    var collectionStatus: CollectionStatus {
        switch self {
        case .wished: .wished
        case .watching: .watching
        case .watched: .watched
        }
    }
}

@MainActor
@Observable
final class BilibiliFollowImport {
    struct Target: Codable, Equatable, Sendable {
        let id: Int
        let title: String

        var url: URL { URL(string: "https://bgm.tv/subject/\(id)")! }
    }

    private static let mappedTargets = Result {
        guard let file = Bundle.main.url(forResource: "BilibiliBangumiMap", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode([String: [Target]].self, from: Data(contentsOf: file))
    }

    static func mappedTarget(mediaID: Int) -> Target? {
        guard let matches = (try? mappedTargets.get())?[String(mediaID)], matches.count == 1 else { return nil }
        return matches.first
    }

    struct Row: Identifiable {
        let source: BilibiliFollowSnapshot.Item
        var target: Target?

        var id: Int { source.id }
        var status: CollectionStatus { source.status.collectionStatus }
    }

    struct Preview {
        var ready: [Row] = []
        var existing: [Row] = []
        var unresolved: [Row] = []
        var imported: [Row] = []
        var conflicting: Set<Int> = []

        var additions: [Row] {
            var subjects = Set<Int>()
            return ready.filter { row in row.target.map { subjects.insert($0.id).inserted } ?? false }
        }
    }

    private(set) var snapshot: BilibiliFollowSnapshot?
    private(set) var busy = false
    private(set) var error: String?
    private(set) var progress: String?
    private(set) var existing: [Int: CollectionStatus] = [:]
    private(set) var imported: Set<Int> = []
    private var rows: [Row] = []
    private var generation: Int?

    var preview: Preview {
        var result = Preview()
        let groups = Dictionary(grouping: rows.compactMap { row in row.target.map { ($0.id, row.status) } }, by: \.0)
        result.conflicting = Set(groups.compactMap { id, entries in
            Set(entries.map(\.1)).count > 1 ? id : nil
        })
        for row in rows {
            if let id = row.target?.id {
                if imported.contains(id) { result.imported.append(row) }
                else if existing[id] != nil { result.existing.append(row) }
                else if result.conflicting.contains(id) { result.unresolved.append(row) }
                else { result.ready.append(row) }
            } else {
                result.unresolved.append(row)
            }
        }
        return result
    }

    func isPrepared(for account: AccountSession) -> Bool { generation == account.generation }

    func prepare(account: AccountSession, force: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false; progress = nil }
        error = nil
        do {
            let latest = try BilibiliFollowSnapshot.load()
            if !force, latest?.id == snapshot?.id, isPrepared(for: account) { return }
            snapshot = latest
            generation = nil
            rows = []
            existing = [:]
            imported = []
            guard let latest, let user = account.user else { return }
            let expectedGeneration = account.generation
            let api = account.api
            let map = try Self.mappedTargets.get()
            progress = "正在核对 Bangumi 收藏…"
            var collections: [Int: CollectionStatus] = [:]
            var offset = 0
            while true {
                let page = try await api.collection(for: user, offset: offset)
                try Task.checkCancellation()
                guard account.generation == expectedGeneration else { return }
                for item in page.data { collections[item.id] = item.type }
                guard let next = page.nextOffset else { break }
                guard next > offset else { throw BangumiAPI.Failure.invalidData }
                offset = next
            }
            existing = collections
            rows = latest.items.map { item in
                let remembered = UserDefaults.standard.data(forKey: matchKey(item.id))
                    .flatMap { try? JSONDecoder().decode(Target.self, from: $0) }
                let matches = item.mediaID.flatMap { map[String($0)] } ?? []
                return Row(source: item, target: remembered ?? (matches.count == 1 ? matches.first : nil))
            }
            generation = expectedGeneration
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    func select(_ anime: Anime, for row: Row, account: AccountSession) {
        guard !busy, isPrepared(for: account), anime.type == 2,
              let index = rows.firstIndex(where: { $0.id == row.id }) else { return }
        let target = Target(id: anime.id, title: anime.title)
        rows[index].target = target
        UserDefaults.standard.set(try? JSONEncoder().encode(target), forKey: matchKey(row.id))
    }

    func apply(account: AccountSession) async {
        guard !busy, isPrepared(for: account), let user = account.user else { return }
        let additions = preview.additions
        guard !additions.isEmpty else { return }
        busy = true
        error = nil
        let expectedGeneration = account.generation
        let api = account.api
        defer {
            busy = false
            progress = nil
        }
        for (index, row) in additions.enumerated() {
            guard let target = row.target, account.generation == expectedGeneration, !Task.isCancelled else { return }
            progress = "正在导入 \(index + 1) / \(additions.count) · \(row.source.title)"
            do {
                guard await account.waitForCollectionWrite(for: target.id, in: expectedGeneration) else { return }
                defer { account.endCollectionWrite(for: target.id, in: expectedGeneration) }
                if let status = account.collectionEdits.confirmedStatus(forSubject: target.id) {
                    existing[target.id] = status
                    continue
                }
                let collection = try await api.collection(for: user, subjectID: target.id)
                guard account.generation == expectedGeneration, !Task.isCancelled else { return }
                if let collection {
                    existing[target.id] = collection.type
                    continue
                }
                try await api.save(CollectionEdit(type: row.status, private: true), subjectID: target.id, creating: true)
                guard account.generation == expectedGeneration else { return }
                imported.insert(target.id)
                account.collectionChanged(subjectID: target.id, categories: [row.status],
                                          status: row.status, in: expectedGeneration)
            } catch {
                self.error = "导入「\(row.source.title)」时暂停。\(error.localizedDescription) 可以从剩余条目重试。"
                return
            }
        }
    }

    private func matchKey(_ seasonID: Int) -> String { "followImport.bilibili.\(seasonID)" }
}
