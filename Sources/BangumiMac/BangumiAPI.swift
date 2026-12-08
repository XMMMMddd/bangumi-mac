import Foundation

struct BangumiAPI: Sendable {
    enum Failure: LocalizedError {
        case invalidResponse, invalidData
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .invalidResponse: "Bangumi 返回了无效响应。"
            case .invalidData: "无法读取 Bangumi 返回的数据，请稍后重试。"
            case .http(401): "Bangumi 登录已失效，请重新连接账号。"
            case .http(403): "Bangumi 拒绝了这项操作，请检查账号权限。"
            case .http(404): "Bangumi 找不到该内容。"
            case .http(429): "请求过于频繁，请稍后再试。"
            case .http(let status): "Bangumi 请求失败（HTTP \(status)）。"
            }
        }
    }

    private struct Search: Encodable {
        struct Filter: Encodable { let type = [2] }
        let keyword: String
        let filter = Filter()
    }

    private struct EpisodeEdit: Encodable { let type: Int }

    private struct EpisodeBatchEdit: Encodable {
        let episodeIDs: [Int]
        let type = 2

        enum CodingKeys: String, CodingKey {
            case episodeIDs = "episode_id"
            case type
        }
    }

    private let baseURL: URL
    private let token: String?
    private let session: URLSession

    init(token: String? = nil, session: URLSession = .shared) {
        self.init(baseURL: URL(string: "https://api.bgm.tv")!, token: token, session: session)
    }

    private init(baseURL: URL, token: String?, session: URLSession) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    func user() async throws -> BangumiUser {
        try await decode(["v0", "me"])
    }

    func calendar() async throws -> [AiringDay] {
        try await decode(["calendar"])
    }

    func search(_ keyword: String, offset: Int = 0) async throws -> BangumiPage<Anime> {
        try await decode(["v0", "search", "subjects"], query: ["limit": "30", "offset": "\(offset)"],
                         method: "POST", body: JSONEncoder().encode(Search(keyword: keyword)))
    }

    func anime(_ id: Int) async throws -> Anime {
        try await decode(["v0", "subjects", "\(id)"])
    }

    func subjectComments(for id: Int, offset: Int) async throws -> BangumiPage<SubjectComment> {
        // The Next endpoint exposes public short reviews, with no account token required.
        let publicAPI = BangumiAPI(baseURL: URL(string: "https://next.bgm.tv")!, token: nil, session: session)
        let page: SubjectComment.Page = try await publicAPI.decode(["p1", "subjects", "\(id)", "comments"],
            query: ["limit": "20", "offset": "\(offset)"])
        return BangumiPage(data: page.data, total: page.total, offset: offset)
    }

    func episodeComments(for id: Int) async throws -> [EpisodeComment] {
        let publicAPI = BangumiAPI(baseURL: URL(string: "https://next.bgm.tv")!, token: nil, session: session)
        return try await publicAPI.decode(["p1", "episodes", "\(id)", "comments"])
    }

    func episodes(for id: Int) async throws -> [Episode] {
        var episodes: [Episode] = []
        var offset = 0
        var total: Int?
        repeat {
            let page: BangumiPage<Episode> = try await decode(["v0", "episodes"], query: [
                "subject_id": "\(id)", "type": "0", "limit": "100", "offset": "\(offset)"
            ])
            if total == nil { total = page.total }
            guard page.offset == offset, page.total == total else { throw Failure.invalidData }
            episodes.append(contentsOf: page.data)
            guard let next = page.nextOffset else {
                guard episodes.count == total, Set(episodes.map(\.id)).count == episodes.count else {
                    throw Failure.invalidData
                }
                return episodes
            }
            offset = next
        } while true
    }

    func collection(for user: BangumiUser, type: CollectionStatus? = nil, offset: Int = 0) async throws
        -> BangumiPage<AnimeCollection> {
        var query = ["subject_type": "2", "limit": "40", "offset": "\(offset)"]
        if let type { query["type"] = String(type.rawValue) }
        return try await decode(["v0", "users", user.username, "collections"], query: query)
    }

    func collection(for user: BangumiUser, subjectID: Int) async throws -> AnimeCollection? {
        do {
            return try await decode(["v0", "users", user.username, "collections", "\(subjectID)"])
        } catch Failure.http(404) {
            return nil
        }
    }

    func animationCollections(for user: BangumiUser) async throws -> [AnimeCollection] {
        var items: [AnimeCollection] = []
        var known = Set<Int>()
        var total: Int?
        var offset = 0
        while true {
            let page: BangumiPage<AnimeCollection>
            do {
                page = try await collection(for: user, offset: offset)
            } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
                try Task.checkCancellation()
                page = try await collection(for: user, offset: offset)
            }
            try Task.checkCancellation()
            if total == nil { total = page.total }
            guard page.total == total, page.offset == offset else { throw Failure.invalidData }
            for item in page.data where known.insert(item.id).inserted { items.append(item) }
            guard let next = page.nextOffset else {
                guard items.count == total else { throw Failure.invalidData }
                return items
            }
            offset = next
        }
    }

    func episodeCollections(for subjectID: Int) async throws -> [Int: Int] {
        try await mainEpisodeCollections(for: subjectID).mapValues(\.type)
    }

    func mainEpisodeCollections(for subjectID: Int) async throws -> [Int: EpisodeCollection] {
        var entries: [Int: EpisodeCollection] = [:]
        var offset = 0
        var total: Int?
        repeat {
            let page: BangumiPage<EpisodeCollection> = try await decode(
                ["v0", "users", "-", "collections", "\(subjectID)", "episodes"],
                query: ["episode_type": "0", "limit": "100", "offset": "\(offset)"]
            )
            if total == nil { total = page.total }
            guard page.offset == offset, page.total == total else { throw Failure.invalidData }
            for entry in page.data { entries[entry.episode.id] = entry }
            guard let next = page.nextOffset else {
                guard entries.count == total else { throw Failure.invalidData }
                return entries
            }
            offset = next
        } while true
    }

    func save(_ edit: CollectionEdit, subjectID: Int, creating: Bool = false) async throws {
        _ = try await request(["v0", "users", "-", "collections", "\(subjectID)"],
                              method: creating ? "POST" : "PATCH", body: JSONEncoder().encode(edit))
    }

    func setEpisodeWatched(_ watched: Bool, episodeID: Int) async throws {
        _ = try await request(["v0", "users", "-", "collections", "-", "episodes", "\(episodeID)"],
                              method: "PUT", body: JSONEncoder().encode(EpisodeEdit(type: watched ? 2 : 0)))
    }

    @MainActor
    func completeEpisodes(_ episodeIDs: [Int], subjectID: Int, user: BangumiUser, finish: Bool,
                          confirmedStatus priorStatus: CollectionStatus? = nil,
                          isCurrentAccount: () -> Bool,
                          onChange: (Set<CollectionStatus>, [Int], CollectionStatus?) -> Void) async throws {
        var affected = Set<CollectionStatus>()
        var completed: [Int] = []
        var confirmedStatus: CollectionStatus?
        defer { if !affected.isEmpty { onChange(affected, completed, confirmedStatus) } }
        guard isCurrentAccount() else { return }
        let existing = if let priorStatus { priorStatus } else { try await collection(for: user, subjectID: subjectID)?.type }
        guard isCurrentAccount() else { return }
        let current = existing ?? .watching
        if existing == nil {
            try await save(CollectionEdit(type: .watching), subjectID: subjectID, creating: true)
            affected.insert(.watching)
            confirmedStatus = .watching
        }
        guard isCurrentAccount() else { return }
        if !episodeIDs.isEmpty {
            let edit = EpisodeBatchEdit(episodeIDs: episodeIDs)
            _ = try await request(["v0", "users", "-", "collections", "\(subjectID)", "episodes"],
                                  method: "PATCH", body: JSONEncoder().encode(edit))
            completed = episodeIDs
            affected.insert(current)
        }
        guard isCurrentAccount() else { return }
        if finish {
            if current != .watched {
                try await save(CollectionEdit(type: .watched), subjectID: subjectID)
                affected.insert(current)
            }
            affected.insert(.watched)
            confirmedStatus = .watched
        }
    }

    func episodeCollectionType(_ episodeID: Int) async throws -> Int? {
        do {
            let collection: EpisodeCollection = try await decode(
                ["v0", "users", "-", "collections", "-", "episodes", "\(episodeID)"]
            )
            return collection.type
        } catch Failure.http(404) {
            return nil
        }
    }

    func hasWatched(subjectID: Int, episodeID: Int?, user: BangumiUser) async throws -> Bool {
        let collection = try await collection(for: user, subjectID: subjectID)
        if collection?.type == .watched { return true }
        guard let episodeID else { return false }
        return try await episodeCollectionType(episodeID) == 2
    }

    enum WatchResult { case synced, alreadyWatched, needsCollection, accountChanged }

    @MainActor
    func syncWatchedEpisode(subjectID: Int, episodeID: Int, user: BangumiUser, addToWatching: Bool,
                            setWatching: Bool = false, confirmedStatus priorStatus: CollectionStatus? = nil,
                            confirmedEpisodes: [Int: Bool] = [:], isCurrentAccount: () -> Bool,
                            onChange: (Set<CollectionStatus>, EpisodeProgressUpdate?, CollectionStatus?) -> Void) async throws
        -> WatchResult {
        var affected = Set<CollectionStatus>()
        var progressUpdate: EpisodeProgressUpdate?
        var confirmedStatus: CollectionStatus?
        defer { if !affected.isEmpty { onChange(affected, progressUpdate, confirmedStatus) } }
        guard isCurrentAccount() else { return .accountChanged }
        let existing = if let priorStatus { priorStatus } else { try await collection(for: user, subjectID: subjectID)?.type }
        guard isCurrentAccount() else { return .accountChanged }
        if existing == .watched { return .alreadyWatched }
        let progress = existing == nil ? nil : try? await mainEpisodeCollections(for: subjectID)
        try Task.checkCancellation()
        guard isCurrentAccount() else { return .accountChanged }
        let status: Int?
        if let watched = confirmedEpisodes[episodeID] { status = watched ? 2 : 0 }
        else if let progress { status = progress[episodeID]?.type }
        else { status = try await episodeCollectionType(episodeID) }
        guard isCurrentAccount() else { return .accountChanged }
        if status == 2 { return .alreadyWatched }
        let current = existing ?? .watching
        if existing == nil {
            guard addToWatching || setWatching else { return .needsCollection }
            try await save(CollectionEdit(type: .watching), subjectID: subjectID, creating: true)
            affected.insert(.watching)
            confirmedStatus = .watching
        } else if setWatching && current != .watching {
            try await save(CollectionEdit(type: .watching), subjectID: subjectID)
            affected.formUnion([current, .watching])
            confirmedStatus = .watching
        }
        guard isCurrentAccount() else { return .accountChanged }
        try await setEpisodeWatched(true, episodeID: episodeID)
        affected.insert(setWatching ? .watching : current)
        let watched = progress.map { Set($0.values.filter { $0.type == 2 }.map(\.episode.id)) }
        progressUpdate = EpisodeProgressUpdate(watchedIDs: existing == nil ? [] : watched, changes: [episodeID: true])
        return .synced
    }

    private func decode<Value: Decodable>(_ path: [String], query: [String: String] = [:],
                                           method: String = "GET", body: Data? = nil) async throws -> Value {
        let data = try await request(path, query: query, method: method, body: body)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(Value.self, from: data) }
        catch { throw Failure.invalidData }
    }

    private func request(_ path: [String], query: [String: String] = [:],
                         method: String, body: Data?) async throws -> Data {
        let endpoint = path.reduce(baseURL) { $0.appending(component: $1) }
        var address = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            address.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = address.url else { throw Failure.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: token == nil ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 20)
        request.httpMethod = method
        request.httpBody = body
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        request.setValue("BangumiMac/\(version) (https://github.com/xmmmmddd/bangumi-mac)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw Failure.http(response.statusCode) }
        return data
    }
}
