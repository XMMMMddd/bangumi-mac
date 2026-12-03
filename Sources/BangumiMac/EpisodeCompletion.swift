import Foundation

struct EpisodeCompletion {
    let episodeIDs: [Int]
    let finishesSubject: Bool

    init(episodes: [Episode], statuses: [Int: Int], today: Date = .now) {
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.calendar = Calendar(identifier: .gregorian)
        dates.timeZone = .current
        dates.dateFormat = "yyyy-MM-dd"
        let remaining = episodes.filter { statuses[$0.id] != 2 }
        episodeIDs = remaining.filter { episode in
            guard let airdate = episode.airdate, let date = dates.date(from: airdate),
                  dates.string(from: date) == airdate else { return false }
            return date <= today
        }.map(\.id)
        finishesSubject = !episodes.isEmpty && episodeIDs.count == remaining.count
    }
}
