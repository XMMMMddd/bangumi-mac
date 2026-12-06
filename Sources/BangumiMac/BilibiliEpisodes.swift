import Foundation

struct BilibiliEpisode: Sendable {
    let title: String
    let originalTitle: String?
    let episodeTitle: String?
    let number: Double
    let releaseDate: String?
    let total: Int?
    let isFeature: Bool
    var isUpload = false
    var hasEpisodeNumber = true
    var mediaID: Int? = nil
    var parts: [EpisodeAlignment.Source] = []
    var uploadSeriesKey: String? = nil
}

struct BilibiliEpisodes: Sendable {
    enum Failure: LocalizedError {
        case unavailable, episodeNotFound, notFullEpisode

        var errorDescription: String? {
            switch self {
            case .unavailable: "暂时无法读取 B 站分集信息。"
            case .episodeNotFound: "找不到对应的 B 站正片分集。"
            case .notFullEpisode: "播放长度和正片不一致，可能是试看或预告。"
            }
        }
    }

    private struct Response<Value: Decodable & Sendable>: Decodable, Sendable {
        let code: Int
        let result: Value?
    }

    private struct Season: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            let id: Int
            let cid: Int
            let title: String
            let longTitle: String?
            let duration: Double?
            let pubTime: Int?

            var number: Double? {
                guard let number = Double(title.trimmingCharacters(in: .whitespacesAndNewlines)),
                      number.isFinite, number > 0 else { return nil }
                return number
            }

            var alignmentPart: EpisodeAlignment.Source {
                .init(id: id, number: number, title: longTitle,
                      date: pubTime.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil },
                      duration: duration.map { $0 / 1000 },
                      excluded: EpisodeAlignment.isExtra(title) || EpisodeAlignment.isExtra(longTitle ?? ""))
            }
        }

        let seasonId: Int
        let mediaId: Int?
        let seasonTitle: String
        let jpTitle: String?
        let total: Int?
        let type: Int
        let showSeasonType: Int?
        let episodes: [Item]
    }

    private struct SeasonInfo: Decodable, Sendable {
        struct Publish: Decodable, Sendable {
            let releaseDate: String?
        }
        let seasonId: Int
        let publish: Publish?
    }

    private let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    func resolve(_ event: WatchEvent) async throws -> BilibiliEpisode {
        if let videoID = event.videoID {
            return try await resolveUpload(videoID, event: event)
        }
        guard let episodeID = event.episodeID, let seasonID = event.seasonID else { throw Failure.episodeNotFound }
        let season: Season = try await fetch(path: "season", name: "ep_id", id: episodeID)
        guard season.seasonId == seasonID,
              let episode = season.episodes.first(where: { $0.id == episodeID && $0.cid == event.cid }) else {
            throw Failure.episodeNotFound
        }
        let label = episode.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedNumber = episode.number
        let wholeFilm = ["全片", "正片", "本篇", "完整版", "全1话", "全1集"].contains(label)
        let isFeature = season.episodes.count == 1 && season.total == 1 &&
            (wholeFilm || (parsedNumber == 1 && (season.type == 2 || season.showSeasonType == 2)))
        guard [1, 4].contains(season.type) || (season.type == 2 && isFeature) else {
            throw Failure.episodeNotFound
        }
        let alignmentParts = season.episodes.map(\.alignmentPart)
        let number: Double
        if isFeature {
            number = 1
        } else if let parsed = parsedNumber {
            number = parsed
        } else if let index = alignmentParts.firstIndex(where: { $0.id == episodeID && !$0.excluded }),
                  episode.longTitle?.isEmpty == false {
            number = Double(index + 1)
        } else {
            throw Failure.episodeNotFound
        }
        guard let fullDuration = episode.duration, fullDuration > 0,
              abs(fullDuration / 1000 - event.duration) <= max(5, fullDuration / 1000 * 0.08) else {
            throw Failure.notFullEpisode
        }
        let info: SeasonInfo? = try? await fetch(path: "simple/season", name: "season_id", id: seasonID)
        let publish = info?.seasonId == season.seasonId ? info?.publish : nil
        return BilibiliEpisode(title: season.seasonTitle, originalTitle: season.jpTitle,
                               episodeTitle: episode.longTitle, number: number,
                               releaseDate: publish?.releaseDate, total: season.total,
                               isFeature: isFeature,
                               hasEpisodeNumber: parsedNumber != nil, mediaID: season.mediaId, parts: alignmentParts)
    }

    private func resolveUpload(_ id: String, event: WatchEvent) async throws -> BilibiliEpisode {
        var url = URLComponents(string: "https://api.bilibili.com/x/web-interface/view")!
        let isAV = id.hasPrefix("av")
        url.queryItems = [URLQueryItem(name: isAV ? "aid" : "bvid", value: isAV ? String(id.dropFirst(2)) : id)]
        var request = URLRequest(url: url.url!, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
        let envelope = try JSONDecoder().decode(BilibiliUpload.Response.self, from: data)
        if envelope.code == -404 || envelope.code == 62002 { throw Failure.episodeNotFound }
        guard envelope.code == 0, let upload = envelope.data else { throw Failure.unavailable }
        guard upload.bvid == id || "av\(upload.aid)" == id,
              let part = upload.pages.first(where: { $0.page == event.page && $0.cid == event.cid }) else {
            throw Failure.episodeNotFound
        }
        guard part.duration > 0, abs(part.duration - event.duration) <= max(5, part.duration * 0.04) else {
            throw Failure.notFullEpisode
        }
        return upload.episode(for: part)
    }

    private func fetch<Value: Decodable & Sendable>(path: String, name: String, id: Int) async throws -> Value {
        let url = URL(string: "https://api.bilibili.com/pgc/view/web/\(path)?\(name)=\(id)")!
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reply = try decoder.decode(Response<Value>.self, from: data)
        guard reply.code == 0, let result = reply.result else { throw Failure.unavailable }
        return result
    }
}

