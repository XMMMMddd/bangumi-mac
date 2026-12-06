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

    private struct WatchedTarget: Codable {
        let subjectID: Int
        let episodeID: Int?
        let aligned: Bool?
    }

    private enum UploadIdentity {
        case rememberedTitle, confirmedSubject
    }

    private static let uploadSeriesKey = "watchSync.uploadSeries"
    private static let videoBindingPrefix = "watchSync.bilibili."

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
        var sourceEpisodeID: Int { event.episodeID ?? event.cid }
        var needsHistoryApproval: Bool { event.history != nil && event.historyApproved != true }
        var title: String {
            episode?.title ?? event.history?.title ?? event.videoID.map { "B 站投稿 \($0)" } ??
                "B 站分集 \(event.episodeID ?? 0)"
        }
        var episodeLabel: String? {
            guard let episode else { return event.history?.label }
            let number = episode.number.formatted(.number.grouping(.never))
            let label = episode.isFeature ? "全片" : (episode.hasEpisodeNumber ? "第 \(number) 集" :
                event.page.map { "P\($0)" })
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
                    items[index].stage = .waiting
                    items[index].retryAfter = .distantPast
                }
                recent = []
            }
        }

        scanInbox()
        guard let user = account.user else { return }

        let version = account.generation
        for id in items.map(\.id) {
            guard account.generation == version, !Task.isCancelled else { break }
            guard let item = items.first(where: { $0.id == id }) else { continue }
            guard item.needsHistoryApproval || item.event.manual == true ||
                  item.event.historyApproved == true || automaticSyncEnabled else { continue }
            switch item.stage {
            case .waiting where item.retryAfter <= .now:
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
            switch items[index].stage {
            case .retry, .waiting: items[index].retryAfter = .distantPast
            case .needsCollection, .needsHistoryConfirmation:
                items[index].stage = .waiting
                items[index].retryAfter = .distantPast
            default: break
            }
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

    func confirm(_ item: Item, subjectID: Int, episodeID: Int, remember: Bool, account: AccountSession) async {
        guard let user = account.user, let live = items.first(where: { $0.id == item.id }),
              let details = live.episode, case .needsMatch = live.stage else { return }
        let existing = rememberedMatch(for: live.event).flatMap { $0.subjectID == subjectID ? $0 : nil }
        var anchors = existing?.confirmedEpisodes ?? [:]
        anchors[live.sourceEpisodeID] = episodeID
        let match = WatchMatch(subjectID: subjectID, confirmedEpisodes: anchors, offset: existing?.offset)
        if remember {
            settings.set(try? JSONEncoder().encode(match), forKey: bindingKey(item.event))
            let exact = WatchMatch(subjectID: subjectID, confirmedEpisodes: [live.sourceEpisodeID: episodeID])
            settings.set(try? JSONEncoder().encode(exact), forKey: episodeBindingKey(live))
            let uploadKey = details.uploadSeriesKey
            if let uploadKey {
                var titles = rememberedUploadSeries
                titles[uploadKey, default: []].insert(subjectID)
                settings.set(try? JSONEncoder().encode(titles), forKey: Self.uploadSeriesKey)
            }
            for index in items.indices where items[index].id != item.id {
                guard items[index].event.bindingID == item.event.bindingID ||
                    (uploadKey != nil && items[index].episode?.uploadSeriesKey == uploadKey) else { continue }
                switch items[index].stage {
                case .needsMatch, .needsHistoryConfirmation:
                    items[index].stage = .waiting
                    items[index].retryAfter = .distantPast
                default: break
                }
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
            items.append(Item(file: file, event: event))
        }
    }

    private func sync(_ item: Item, user: BangumiUser, account: AccountSession, generation: Int) async {
        update(item.id) { $0.stage = .examining }
        do {
            let confirmed = settings.data(forKey: episodeBindingKey(item))
                .flatMap { try? JSONDecoder().decode(WatchMatch.self, from: $0) }
            let remembered = confirmed ?? rememberedMatch(for: item.event)
            let anchors = remembered?.confirmedEpisodes ?? [:]
            if let target = settings.data(forKey: watchedKey(item.event, user))
                .flatMap({ try? JSONDecoder().decode(WatchedTarget.self, from: $0) }),
               target.aligned == true, item.chosenMatch == nil,
               anchors.isEmpty || (remembered?.subjectID == target.subjectID &&
                    anchors[item.sourceEpisodeID] == target.episodeID && target.episodeID != nil) {
                let watched = try await account.api.hasWatched(subjectID: target.subjectID,
                                                               episodeID: target.episodeID, user: user)
                guard account.generation == generation else { return }
                if watched {
                    try discardRepeat(item)
                    return
                }
            }
            let details: BilibiliEpisode
            if let episode = item.episode { details = episode }
            else { details = try await bilibili.resolve(item.event) }
            guard account.generation == generation else { return }
            update(item.id) { $0.episode = details }

            let mapped = details.mediaID.flatMap { BilibiliFollowImport.mappedTarget(mediaID: $0) }
                .map { WatchMatch(subjectID: $0.id) }
            if let match = item.chosenMatch ?? remembered ?? mapped {
                await apply(match, to: item, details: details, user: user, account: account, generation: generation)
                return
            }
            let savedSeries = details.uploadSeriesKey.flatMap { rememberedUploadSeries[$0] } ?? []
            if savedSeries.count == 1, let subjectID = savedSeries.first {
                await apply(WatchMatch(subjectID: subjectID), to: item, details: details, user: user,
                            account: account, generation: generation, uploadIdentity: .rememberedTitle)
                return
            }
            let page = try await searchAPI.search(details.title)
            guard account.generation == generation else { return }
            let match = details.isUpload ? WatchMatch.automaticUpload(for: details, candidates: page.data,
                                                                      duration: item.event.duration) :
                WatchMatch.automatic(for: details, candidates: page.data)
            if savedSeries.isEmpty, let match {
                let knownSubject = details.isUpload && hasRememberedBinding(for: match.subjectID)
                await apply(match, to: item, details: details, user: user, account: account, generation: generation,
                            uploadIdentity: knownSubject ? .confirmedSubject : nil)
            } else {
                update(item.id) {
                    $0.stage = item.needsHistoryApproval ? .needsHistoryConfirmation : .needsMatch(page.data)
                }
            }
        } catch BilibiliEpisodes.Failure.episodeNotFound {
            guard account.generation == generation else { return }
            update(item.id) { $0.stage = .unsupported(BilibiliEpisodes.Failure.episodeNotFound.localizedDescription) }
        } catch BilibiliEpisodes.Failure.notFullEpisode {
            guard account.generation == generation else { return }
            update(item.id) { $0.stage = .unsupported(BilibiliEpisodes.Failure.notFullEpisode.localizedDescription) }
        } catch {
            if account.generation == generation { delay(item, error: error) }
        }
    }

    private func apply(_ match: WatchMatch, to item: Item, details: BilibiliEpisode,
                       user: BangumiUser, account: AccountSession, generation: Int,
                       uploadIdentity: UploadIdentity? = nil) async {
        do {
            let series = try await searchAPI.anime(match.subjectID)
            guard account.generation == generation else { return }
            guard series.type == 2 else {
                update(item.id) { $0.stage = item.needsHistoryApproval ? .needsHistoryConfirmation : .needsMatch([series]) }
                return
            }
            let episodes = try await searchAPI.episodes(for: series.id)
            guard account.generation == generation else { return }
            let aligned = uploadIdentity == .rememberedTitle ? nil :
                match.targetEpisode(for: item.sourceEpisodeID, details: details, in: episodes)
            let target = aligned ?? uploadIdentity.flatMap { identity in
                match.targetInAnotherUpload(for: item.sourceEpisodeID, details: details, series: series,
                                            episodes: episodes, needsCanonicalTitle: identity == .confirmedSubject)
            }
            if item.needsHistoryApproval || target == nil {
                let watched = try await account.api.hasWatched(subjectID: series.id, episodeID: target?.id, user: user)
                guard account.generation == generation else { return }
                if watched {
                    rememberWatched(item, subjectID: series.id, episodeID: target?.id, user: user)
                    try discardRepeat(item)
                    return
                }
                if item.needsHistoryApproval {
                    update(item.id) { $0.stage = .needsHistoryConfirmation }
                    return
                }
            }
            guard let target else {
                update(item.id) { $0.stage = .needsMatch([series]); $0.chosenMatch = nil }
                return
            }
            try await mark(subjectID: series.id, episodeID: target.id, item: item, user: user,
                           account: account, generation: generation, addToWatching: autoAdd)
        } catch {
            if account.generation == generation { delay(item, error: error) }
        }
    }

    private func mark(subjectID: Int, episodeID: Int, item: Item, user: BangumiUser, account: AccountSession,
                      generation: Int, addToWatching: Bool) async throws {
        let result = try await account.api.syncWatchedEpisode(subjectID: subjectID, episodeID: episodeID,
                                                              user: user, addToWatching: addToWatching,
                                                              setWatching: item.event.manual == true) {
            account.generation == generation
        } onChange: { categories, progress in
            account.collectionChanged(subjectID: subjectID, categories: categories, progress: progress, in: generation)
        }
        guard account.generation == generation else { return }
        switch result {
        case .accountChanged: return
        case .needsCollection:
            update(item.id) { $0.stage = .needsCollection(subjectID: subjectID, episodeID: episodeID) }
            return
        case .alreadyWatched:
            rememberWatched(item, subjectID: subjectID, episodeID: episodeID, user: user)
            try discardRepeat(item)
            return
        case .synced: break
        }

        rememberWatched(item, subjectID: subjectID, episodeID: episodeID, user: user)
        try inbox.remove(item.file)
        var finished = items.first(where: { $0.id == item.id }) ?? item
        finished.stage = .synced
        items.removeAll { $0.id == item.id }
        discardDuplicates(of: item)
        recent.insert(finished, at: 0)
        if recent.count > 25 { recent.removeLast() }
        let summary = LatestSync(title: finished.title, episodeLabel: finished.episodeLabel, completedAt: .now)
        latest = summary
        if let data = try? JSONEncoder().encode(summary) { settings.set(data, forKey: latestKey(user)) }
        actionError = nil
    }

    private func discardRepeat(_ item: Item) throws {
        try inbox.remove(item.file)
        items.removeAll { $0.id == item.id }
        discardDuplicates(of: item)
    }

    private func discardDuplicates(of item: Item) {
        for duplicate in items where duplicate.event.historyID == item.event.historyID {
            ignore(duplicate)
        }
    }

    private func rememberWatched(_ item: Item, subjectID: Int, episodeID: Int?, user: BangumiUser) {
        let target = WatchedTarget(subjectID: subjectID, episodeID: episodeID, aligned: true)
        if let data = try? JSONEncoder().encode(target) {
            settings.set(data, forKey: watchedKey(item.event, user))
        }
    }

    private func delay(_ item: Item, error: Error) {
        update(item.id) {
            $0.stage = item.needsHistoryApproval ? .waiting : .retry(error.localizedDescription)
            $0.retryAfter = .now.addingTimeInterval(120)
        }
    }

    private func update(_ id: URL, change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    private func bindingKey(_ event: WatchEvent) -> String { Self.videoBindingPrefix + event.bindingID }
    private func episodeBindingKey(_ item: Item) -> String {
        "watchSync.episode.\(item.event.bindingID).\(item.sourceEpisodeID)"
    }
    private func rememberedMatch(for event: WatchEvent) -> WatchMatch? {
        settings.data(forKey: bindingKey(event)).flatMap { try? JSONDecoder().decode(WatchMatch.self, from: $0) }
    }
    private var rememberedUploadSeries: [String: Set<Int>] {
        settings.data(forKey: Self.uploadSeriesKey)
            .flatMap { try? JSONDecoder().decode([String: Set<Int>].self, from: $0) } ?? [:]
    }
    private func hasRememberedBinding(for subjectID: Int) -> Bool {
        let decoder = JSONDecoder()
        return settings.dictionaryRepresentation().contains { key, value in
            guard key.hasPrefix(Self.videoBindingPrefix), let data = value as? Data,
                  let match = try? decoder.decode(WatchMatch.self, from: data) else { return false }
            return match.subjectID == subjectID
        }
    }
    private func watchedKey(_ event: WatchEvent, _ user: BangumiUser) -> String {
        "watchSync.watched.\(user.username).\(event.historyID)"
    }
    private func latestKey(_ user: BangumiUser) -> String { "watchSync.latest.\(user.username)" }

    private var autoAdd: Bool { settings.object(forKey: Self.autoAddKey) as? Bool ?? Self.defaultAutoAdd }
    private var automaticSyncEnabled: Bool { settings.object(forKey: Self.enabledKey) as? Bool ?? true }
}
