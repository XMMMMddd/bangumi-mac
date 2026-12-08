import Foundation
import Observation

@MainActor
@Observable
final class OverviewModel {
    private(set) var snapshot: OverviewSnapshot?
    private(set) var cachedWatching: CollectionSnapshot?
    private(set) var loading = false
    private(set) var error: String?
    private var requestID = UUID()

    func refresh(account: AccountSession, today: String, days: [String], force: Bool = false) async {
        guard let user = account.user, !Task.isCancelled else { return }
        let generation = account.generation
        let revision = account.collectionRevision
        let request = UUID()
        requestID = request
        loading = true
        error = nil
        defer { if requestID == request { loading = false } }

        func isCurrent() -> Bool {
            requestID == request && account.generation == generation &&
                account.collectionRevision == revision && !Task.isCancelled
        }

        let cache = CollectionCache.shared
        let cached = await cache.overview(for: user.username)
        guard isCurrent() else { return }
        if let cached, snapshot.map({ $0.dataCheckedAt < cached.dataCheckedAt }) ?? true {
            snapshot = cached
        }
        if snapshot?.hasCollectionStatuses != true {
            let watching = await cache.read(.init(username: user.username, type: .watching))
            guard isCurrent() else { return }
            cachedWatching = watching
        }

        let now = Date.now
        let edits = account.collectionEdits
        let canApplyEdits = snapshot.map { $0.hasCollectionDetails && $0.checkedAt > edits.unscopedEdit } == true
        let changedIDs = snapshot.map { edits.subjectsEdited(since: $0.dataCheckedAt) } ?? []
        let expired = snapshot.map { now.timeIntervalSince($0.checkedAt) >= CollectionSnapshot.refreshInterval } ?? true
        let reload = force || !canApplyEdits || (changedIDs.isEmpty && expired)
        if reload || !changedIDs.isEmpty {
            do {
                let api = account.api
                var refreshed: OverviewSnapshot
                if !reload, let snapshot {
                    let edits = try await Self.updatedCollections(changedIDs, for: user, api: api)
                    refreshed = snapshot.applying(edits, replacing: changedIDs, checkedAt: now)
                } else {
                    let rows = try await api.animationCollections(for: user)
                    refreshed = OverviewSnapshot(collections: rows, checkedAt: now)
                }
                guard isCurrent() else { return }
                if let old = snapshot, Set((old.followed ?? []).map(\.id)) == Set((refreshed.followed ?? []).map(\.id)) {
                    refreshed.updates = old.updates
                }
                snapshot = refreshed
                await cache.storeOverview(refreshed, for: user.username)
            } catch {
                guard isCurrent() else { return }
                let reason = (error as? URLError)?.code == .timedOut ? "连接 Bangumi 超时。" : error.localizedDescription
                self.error = "收藏更新失败。\(reason)"
            }
        }

        guard isCurrent(), var overview = snapshot, let followed = overview.followed else { return }
        let previous = overview.updates
        let otherDays = days.filter { $0 != today }
        if !force, let previous, previous.day == today, previous.upcoming != nil, !previous.incomplete,
           otherDays.allSatisfy({ previous.upcoming?[$0] != nil }),
           now.timeIntervalSince(previous.checkedAt) < 30 * 60 { return }
        let updates = await Self.scheduledUpdates(day: today, upcoming: otherDays, now: now,
                                                followed: followed, previous: previous)
        guard isCurrent() else { return }
        overview.updates = updates
        snapshot = overview
        await cache.storeOverview(overview, for: user.username)
    }

    nonisolated private static func updatedCollections(_ ids: [Int], for user: BangumiUser,
                                                        api: BangumiAPI) async throws -> [AnimeCollection] {
        var rows: [AnimeCollection] = []
        let batchSize = 4
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            try Task.checkCancellation()
            let batch = ids[start..<min(start + batchSize, ids.count)]
            try await withThrowingTaskGroup(of: AnimeCollection?.self) { group in
                for id in batch {
                    group.addTask {
                        let row = try await api.collection(for: user, subjectID: id)
                        if let row, row.id != id { throw BangumiAPI.Failure.invalidData }
                        return row
                    }
                }
                for try await row in group {
                    if let row { rows.append(row) }
                }
            }
        }
        return rows
    }

    nonisolated static func scheduledUpdates(day: String, upcoming: [String], now: Date,
                                             followed: [OverviewSnapshot.Followed],
                                             previous: OverviewSnapshot.DailyUpdates?,
                                             api: BangumiAPI = BangumiAPI()) async -> OverviewSnapshot.DailyUpdates {
        let days = [day] + upcoming
        let emptySchedule = Dictionary(uniqueKeysWithValues: upcoming.map { ($0, [OverviewSnapshot.Update]()) })
        guard !followed.isEmpty else {
            return .init(day: day, checkedAt: now, titles: [], incomplete: false, upcoming: emptySchedule)
        }
        let calendar = try? await api.calendar()
        let scheduled = Set((calendar ?? []).flatMap(\.items).map(\.id))
        let recent = OverviewDate.day(now.addingTimeInterval(-180 * 24 * 60 * 60))
        let lastDay = days.max() ?? day
        let previousIDs = Set(days.flatMap { previous?.titles(on: $0) ?? [] }.map(\.id))
        let candidates = followed.filter { title in
            scheduled.contains(title.id) || previousIDs.contains(title.id) ||
                title.airdate.map { $0 >= recent && $0 <= lastDay } == true
        }
        var failed = Set<Int>()
        var byDay: [String: [OverviewSnapshot.Update]] = [:]
        let requestedDays = Set(days)
        for start in stride(from: 0, to: candidates.count, by: 5) {
            if Task.isCancelled { break }
            let batch = candidates[start..<min(start + 5, candidates.count)]
            await withTaskGroup(of: (Int, [String: [Episode]]?).self) { group in
                for title in batch {
                    group.addTask {
                        do {
                            let episodes = try await api.episodes(for: title.id)
                                .filter { $0.airdate.map(requestedDays.contains) == true }
                            return (title.id, Dictionary(grouping: episodes, by: { $0.airdate ?? "" }))
                        } catch {
                            return (title.id, nil)
                        }
                    }
                }
                let titles = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0) })
                for await (id, episodesByDay) in group {
                    guard let episodesByDay, let title = titles[id] else {
                        failed.insert(id)
                        continue
                    }
                    for (date, episodes) in episodesByDay {
                        byDay[date, default: []].append(.init(id: id, title: title.title ?? "Bangumi #\(id)",
                            cover: title.cover, episodes: episodes.sorted { $0.sort < $1.sort }))
                    }
                }
            }
        }
        for date in days {
            byDay[date, default: []].append(contentsOf: (previous?.titles(on: date) ?? []).filter { failed.contains($0.id) })
            byDay[date]?.sort {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
        let today = byDay.removeValue(forKey: day) ?? []
        return .init(day: day, checkedAt: now, titles: today, incomplete: calendar == nil || !failed.isEmpty,
                     upcoming: byDay)
    }
}