struct WatchMatch: Codable, Sendable {
    let subjectID: Int
    var confirmedEpisodes: [Int: Int]? = nil
    var offset: Double? = nil // Legacy bindings record an offset without the originally confirmed episode.

    func targetEpisode(for sourceID: Int, details: BilibiliEpisode, in episodes: [Episode]) -> Episode? {
        let confirmed = confirmedEpisodes ?? [:]
        if details.isFeature && confirmed[sourceID] == nil {
            return episodes.count == 1 ? episodes.first : nil
        }
        return EpisodeAlignment.target(for: sourceID, in: details.parts, episodes: episodes,
                                       confirmed: confirmed, trustNumbering: (offset ?? 0) == 0)
    }

    func targetInAnotherUpload(for sourceID: Int, details: BilibiliEpisode, series: Anime,
                               episodes: [Episode], needsCanonicalTitle: Bool) -> Episode? {
        guard details.isUpload, let part = details.parts.first(where: { $0.id == sourceID && !$0.excluded }),
              let duration = part.duration else { return nil }
        if needsCanonicalTitle, ![series.name, series.title].map(Self.normalized).contains(details.uploadSeriesKey ?? "") {
            return nil
        }
        if let total = details.total, let expected = series.episodeCount, total != expected { return nil }

        let titled = EpisodeAlignment.target(for: sourceID, in: details.parts, episodes: episodes,
                                            confirmed: [:], trustNumbering: false)
        let target: Episode
        if part.hasExplicitNumber, let number = part.number {
            let numbered = episodes.filter { $0.sort == number || $0.ep == number }
            guard let episode = numbered.first, numbered.count == 1,
                  details.parts.count(where: { !$0.excluded && $0.number == number }) == 1,
                  titled.map({ $0.id == episode.id }) != false else { return nil }
            target = episode
        } else {
            guard let titled else { return nil }
            target = titled
        }

        guard let runtime = target.durationSeconds, runtime > 0,
              abs(duration - Double(runtime)) <= min(90, Double(runtime) * 0.10) else { return nil }
        return target
    }

    static func automatic(for episode: BilibiliEpisode, candidates: [Anime]) -> Self? {
        guard let date = episode.releaseDate, !date.isEmpty else { return nil }

        let sourceTitles = Set([episode.title, episode.originalTitle ?? ""].map(normalized).filter { !$0.isEmpty })
        let matches = candidates.filter { anime in
            let titles = [anime.title, anime.name].map(normalized)
            return anime.type == 2 && titles.contains(where: sourceTitles.contains) && anime.airdate == date
        }
        guard matches.count == 1, let anime = matches.first else { return nil }
        return WatchMatch(subjectID: anime.id)
    }

    static func automaticUpload(for episode: BilibiliEpisode, candidates: [Anime], duration: Double) -> Self? {
        guard duration >= 14 * 60, duration <= 65 * 60 else { return nil }
        let source = normalized(episode.title)
        guard source.count >= 2 else { return nil }
        let matches = candidates.filter { anime in
            anime.type == 2 && [anime.title, anime.name].map(normalized).contains(source)
        }
        guard matches.count == 1, let anime = matches.first else { return nil }
        if let expected = episode.total, let count = anime.eps, count > 0, expected != count { return nil }
        return WatchMatch(subjectID: anime.id)
    }

    private static func normalized(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
