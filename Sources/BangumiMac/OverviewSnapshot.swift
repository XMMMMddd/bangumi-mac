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
        let collectionUpdatedAt: Date?
        let themeNames: Set<String>?

        init(_ item: CachedCollectionRow, status: CollectionStatus, collectionUpdatedAt: Date? = nil,
             previous: Followed? = nil) {
            id = item.id
            title = item.subject?.title ?? previous?.title
            cover = item.subject?.cover ?? previous?.cover
            airdate = item.subject?.airdate ?? previous?.airdate
            self.status = status
            watchedEpisodes = max(0, item.epStatus)
            episodeCount = item.subject?.episodeCount ?? previous?.episodeCount
            self.collectionUpdatedAt = collectionUpdatedAt ?? previous?.collectionUpdatedAt
            themeNames = item.subject?.tags.map { Set($0.compactMap { OverviewSnapshot.themeNames[$0.name] }) }
                ?? previous?.themeNames ?? []
        }

        var hasViewingProgress: Bool { status == .watched || (watchedEpisodes ?? 0) > 0 }

        func hasProgressToResume(watchedEpisodes: Int, status: CollectionStatus?) -> Bool {
            guard status == .watching, watchedEpisodes > 0 else { return false }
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
    let editsCheckedAt: Date?
    let watched: Int
    let watchedEpisodes: Int
    let total: Int
    // Older snapshots contain counts and updates but only tracked titles marked as watching.
    let followed: [Followed]?
    let includesCollectionDates: Bool?
    let themes: [Theme]
    let themeSampleCount: Int
    var updates: DailyUpdates?

    var hasCollectionStatuses: Bool { followed?.allSatisfy { $0.status != nil } == true }
    var hasCollectionDetails: Bool {
        includesCollectionDates == true && followed?.allSatisfy { $0.status != nil && $0.themeNames != nil } == true
    }
    var dataCheckedAt: Date { editsCheckedAt ?? checkedAt }

    var statusCounts: [CollectionStatus: Int] {
        var counts: [CollectionStatus: Int] = [:]
        for title in followed ?? [] {
            if let status = title.status { counts[status, default: 0] += 1 }
        }
        return counts
    }

    init(collections: [AnimeCollection], checkedAt: Date) {
        let followed = collections.map {
            Followed(CachedCollectionRow($0), status: $0.type, collectionUpdatedAt: $0.updatedDate)
        }
        self.init(followed: followed, checkedAt: checkedAt)
    }

    func applying(_ collections: [AnimeCollection], replacing ids: [Int], checkedAt: Date) -> Self {
        let editedIDs = Set(ids)
        let previous = followed ?? []
        let previousRows = Dictionary(uniqueKeysWithValues: previous.filter { editedIDs.contains($0.id) }.map { ($0.id, $0) })
        let updated = collections.map {
            Followed(CachedCollectionRow($0), status: $0.type, collectionUpdatedAt: $0.updatedDate, previous: previousRows[$0.id])
        }
        let rows = (updated + previous.filter { !editedIDs.contains($0.id) }).sorted {
            ($0.collectionUpdatedAt ?? .distantPast) > ($1.collectionUpdatedAt ?? .distantPast)
        }
        return Self(followed: rows, checkedAt: self.checkedAt, editsCheckedAt: checkedAt)
    }

    private init(followed: [Followed], checkedAt: Date, editsCheckedAt: Date? = nil) {
        self.checkedAt = checkedAt
        self.editsCheckedAt = editsCheckedAt
        watched = followed.count { $0.status == .watched }
        watchedEpisodes = followed.reduce(0) { $0 + ($1.watchedEpisodes ?? 0) }
        total = followed.count
        self.followed = followed
        includesCollectionDates = true

        var counts: [String: Int] = [:]
        var sampled = 0
        for item in followed where item.hasViewingProgress {
            let recognized = item.themeNames ?? []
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

struct OverviewDate: Identifiable, Equatable {
    let date: Date
    let id: String

    static func scheduleDays(from date: Date = .now, calendar: Calendar = .current) -> [Self] {
        let start = calendar.startOfDay(for: date)
        return (-7..<14).compactMap { offset in
            guard let next = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            return Self(date: next, id: day(next, in: calendar.timeZone))
        }
    }

    static func day(_ date: Date = .now, in timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day().dateSeparator(.dash))
    }
}
