import Foundation

enum CollectionStatus: Int, CaseIterable, Codable, Identifiable, Sendable {
    case watching = 3, wished = 1, watched = 2, paused = 4, dropped = 5

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .watching: "在看"
        case .wished: "想看"
        case .watched: "看过"
        case .paused: "搁置"
        case .dropped: "抛弃"
        }
    }

    var icon: String {
        switch self {
        case .watching: "play.circle"
        case .wished: "bookmark"
        case .watched: "checkmark.circle"
        case .paused: "pause.circle"
        case .dropped: "xmark.circle"
        }
    }
}

struct BangumiUser: Codable, Sendable {
    let username: String
    let nickname: String
}

struct BangumiPage<Item: Decodable & Sendable>: Decodable, Sendable {
    let data: [Item]
    let total: Int
    let offset: Int

    var nextOffset: Int? {
        let next = offset + data.count
        return !data.isEmpty && next < total ? next : nil
    }
}

struct Anime: Codable, Identifiable, Sendable {
    struct Artwork: Codable, Sendable {
        let large: URL?
        let common: URL?
        let small: URL?

        enum CodingKeys: String, CodingKey { case large, common, small }

        init(large: URL? = nil, common: URL? = nil, small: URL? = nil) {
            self.large = large
            self.common = common
            self.small = small
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            large = Self.decodeURL(from: container, forKey: .large)
            common = Self.decodeURL(from: container, forKey: .common)
            small = Self.decodeURL(from: container, forKey: .small)
        }

        private static func decodeURL(from container: KeyedDecodingContainer<Artwork.CodingKeys>,
                                      forKey key: Artwork.CodingKeys) -> URL? {
            guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else {
                return try? container.decodeIfPresent(URL.self, forKey: key)
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let url = URL(string: trimmed),
                  let scheme = url.scheme, !scheme.isEmpty else { return nil }
            return url
        }
    }

    struct Rating: Codable, Sendable {
        let score: Double
        let total: Int?
    }

    struct Tag: Codable, Sendable {
        let name: String
    }

    let id: Int
    let type: Int?
    let name: String
    let nameCn: String?
    let images: Artwork?
    let summary: String?
    let date: String?
    let airDate: String?
    let platform: String?
    let eps: Int?
    let totalEpisodes: Int?
    let rating: Rating?
    let score: Double?
    let tags: [Tag]?

    var title: String { nameCn.flatMap { $0.isEmpty ? nil : $0 } ?? name }
    var airdate: String? { date ?? airDate }
    var cover: URL? { images?.common ?? images?.large ?? images?.small }
    var episodeCount: Int? { [totalEpisodes, eps].compactMap { $0 }.first { $0 > 0 } }
    var communityScore: Double? { (rating?.score ?? score).flatMap { $0 > 0 ? $0 : nil } }
    var webURL: URL { URL(string: "https://bgm.tv/subject/\(id)")! }
    var bilibiliSearchURL: URL? {
        let keyword = [nameCn, name].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let keyword else { return nil }
        var address = URLComponents()
        address.scheme = "https"
        address.host = "search.bilibili.com"
        address.path = "/all"
        address.queryItems = [URLQueryItem(name: "keyword", value: keyword)]
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return address.url
    }

    static func subjectID(from input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int(text), id > 0 { return id }
        guard let url = URL(string: text), let host = url.host, ["bgm.tv", "bangumi.tv", "chii.in"].contains(host),
              url.pathComponents.count >= 3, url.pathComponents[1] == "subject",
              let id = Int(url.pathComponents[2]), id > 0 else { return nil }
        return id
    }
}

struct SubjectComment: Decodable, Identifiable, Sendable {
    struct Page: Decodable, Sendable {
        let data: [SubjectComment]
        let total: Int
    }

    let id: Int
    let comment: String
    let rate: Int?
    let updatedAt: TimeInterval?
    let user: BangumiUser?

    var author: String {
        if let nickname = user?.nickname, !nickname.isEmpty { return nickname }
        return user?.username ?? "Bangumi 用户"
    }

    var date: Date? {
        updatedAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
    }
}

struct EpisodeComment: Decodable, Identifiable, Sendable {
    let id: Int
    let content: String
    let createdAt: TimeInterval
    let state: Int
    let user: BangumiUser?
    let replies: [EpisodeComment]?

    var author: String {
        if let nickname = user?.nickname, !nickname.isEmpty { return nickname }
        return user?.username ?? "Bangumi 用户"
    }

    var date: Date? { createdAt > 0 ? Date(timeIntervalSince1970: createdAt) : nil }
    var isFolded: Bool { state == 8 }
    var canReply: Bool { state == 0 && !content.isEmpty }
    var visibleReplies: [EpisodeComment] { (replies ?? []).filter { !$0.content.isEmpty } }
}

struct AiringDay: Decodable, Identifiable, Sendable {
    struct Weekday: Decodable, Sendable {
        let id: Int
        let cn: String
    }

    let weekday: Weekday
    let items: [Anime]
    var id: Int { weekday.id }
}

struct Episode: Codable, Identifiable, Sendable {
    let id: Int
    let sort: Double
    let name: String
    let nameCn: String?
    let airdate: String?
    var ep: Double? = nil
    var durationSeconds: Int? = nil

    var title: String { nameCn.flatMap { $0.isEmpty ? nil : $0 } ?? name }
    var webURL: URL { URL(string: "https://bgm.tv/ep/\(id)")! }
}

struct AnimeCollection: Decodable, Identifiable, Sendable {
    let subjectId: Int
    let subject: Anime?
    let type: CollectionStatus
    let rate: Int
    let comment: String?
    let epStatus: Int
    let `private`: Bool
    let updatedAt: String?

    var id: Int { subjectId }

    var updatedDate: Date? {
        guard let updatedAt else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(updatedAt)) ??
            (try? Date.ISO8601FormatStyle().parse(updatedAt))
    }
}

struct EpisodeCollection: Decodable, Sendable {
    let episode: Episode
    let type: Int
    let updatedAt: TimeInterval?

    var watchedDate: Date? {
        guard type == 2, let updatedAt, updatedAt.isFinite, updatedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: updatedAt)
    }
}

struct CollectionEdit: Encodable, Sendable {
    var type: CollectionStatus?
    var rate: Int?
    var comment: String?
    var `private`: Bool?
}
