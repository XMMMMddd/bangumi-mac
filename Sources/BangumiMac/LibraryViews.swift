import SwiftUI

@MainActor
@Observable
final class PagedResults<Item: Identifiable & Decodable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var nextOffset: Int? = 0
    private(set) var loading = false
    private(set) var error: String?
    private var requestID = UUID()

    func load(reset: Bool = false, fetch: (Int) async throws -> BangumiPage<Item>) async {
        if reset {
            items = []
            nextOffset = 0
        } else if loading {
            return
        }

        guard let offset = nextOffset else { return }
        let id = UUID()
        requestID = id
        loading = true
        error = nil
        defer { if requestID == id { loading = false } }
        do {
            let page = try await fetch(offset)
            guard requestID == id, !Task.isCancelled else { return }
            var known = Set(items.map(\.id))
            items.append(contentsOf: page.data.filter { known.insert($0.id).inserted })
            nextOffset = page.nextOffset
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct CollectionView: View {
    @Environment(AccountSession.self) private var account
    @State private var results = CollectionResults()
    let type: CollectionStatus

    var body: some View {
        let snapshot = results.snapshot
        let items = snapshot?.visibleItems(in: type, edits: account.collectionEdits) ?? []
        Group {
            if account.user == nil && account.busy {
                ProgressView()
            } else if account.user == nil {
                ContentUnavailableView {
                    Label("连接 Bangumi", systemImage: "person.crop.circle")
                } description: {
                    Text("登录后即可查看收藏和分集进度。")
                } actions: {
                    SettingsLink { Text("打开账号设置") }
                        .buttonStyle(.borderedProminent)
                }
            } else if !items.isEmpty || snapshot?.nextOffset != nil {
                List {
                    ForEach(items) { item in
                        NavigationLink(value: item.id) {
                            AnimeRow(anime: item.subject, fallbackID: item.id,
                                     subtitle: type == .watching ? progress(of: item) : nil)
                        }
                    }
                    PaginationRow(loading: results.loading, error: results.error,
                                  hasMore: snapshot?.nextOffset != nil) {
                        Task { await load(results.error == nil ? .nextPage : results.retry) }
                    }
                }
                .transaction(value: items.map(\.id)) {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
            } else if let error = results.error {
                LoadFailure(message: error) { Task { await load(results.retry) } }
            } else if snapshot != nil {
                ContentUnavailableView("暂无\(type.title)的番剧", systemImage: type.icon)
            } else {
                ProgressView("正在读取收藏…")
            }
        }
        .navigationTitle(type.title)
        .toolbar {
            if account.user != nil {
                Button { Task { await load(.refresh) } } label: {
                    Label("刷新收藏", systemImage: "arrow.clockwise")
                }
                .disabled(results.loading)
                .keyboardShortcut("r", modifiers: [.command])
            }
        }
        .task(id: account.collectionEdits.date(for: type)) { await load() }
    }

    private func progress(of item: CachedCollectionRow) -> String {
        let watched = account.collectionEdits.recentProgress(forSubject: item.id)?.update.watchedIDs?.count ?? item.epStatus
        if let count = item.subject?.episodeCount {
            return "已看 \(watched) / \(count) 集"
        }
        return "已看 \(watched) 集"
    }

    private func load(_ mode: CollectionResults.Load = .automatic) async {
        await results.load(account: account, type: type, mode: mode)
    }
}

struct SearchView: View {
    @State private var input = ""
    @State private var query = ""
    @State private var results = PagedResults<Anime>()

    var body: some View {
        Group {
            if query.isEmpty {
                ContentUnavailableView("搜索番剧", systemImage: "magnifyingglass",
                                       description: Text("输入中文名或原名后按回车。"))
            } else if results.items.isEmpty {
                if results.loading {
                    ProgressView("正在搜索…")
                } else if let error = results.error {
                    LoadFailure(message: error) { Task { await load(reset: true) } }
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                List {
                    ForEach(results.items) { anime in
                        NavigationLink(value: anime.id) { AnimeRow(anime: anime) }
                    }
                    PaginationRow(loading: results.loading, error: results.error,
                                  hasMore: results.nextOffset != nil) { Task { await load() } }
                }
            }
        }
        .navigationTitle("搜索番剧")
        .searchable(text: $input, placement: .toolbar, prompt: "番剧名称")
        .onSubmit(of: .search) {
            let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if term == query, !term.isEmpty {
                Task { await load(reset: true) }
            } else {
                query = term
            }
        }
        .onChange(of: input) { _, value in
            if value.isEmpty { query = "" }
        }
        .task(id: query) { if !query.isEmpty { await load(reset: true) } }
    }

    private func load(reset: Bool = false) async {
        let term = query
        guard !term.isEmpty else { return }
        await results.load(reset: reset) { try await BangumiAPI().search(term, offset: $0) }
    }
}

struct CalendarView: View {
    @State private var days: [AiringDay] = []
    @State private var selected = (Calendar.current.component(.weekday, from: .now) + 5) % 7 + 1
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        Group {
            if loading && days.isEmpty {
                ProgressView("正在读取每日放送…")
            } else if let error, days.isEmpty {
                LoadFailure(message: error) { Task { await load() } }
            } else if days.isEmpty {
                ContentUnavailableView("暂无放送信息", systemImage: "calendar")
            } else {
                VStack(spacing: 0) {
                    Picker("星期", selection: $selected) {
                        ForEach(days) { day in
                            Text(day.weekday.cn).tag(day.id)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding()
                    if let error { Text(error).foregroundStyle(.red).padding(.bottom, 8) }
                    if let items = days.first(where: { $0.id == selected })?.items, !items.isEmpty {
                        List(items) { anime in
                            NavigationLink(value: anime.id) { AnimeRow(anime: anime) }
                        }
                    } else {
                        ContentUnavailableView("当天暂无放送", systemImage: "calendar")
                    }
                }
            }
        }
        .navigationTitle("每日放送")
        .toolbar {
            Button { Task { await load() } } label: { Label("刷新放送", systemImage: "arrow.clockwise") }
                .disabled(loading)
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result = try await BangumiAPI().calendar()
            try Task.checkCancellation()
            days = result
            if !result.contains(where: { $0.id == selected }), let first = result.first {
                selected = first.id
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct AnimeCover: View {
    @AppStorage(CoverImages.mirrorPreferenceKey) private var mirrorEnabled = false
    @State private var image: NSImage?
    @State private var displayedURL: URL?
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 6

    var body: some View {
        let request = CoverImages.Request(url: url, mirrorEnabled: mirrorEnabled)
        Group {
            if let image, displayedURL == url {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "film").font(.title3).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: cornerRadius))
        .accessibilityHidden(true)
        .task(id: request) {
            let loaded = await CoverImages.load(request) { cached in
                image = cached
                displayedURL = request.url
            }
            guard !Task.isCancelled else { return }
            if loaded != nil || displayedURL != request.url {
                image = loaded
                displayedURL = request.url
            }
        }
    }
}

private struct AnimeRow: View {
    let anime: Anime?
    var fallbackID: Int? = nil
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            AnimeCover(url: anime?.cover, width: 34, height: 47)
            VStack(alignment: .leading, spacing: 4) {
                Text(anime?.title ?? "Bangumi #\(fallbackID ?? 0)")
                    .font(.headline)
                    .lineLimit(1)
                if let text = subtitle ?? anime?.airdate, !text.isEmpty {
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let score = anime?.communityScore {
                Label(score.formatted(.number.precision(.fractionLength(1))), systemImage: "star")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct LoadFailure: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("加载失败", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("重试", action: retry).buttonStyle(.borderedProminent)
        }
    }
}

struct PaginationRow: View {
    let loading: Bool
    let error: String?
    let hasMore: Bool
    let load: () -> Void

    var body: some View {
        if loading {
            ProgressView().controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(6)
        } else if let error {
            HStack {
                Text(error).foregroundStyle(.secondary)
                Button("重试", action: load)
            }
        } else if hasMore {
            Button("加载更多", action: load)
                .frame(maxWidth: .infinity)
                .padding(6)
        }
    }
}
