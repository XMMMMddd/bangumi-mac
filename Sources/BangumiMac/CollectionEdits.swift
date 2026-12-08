import Foundation

struct EpisodeProgressUpdate: Codable, Sendable {
    let watchedIDs: Set<Int>?
    let changes: [Int: Bool]

    init(watchedIDs: Set<Int>?, changes: [Int: Bool]) {
        self.changes = changes
        self.watchedIDs = watchedIDs.map { Self.applying(changes, to: $0) }
    }

    static func applying(_ changes: [Int: Bool], to watchedIDs: Set<Int>) -> Set<Int> {
        var result = watchedIDs
        for (id, watched) in changes {
            if watched { result.insert(id) }
            else { result.remove(id) }
        }
        return result
    }
}

struct CollectionEdits: Codable, Sendable {
    private static let responseGracePeriod: TimeInterval = 60

    struct ConfirmedProgress: Codable, Sendable {
        let date: Date
        let update: EpisodeProgressUpdate

        func agrees(with ids: Set<Int>) -> Bool {
            update.changes.allSatisfy { ids.contains($0.key) == $0.value }
        }
    }

    private struct ConfirmedStatus: Codable, Sendable {
        let type: CollectionStatus
        let date: Date
    }

    let unscopedEdit: Date
    private(set) var subjects: [Int: Date] = [:]
    private var categories: [CollectionStatus: Date] = [:]
    private var confirmedProgress: [Int: ConfirmedProgress]?
    private var confirmedStatuses: [Int: ConfirmedStatus]?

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
        progress = progress.filter { date.timeIntervalSince($0.value.date) < Self.responseGracePeriod }
        let recent = progress[id]?.update
        let changes = (recent?.changes ?? [:]).merging(update.changes) { _, new in new }
        let watchedIDs = update.watchedIDs ?? recent?.watchedIDs
        progress[id] = ConfirmedProgress(date: date, update: EpisodeProgressUpdate(watchedIDs: watchedIDs, changes: changes))
        confirmedProgress = progress
    }

    func recentProgress(forSubject id: Int, now: Date = .now) -> ConfirmedProgress? {
        guard let progress = confirmedProgress?[id],
              now.timeIntervalSince(progress.date) < Self.responseGracePeriod else { return nil }
        return progress
    }

    mutating func record(_ status: CollectionStatus, forSubject id: Int, at date: Date) {
        if confirmedStatuses == nil { confirmedStatuses = [:] }
        confirmedStatuses?[id] = ConfirmedStatus(type: status, date: date)
    }

    func confirmedStatus(forSubject id: Int, readAt: Date? = nil, now: Date = .now) -> CollectionStatus? {
        guard let status = confirmedStatuses?[id],
              readAt.map({ status.date >= $0 }) == true ||
                now.timeIntervalSince(status.date) < Self.responseGracePeriod else { return nil }
        return status.type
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
