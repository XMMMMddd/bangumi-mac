import Foundation
import Observation

struct ViewingQuarter: Hashable, Comparable {
    let year: Int
    let number: Int

    init(year: Int, number: Int) {
        self.year = year
        self.number = number
    }

    init(_ date: Date, calendar: Calendar = Self.calendar) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year!, number: (parts.month! - 1) / 3 + 1)
    }

    var label: String { "\(year) 年第 \(number) 季度" }

    func range(in calendar: Calendar = Self.calendar) -> Range<Date> {
        let start = calendar.date(from: DateComponents(year: year, month: (number - 1) * 3 + 1, day: 1))!
        let end = calendar.date(byAdding: .month, value: 3, to: start)!
        return start..<end
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.number) < (rhs.year, rhs.number)
    }

    static var calendar: Calendar { Calendar(identifier: .gregorian) }
}

struct DatedEpisodeProgress: Codable, Sendable {
    let checkedAt: Date
    let collectionUpdatedAt: Date?
    let watchedEpisodes: Int?
    let status: CollectionStatus?
    let dates: [Date]
    let markedEpisodeIDs: Set<Int>?

    init(title: OverviewSnapshot.Followed, episodes: [Int: EpisodeCollection], checkedAt: Date, verified: Bool = true) {
        self.checkedAt = checkedAt
        collectionUpdatedAt = title.collectionUpdatedAt
        watchedEpisodes = title.watchedEpisodes
        status = title.status
        dates = episodes.values.compactMap(\.watchedDate)
        markedEpisodeIDs = verified ? Set(episodes.values.filter { $0.type == 2 }.map(\.episode.id)) : nil
    }

    func matches(_ title: OverviewSnapshot.Followed, now: Date) -> Bool {
        guard watchedEpisodes == title.watchedEpisodes, status == title.status,
              collectionUpdatedAt == title.collectionUpdatedAt else { return false }
        return collectionUpdatedAt != nil || now.timeIntervalSince(checkedAt) < 24 * 60 * 60
    }

    static func resumeCount(for title: OverviewSnapshot.Followed, cached: Self?,
                            confirmed: CollectionEdits.ConfirmedProgress?, now: Date = .now) -> Int {
        if let cached, let ids = cached.markedEpisodeIDs, cached.matches(title, now: now) {
            if let confirmed, cached.checkedAt <= confirmed.date || !confirmed.agrees(with: ids) {
                return confirmed.update.watchedIDs?.count ?? EpisodeProgressUpdate.applying(confirmed.update.changes, to: ids).count
            }
            return ids.count
        }
        return confirmed?.update.watchedIDs?.count ?? title.watchedEpisodes ?? 0
    }
}

struct QuarterlyViewingReport {
    struct Entry: Identifiable {
        let title: OverviewSnapshot.Followed
        let date: Date
        let episodes: Int

        var id: Int { title.id }
    }

    let watched: [Entry]
    let collectionUpdates: [Entry]
    var episodeCount: Int { watched.reduce(0) { $0 + $1.episodes } }

    init(quarter: ViewingQuarter, titles: [OverviewSnapshot.Followed], progress: [Int: DatedEpisodeProgress],
         calendar: Calendar = ViewingQuarter.calendar) {
        let range = quarter.range(in: calendar)
        var watched: [Entry] = []
        var collectionUpdates: [Entry] = []
        for title in titles where title.hasViewingProgress {
            let dates = progress[title.id]?.dates ?? []
            let watchedDates = dates.filter(range.contains)
            if let latest = watchedDates.max() {
                watched.append(Entry(title: title, date: latest, episodes: watchedDates.count))
            } else if dates.isEmpty, let date = title.collectionUpdatedAt, range.contains(date) {
                collectionUpdates.append(Entry(title: title, date: date, episodes: 0))
            }
        }
        self.watched = watched.sorted(by: Self.mostRecentFirst)
        self.collectionUpdates = collectionUpdates.sorted(by: Self.mostRecentFirst)
    }

