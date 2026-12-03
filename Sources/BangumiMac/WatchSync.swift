import Foundation
import Observation

@MainActor
@Observable
final class WatchSync {
    static let autoAddKey = "watchSyncAutoAdd"
    static let defaultAutoAdd = true
    static let enabledKey = "watchSyncEnabled"

    struct LatestSync: Codable {
        let title: String
        let episodeLabel: String?
        let completedAt: Date
    }

    enum Stage {
        case waiting
        case examining
        case needsHistoryConfirmation
        case needsMatch([Anime])
        case needsCollection(subjectID: Int, episodeID: Int)
        case retry(String)
        case unsupported(String)
        case synced

        var message: String {
            switch self {
            case .waiting: "等待同步"
            case .examining: "正在核对"
            case .needsHistoryConfirmation: "请确认已经看过"
            case .needsMatch: "需要确认番剧或集号"
            case .needsCollection: "这部番还未收藏"
            case .retry(let message), .unsupported(let message): message
            case .synced: "已同步到 Bangumi"
            }
        }

        var needsAttention: Bool {
            switch self {
            case .needsHistoryConfirmation, .needsMatch, .needsCollection, .retry, .unsupported: true
            case .waiting, .examining, .synced: false
            }
        }
    }

    struct Item: Identifiable {
        let file: URL
        var event: WatchEvent
        var episode: BilibiliEpisode?
        var chosenMatch: WatchMatch?
        var stage: Stage = .waiting
        var retryAfter = Date.distantPast

