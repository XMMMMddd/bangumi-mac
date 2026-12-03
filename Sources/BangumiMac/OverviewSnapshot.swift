import Foundation

struct OverviewSnapshot: Codable, Sendable {
    struct Theme: Codable, Identifiable, Sendable {
        let name: String
        let count: Int

        var id: String { name }
    }

    struct Followed: Codable, Identifiable, Sendable {
        let id: Int
        let title: String?
        let cover: URL?
        let airdate: String?
        let status: CollectionStatus?
        let watchedEpisodes: Int?
        let episodeCount: Int?

        init(_ item: CachedCollectionRow, status: CollectionStatus) {
            id = item.id
            title = item.subject?.title
            cover = item.subject?.cover
            airdate = item.subject?.airdate
            self.status = status
            watchedEpisodes = max(0, item.epStatus)
            episodeCount = item.subject?.episodeCount
        }

        var hasProgressToResume: Bool {
            guard status == .watching, let watchedEpisodes, watchedEpisodes > 0 else { return false }
            return episodeCount.map { watchedEpisodes < $0 } ?? true
        }
    }

    struct Update: Codable, Identifiable, Sendable {
        let id: Int
        let title: String
        let cover: URL?
        let episodes: [Episode]
    }

    struct DailyUpdates: Codable, Sendable {
        let day: String
        let checkedAt: Date
        let titles: [Update]
        let incomplete: Bool
        let upcoming: [String: [Update]]?

        func titles(on day: String) -> [Update]? {
            day == self.day ? titles : upcoming?[day]
        }
    }

    let checkedAt: Date
    let watched: Int
    let watchedEpisodes: Int
    let total: Int
    // Older snapshots contain counts and updates but only tracked titles marked as watching.
    let followed: [Followed]?
    let themes: [Theme]
    let themeSampleCount: Int
    var updates: DailyUpdates?

    var hasCollectionStatuses: Bool { followed?.allSatisfy { $0.status != nil } == true }

    var statusCounts: [CollectionStatus: Int] {
        var counts: [CollectionStatus: Int] = [:]
        for title in followed ?? [] {
            if let status = title.status { counts[status, default: 0] += 1 }
        }
        return counts
    }

    init(collections: [AnimeCollection], checkedAt: Date) {
        self.checkedAt = checkedAt
        watched = collections.count { $0.type == .watched }
        watchedEpisodes = collections.reduce(0) { $0 + max(0, $1.epStatus) }
        total = collections.count
        followed = collections.map { Followed(CachedCollectionRow($0), status: $0.type) }

        var counts: [String: Int] = [:]
        var sampled = 0
        for item in collections where item.type == .watched || item.epStatus > 0 {
            let recognized = Set((item.subject?.tags ?? []).compactMap { Self.themeNames[$0.name] })
            if !recognized.isEmpty { sampled += 1 }
            for name in recognized { counts[name, default: 0] += 1 }
        }
        themes = counts.map { Theme(name: $0.key, count: $0.value) }
            .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
        themeSampleCount = sampled
    }

    private static let themeNames: [String: String] = {
        let names = [
            "日常": ["生活"], "治愈": ["治癒", "治愈系", "治癒系"],
            "恋爱": ["戀愛", "爱情", "愛情"], "校园": ["校園", "学园", "學園"],
            "青春": [], "搞笑": ["喜剧", "喜劇", "沙雕"],
            "奇幻": ["幻想", "魔幻"], "异世界": ["異世界"], "魔法": [],
            "冒险": ["冒險"], "动作": ["動作", "战斗", "戰鬥", "打斗"], "热血": ["熱血"],
            "科幻": ["SF", "赛博朋克", "賽博龐克"], "机战": ["機戰", "机甲", "機甲", "萝卜"],
            "悬疑": ["懸疑"], "推理": ["侦探", "偵探"], "恐怖": ["惊悚", "驚悚"],
            "音乐": ["音樂", "乐队", "樂隊", "音樂番"], "偶像": [],
            "运动": ["運動", "体育", "體育", "竞技", "競技"],
            "历史": ["歷史"], "战争": ["戰爭"], "职场": ["職場"], "美食": ["料理"],
            "百合": [], "耽美": ["BL"], "后宫": ["後宮"], "家庭": [],
            "公路片": ["公路", "旅行"], "成长": ["成長"], "悬疑犯罪": ["犯罪"]
        ]
        var normalized: [String: String] = [:]
        for (name, aliases) in names {
            normalized[name] = name
            for alias in aliases { normalized[alias] = name }
        }
        return normalized
    }()
}

struct OverviewDate: Identifiable {
    let date: Date
    let id: String

    static func nextSevenDays(from date: Date = .now, calendar: Calendar = .current) -> [Self] {
        let start = calendar.startOfDay(for: date)
        return (0..<7).compactMap { offset in
            guard let next = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            return Self(date: next, id: day(next, in: calendar.timeZone))
        }
    }

    static func day(_ date: Date = .now, in timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().dateSeparator(.dash))
    }
}