    private static func mostRecentFirst(_ lhs: Entry, _ rhs: Entry) -> Bool {
        lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
    }
}

@MainActor
@Observable
final class QuarterlyViewingModel {
    private(set) var progress: [Int: DatedEpisodeProgress] = [:]
    private(set) var loading = true
    private(set) var incomplete = false
    private var requestID = UUID()

    func refresh(titles: [OverviewSnapshot.Followed], username: String, api: BangumiAPI, edits: CollectionEdits,
                 resumeIDs: Set<Int> = []) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        requestID = request
        loading = true
        incomplete = false
        defer { if requestID == request { loading = false } }

        let cache = CollectionCache.shared
        let stored = await cache.episodeProgress(for: username)
        guard requestID == request, !Task.isCancelled else { return }
        progress.merge(stored) { current, cached in current.checkedAt > cached.checkedAt ? current : cached }
        let cachedProgress = progress
        let now = Date.now
        let viewingTitles = titles.filter { $0.hasViewingProgress || edits.recentProgress(forSubject: $0.id, now: now) != nil }
        let pending = viewingTitles.filter { title in
            guard let cached = cachedProgress[title.id] else { return true }
            if resumeIDs.contains(title.id), cached.markedEpisodeIDs == nil || now.timeIntervalSince(cached.checkedAt) >= 30 {
                return true
            }
            return edits.subjects[title.id].map { cached.checkedAt <= $0 } == true || !cached.matches(title, now: now)
        }.sorted {
            let lhsResume = resumeIDs.contains($0.id)
            let rhsResume = resumeIDs.contains($1.id)
            if lhsResume != rhsResume { return lhsResume }
            return max(edits.subjects[$0.id] ?? .distantPast, $0.collectionUpdatedAt ?? .distantPast) >
                max(edits.subjects[$1.id] ?? .distantPast, $1.collectionUpdatedAt ?? .distantPast)
        }

        var changes: [Int: DatedEpisodeProgress] = [:]
        let batchSize = 4
        for start in stride(from: 0, to: pending.count, by: batchSize) {
            guard requestID == request, !Task.isCancelled else { break }
            let batch = pending[start..<min(start + batchSize, pending.count)]
            let fetched = await withTaskGroup(of: (Int, DatedEpisodeProgress?).self) { group in
                for title in batch {
                    group.addTask {
                        do {
                            var episodes = try await api.mainEpisodeCollections(for: title.id)
                            var checkedAt = now
                            if let expected = edits.recentProgress(forSubject: title.id, now: now),
                               expected.update.changes.contains(where: { (episodes[$0.key]?.type == 2) != $0.value }) {
                                try await Task.sleep(for: .seconds(1))
                                checkedAt = .now
                                episodes = try await api.mainEpisodeCollections(for: title.id)
                            }
                            return (title.id, DatedEpisodeProgress(title: title, episodes: episodes, checkedAt: checkedAt))
                        } catch BangumiAPI.Failure.http(404) {
                            return (title.id, DatedEpisodeProgress(title: title, episodes: [:], checkedAt: now, verified: false))
                        } catch {
                            return (title.id, nil)
                        }
                    }
                }
                var fetched: [Int: DatedEpisodeProgress] = [:]
                for await (id, entry) in group { fetched[id] = entry }
                return fetched
            }
            guard requestID == request, !Task.isCancelled else { break }
            progress.merge(fetched) { _, new in new }
            changes.merge(fetched) { _, new in new }
            if fetched.count < batch.count { incomplete = true }
            if changes.count >= 20 {
                await cache.storeEpisodeProgress(changes, for: username)
                changes.removeAll(keepingCapacity: true)
            }
            if fetched.isEmpty { break }
        }
        if !changes.isEmpty { await cache.storeEpisodeProgress(changes, for: username) }
    }
}
