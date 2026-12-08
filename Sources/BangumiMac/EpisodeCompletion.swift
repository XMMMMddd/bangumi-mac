import Foundation

struct EpisodeCompletion {
    let episodeIDs: [Int]
    let finishesSubject: Bool

    init(episodes: [Episode], statuses: [Int: Int], today: Date = .now) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let remaining = episodes.filter { statuses[$0.id] != 2 }
        episodeIDs = remaining.filter { episode in
            guard let match = episode.airdate?.wholeMatch(of: /([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})/) else {
                return false
            }
            let components = DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3))
            guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else {
                return false
            }
            return date <= today
        }.map(\.id)
        finishesSubject = !episodes.isEmpty && episodeIDs.count == remaining.count
    }
}