        var id: URL { file }
        var title: String {
            episode?.title ?? event.history?.title ?? event.videoID.map { "B 站投稿 \($0)" } ??
                "B 站分集 \(event.episodeID ?? 0)"
        }
        var episodeLabel: String? {
            guard let episode else { return event.history?.label }
            let number = episode.number.formatted(.number.grouping(.never))
            let label = episode.isFeature ? "全片" : (episode.hasEpisodeNumber ? "第 \(number) 集" : "P\(number)")
            return [label, episode.episodeTitle]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    @ObservationIgnored var attentionChanged: ((Int) -> Void)?
    private(set) var items: [Item] = [] {
        didSet {
            let count = needsAttentionCount
            if count != oldValue.count(where: { $0.stage.needsAttention }) { attentionChanged?(count) }
        }
    }
    private(set) var recent: [Item] = []
    private(set) var latest: LatestSync?
    private let inbox: WatchInbox
    private let settings: UserDefaults
    private let bilibili: BilibiliEpisodes
    private let searchAPI: BangumiAPI
    private var worker: Task<Void, Never>?
    private var running = false
    private var generation: Int?

    var needsAttentionCount: Int { items.count { $0.stage.needsAttention } }

    init(inbox: WatchInbox = WatchInbox(), settings: UserDefaults = .standard,
         bilibili: BilibiliEpisodes = BilibiliEpisodes(), searchAPI: BangumiAPI = BangumiAPI()) {
        self.inbox = inbox
        self.settings = settings
        self.bilibili = bilibili
        self.searchAPI = searchAPI
    }

    func start(account: AccountSession) {
        guard worker == nil else { return }
        scanInbox()
        worker = Task { [weak self] in
            while !Task.isCancelled, let self {
                await self.scan(account: account)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func scan(account: AccountSession) async {
        guard !running else { return }
        running = true
        defer { running = false }
        if generation != account.generation {
            let accountChanged = generation != nil
            generation = account.generation
            latest = account.user.flatMap { user in
                settings.data(forKey: latestKey(user)).flatMap { try? JSONDecoder().decode(LatestSync.self, from: $0) }
            }
            if accountChanged {
                for index in items.indices {
                    items[index].stage = initialStage(for: items[index].event)
                    items[index].retryAfter = .distantPast
                }
                recent = []
            }
        }

        scanInbox()
        guard let user = account.user else { return }

        let version = account.generation
        for item in items {
            guard account.generation == version, !Task.isCancelled else { break }
            guard item.event.manual == true || item.event.historyApproved == true || automaticSyncEnabled else { continue }
            switch item.stage {
            case .waiting:
                await sync(item, user: user, account: account, generation: version)
            case .retry where item.retryAfter <= .now:
                await sync(item, user: user, account: account, generation: version)
            case .needsCollection where autoAdd:
                await sync(item, user: user, account: account, generation: version)
            default:
                break
            }
        }
    }

    func retry(account: AccountSession) async {
        guard !running else { return }
        for index in items.indices {
            if case .retry = items[index].stage { items[index].retryAfter = .distantPast }
            if case .needsCollection = items[index].stage { items[index].stage = .waiting }
        }
        await scan(account: account)
    }

    func ignore(_ item: Item) {
        guard let current = items.first(where: { $0.id == item.id }) else { return }
        if case .examining = current.stage { return }
        do {
            try inbox.remove(item.file)
            items.removeAll { $0.id == item.id }
        } catch {
            update(item.id) { $0.stage = .unsupported("无法移除这条记录。") }
        }
    }

    func confirm(_ item: Item, match: WatchMatch, remember: Bool, account: AccountSession) async {
        guard let user = account.user, let details = item.episode,
              items.contains(where: { if case .needsMatch = $0.stage { return $0.id == item.id }; return false }) else { return }
        if remember && details.hasEpisodeNumber {
            settings.set(try? JSONEncoder().encode(match), forKey: bindingKey(item.event))
            for index in items.indices where items[index].id != item.id && items[index].event.bindingID == item.event.bindingID {
                if case .needsMatch = items[index].stage { items[index].stage = .waiting }
            }
        }
        let version = account.generation
        update(item.id) { $0.stage = .examining; $0.chosenMatch = match }
        await apply(match, to: item, details: details, user: user, account: account, generation: version)
    }

    func confirmHistory(_ item: Item, account: AccountSession) async {
        guard let user = account.user,
              let live = items.first(where: { $0.id == item.id }),
              case .needsHistoryConfirmation = live.stage else { return }
        do {
            let approved = try inbox.approveHistory(at: item.file)
            update(item.id) { $0.event = approved; $0.stage = .examining }
            actionError = nil
            guard let updated = items.first(where: { $0.id == item.id }) else { return }
            await sync(updated, user: user, account: account, generation: account.generation)
        } catch {
            actionError = error.localizedDescription
        }
    }

    func collectAndSync(_ item: Item, account: AccountSession) async {
        guard let user = account.user, let live = items.first(where: { $0.id == item.id }),
              case .needsCollection(let subjectID, let episodeID) = live.stage else { return }
        update(item.id) { $0.stage = .examining }
        let version = account.generation
        do {
            try await mark(subjectID: subjectID, episodeID: episodeID, item: live, user: user,
                           account: account, generation: version, addToWatching: true)
        } catch {
            if account.generation == version {
                update(item.id) { $0.stage = .needsCollection(subjectID: subjectID, episodeID: episodeID) }
                actionError = error.localizedDescription
            }
        }
    }

    private(set) var actionError: String?

    private func scanInbox() {
        let files = inbox.files()
        let present = Set(files)
        items.removeAll { !present.contains($0.file) }
        let loaded = Set(items.map(\.id))
        for file in files where !loaded.contains(file) {
            guard let event = try? inbox.event(at: file), event.isSupported else { continue }
            items.append(Item(file: file, event: event, stage: initialStage(for: event)))
        }
    }

    private func initialStage(for event: WatchEvent) -> Stage {
        event.history != nil && event.historyApproved != true ? .needsHistoryConfirmation : .waiting
    }

    private func sync(_ item: Item, user: BangumiUser, account: AccountSession, generation: Int) async {
        update(item.id) { $0.stage = .examining }
        do {
            let details: BilibiliEpisode
            if let episode = item.episode { details = episode }
            else { details = try await bilibili.resolve(item.event) }
            guard account.generation == generation else { return }
            update(item.id) { $0.episode = details }

            let remembered = details.hasEpisodeNumber ? settings.data(forKey: bindingKey(item.event))
                .flatMap { try? JSONDecoder().decode(WatchMatch.self, from: $0) } : nil
            if let match = item.chosenMatch ?? remembered {
                await apply(match, to: item, details: details, user: user, account: account, generation: generation)
                return
            }
            let page = try await searchAPI.search(details.title)
            guard account.generation == generation else { return }
            let match = details.isUpload ? WatchMatch.automaticUpload(for: details, candidates: page.data,
                                                                      duration: item.event.duration) :
                WatchMatch.automatic(for: details, candidates: page.data)
            if let match {
                await apply(match, to: item, details: details, user: user, account: account, generation: generation)
            } else {
                update(item.id) { $0.stage = .needsMatch(page.data) }
            }
        } catch BilibiliEpisodes.Failure.episodeNotFound {
            update(item.id) { $0.stage = .unsupported(BilibiliEpisodes.Failure.episodeNotFound.localizedDescription) }
        } catch BilibiliEpisodes.Failure.notFullEpisode {
            update(item.id) { $0.stage = .unsupported(BilibiliEpisodes.Failure.notFullEpisode.localizedDescription) }
        } catch {
            if account.generation == generation { delay(item.id, error: error) }
        }
    }

    private func apply(_ match: WatchMatch, to item: Item, details: BilibiliEpisode,
                       user: BangumiUser, account: AccountSession, generation: Int) async {
        do {
            let series = try await searchAPI.anime(match.subjectID)
            guard series.type == 2 else {
                update(item.id) { $0.stage = .needsMatch([series]) }
                return
            }
            let episodes = try await searchAPI.episodes(for: series.id)
            guard account.generation == generation else { return }
            guard let target = match.targetEpisode(for: details, in: episodes) else {
                update(item.id) { $0.stage = .needsMatch([series]); $0.chosenMatch = nil }
                return
            }
            try await mark(subjectID: series.id, episodeID: target.id, item: item, user: user,
                           account: account, generation: generation, addToWatching: autoAdd)
        } catch {
            if account.generation == generation { delay(item.id, error: error) }
        }
    }

    private func mark(subjectID: Int, episodeID: Int, item: Item, user: BangumiUser, account: AccountSession,
                      generation: Int, addToWatching: Bool) async throws {
        let result = try await account.api.syncWatchedEpisode(subjectID: subjectID, episodeID: episodeID,
                                                              user: user, addToWatching: addToWatching,
                                                              setWatching: item.event.manual == true) {
            account.generation == generation
        }
        switch result {
        case .accountChanged: return
        case .needsCollection:
            update(item.id) { $0.stage = .needsCollection(subjectID: subjectID, episodeID: episodeID) }
            return
        case .synced: break
        }

        try inbox.remove(item.file)
        guard account.generation == generation else { return }
        if item.event.history == nil {
            for duplicate in items where duplicate.event.historyID == item.event.historyID {
                if case .needsHistoryConfirmation = duplicate.stage { ignore(duplicate) }
            }
        }
        var finished = items.first(where: { $0.id == item.id }) ?? item
        finished.stage = .synced
        items.removeAll { $0.id == item.id }
        recent.insert(finished, at: 0)
        if recent.count > 25 { recent.removeLast() }
        let summary = LatestSync(title: finished.title, episodeLabel: finished.episodeLabel, completedAt: .now)
        latest = summary
        if let data = try? JSONEncoder().encode(summary) { settings.set(data, forKey: latestKey(user)) }
        actionError = nil
        account.collectionChanged(in: generation)
    }

    private func delay(_ id: URL, error: Error) {
        update(id) {
            $0.stage = .retry(error.localizedDescription)
            $0.retryAfter = .now.addingTimeInterval(120)
        }
    }

    private func update(_ id: URL, change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    private func bindingKey(_ event: WatchEvent) -> String { "watchSync.bilibili.\(event.bindingID)" }
    private func latestKey(_ user: BangumiUser) -> String { "watchSync.latest.\(user.username)" }

    private var autoAdd: Bool { settings.object(forKey: Self.autoAddKey) as? Bool ?? Self.defaultAutoAdd }
    private var automaticSyncEnabled: Bool { settings.object(forKey: Self.enabledKey) as? Bool ?? true }
}
