import Foundation

struct BilibiliEpisode: Sendable {
    let title: String
    let originalTitle: String?
    let episodeTitle: String?
    let number: Double
    let releaseDate: String?
    let total: Int?
    let airing: Bool
    let isFeature: Bool
    var isUpload = false
    var hasEpisodeNumber = true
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
        }

        let seasonId: Int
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
            let isFinish: Int?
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
        let parsedNumber = Double(label)
        let wholeFilm = ["全片", "正片", "本篇", "完整版", "全1话", "全1集"].contains(label)
        let isFeature = season.episodes.count == 1 && season.total == 1 &&
            (wholeFilm || (parsedNumber == 1 && (season.type == 2 || season.showSeasonType == 2)))
        guard [1, 4].contains(season.type) || (season.type == 2 && isFeature) else {
            throw Failure.episodeNotFound
        }
        let number: Double
        if isFeature {
            number = 1
        } else if let parsed = parsedNumber, parsed.isFinite, parsed > 0 {
            number = parsed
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
                               airing: publish?.isFinish == 0, isFeature: isFeature)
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
    let offset: Double

    func targetEpisode(for source: BilibiliEpisode, in episodes: [Episode]) -> Episode? {
        if source.isFeature && offset == 0 {
            return episodes.count == 1 ? episodes.first : nil
        }
        let matching = episodes.filter { abs($0.sort - (source.number + offset)) < 0.000001 }
        return matching.count == 1 ? matching.first : nil
    }

    static func automatic(for episode: BilibiliEpisode, candidates: [Anime]) -> Self? {
        guard let date = episode.releaseDate, !date.isEmpty,
              let total = episode.total, total > 0,
              episode.number.rounded() == episode.number else { return nil }

        let sourceTitles = Set([episode.title, episode.originalTitle ?? ""].map(normalized).filter { !$0.isEmpty })
        let matches = candidates.filter { anime in
            let titles = [anime.title, anime.name].map(normalized)
            guard anime.type == 2, titles.contains(where: sourceTitles.contains), anime.airdate == date,
                  let count = anime.episodeCount, episode.number <= Double(count) else { return false }
            return count == total || (episode.airing && count > total)
        }
        guard matches.count == 1, let anime = matches.first else { return nil }
        return WatchMatch(subjectID: anime.id, offset: 0)
    }

    static func automaticUpload(for episode: BilibiliEpisode, candidates: [Anime], duration: Double) -> Self? {
        guard episode.hasEpisodeNumber, duration >= 14 * 60, duration <= 65 * 60 else { return nil }
        let source = normalized(episode.title)
        guard source.count >= 2 else { return nil }
        let matches = candidates.filter { anime in
            anime.type == 2 && [anime.title, anime.name].map(normalized).contains(source)
        }
        guard matches.count == 1, let anime = matches.first else { return nil }
        if let expected = episode.total, let count = anime.eps, count > 0, expected != count { return nil }
        return WatchMatch(subjectID: anime.id, offset: 0)
    }

    private static func normalized(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
