import Foundation

struct EpisodeProgressUpdate: Codable, Sendable {
    let watchedIDs: Set<Int>
    let changes: [Int: Bool]

    init(watchedIDs: Set<Int>, changes: [Int: Bool]) {
        var watchedIDs = watchedIDs
        for (id, watched) in changes {
            if watched { watchedIDs.insert(id) }
            else { watchedIDs.remove(id) }
        }
        self.watchedIDs = watchedIDs
        self.changes = changes
    }
}

struct CollectionEdits: Codable, Sendable {
    struct ConfirmedProgress: Codable, Sendable {
        static let responseGracePeriod: TimeInterval = 60

        let date: Date
        let update: EpisodeProgressUpdate

        func agrees(with ids: Set<Int>) -> Bool {
            update.changes.allSatisfy { ids.contains($0.key) == $0.value }
        }
    }

    let unscopedEdit: Date
    private(set) var subjects: [Int: Date] = [:]
    private var categories: [CollectionStatus: Date] = [:]
    private var confirmedProgress: [Int: ConfirmedProgress]?

    init(unscopedEdit: Date = .distantPast) {
        self.unscopedEdit = unscopedEdit
    }

    mutating func record(_ edits: [Int: Set<CollectionStatus>], at date: Date) {
        for (id, affected) in edits {
            subjects[id] = date
            for type in affected { categories[type] = date }
        }
    }

    mutating func record(_ update: EpisodeProgressUpdate, forSubject id: Int, at date: Date) {
        var progress = confirmedProgress ?? [:]
        progress = progress.filter { date.timeIntervalSince($0.value.date) < ConfirmedProgress.responseGracePeriod }
        let recent = progress[id]?.update.changes ?? [:]
        let changes = recent.merging(update.changes) { _, new in new }
        progress[id] = ConfirmedProgress(date: date, update: EpisodeProgressUpdate(watchedIDs: update.watchedIDs, changes: changes))
        confirmedProgress = progress
    }

    func recentProgress(forSubject id: Int, now: Date = .now) -> ConfirmedProgress? {
        guard let progress = confirmedProgress?[id],
              now.timeIntervalSince(progress.date) < ConfirmedProgress.responseGracePeriod else { return nil }
        return progress
    }

    func date(for type: CollectionStatus) -> Date {
        max(unscopedEdit, categories[type] ?? .distantPast)
    }

    func date(forSubject id: Int) -> Date {
        max(unscopedEdit, subjects[id] ?? .distantPast)
    }

    func subjectsEdited(since date: Date) -> [Int] {
        subjects.compactMap { $0.value >= date ? $0.key : nil }.sorted()
    }
}
