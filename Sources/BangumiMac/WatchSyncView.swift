import SwiftUI

struct WatchSyncView: View {
    @Environment(AccountSession.self) private var account
    @Environment(WatchSync.self) private var sync
    @AppStorage(WatchSync.enabledKey) private var enabled = true
    @State private var correction: WatchSync.Item?
    let showingConfirmations: Bool

    init(showingConfirmations: Bool = false) {
        self.showingConfirmations = showingConfirmations
    }

    private var visibleItems: [WatchSync.Item] {
        sync.items.filter { $0.stage.needsAttention == showingConfirmations }
    }

    private var visibleRecent: [WatchSync.Item] { showingConfirmations ? [] : sync.recent }

    var body: some View {
        Group {
            if visibleItems.isEmpty && visibleRecent.isEmpty {
                if showingConfirmations {
                    ContentUnavailableView("没有待确认的记录", systemImage: "checkmark.circle",
                        description: Text("需要核对的 B 站历史和分集会出现在这里。"))
                } else {
                    ContentUnavailableView("暂无观看记录", systemImage: "checkmark.circle",
                        description: Text("B 站正片的累计播放达到 Chrome 扩展设定的比例后，记录会出现在这里。"))
                }
            } else {
                List {
                    if !visibleItems.isEmpty {
                        Section(showingConfirmations ? "观看记录" : "待同步") {
                            ForEach(visibleItems) { item in
                                HStack {
                                    row(item)
                                    Spacer()
                                    switch item.stage {
                                    case .needsHistoryConfirmation:
                                        Button("确认看过") { Task { await sync.confirmHistory(item, account: account) } }
                                            .disabled(account.user == nil)
                                    case .needsMatch:
                                        Button("确认分集") { correction = item }
                                            .disabled(account.user == nil)
                                    case .needsCollection:
                                        Button("加入在看并同步") { Task { await sync.collectAndSync(item, account: account) } }
                                            .disabled(account.user == nil)
                                    case .retry:
                                        Button("重试") { Task { await sync.retry(item, account: account) } }
                                            .disabled(account.user == nil)
                                    case .examining:
                                        ProgressView().controlSize(.small)
                                    default:
                                        EmptyView()
                                    }
                                    if case .examining = item.stage {
                                    } else {
                                        Button { sync.ignore(item) } label: { Image(systemName: "xmark.circle") }
                                            .buttonStyle(.borderless)
                                            .help("忽略这条记录")
                                            .accessibilityLabel("忽略这条记录")
                                    }
                                }
                            }
                        }
                    }
                    if !visibleRecent.isEmpty {
                        Section("最近同步") {
                            ForEach(visibleRecent) { item in row(item) }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if account.user == nil || !enabled || sync.actionError != nil {
                let message = sync.actionError ?? (account.user == nil ? "连接 Bangumi 后开始同步。" : "自动点格子已暂停。")
                HStack {
                    Text(message).font(.callout)
                    Spacer()
                    SettingsLink { Text("打开设置") }
                }
                .padding(12)
                .background(.bar)
            }
        }
        .navigationTitle(showingConfirmations ? "待确认" : "自动同步")
        .toolbar {
            Button { Task { await sync.retry(account: account) } } label: {
                Label("重新检查", systemImage: "arrow.clockwise")
            }
        }
        .sheet(item: $correction) { item in
            if case .needsMatch(let candidates) = item.stage {
                WatchMatchEditor(item: item, candidates: candidates)
            }
        }
    }

    private func row(_ item: WatchSync.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let url = item.event.sourceURL {
                Link(item.title, destination: url).font(.headline)
            }
            if let episodeLabel = item.episodeLabel, !episodeLabel.isEmpty {
                Text(episodeLabel).font(.subheadline)
            }
            if let history = item.event.history {
                Text(historySummary(history)).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.stage.message).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func historySummary(_ history: WatchEvent.History) -> String {
        let source = history.mobile ? "B 站手机历史" : "B 站观看历史"
        if history.completed { return "\(source) · B 站显示已看完" }
        guard let position = history.position else { return source }
        let time = Duration.seconds(position).formatted(.time(pattern: .minuteSecond))
        return "\(source) · 断点 \(time)"
    }
}

private struct WatchMatchEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AccountSession.self) private var account
    @Environment(WatchSync.self) private var sync
    @State private var subject = ""
    @State private var selectedEpisode: Int?
    @State private var series: Anime?
    @State private var episodes: [Episode] = []
    @State private var remember = true
    @State private var busy = false
    @State private var error: String?
    let item: WatchSync.Item
    let candidates: [Anime]

    var body: some View {
        Form {
            Section("对应 Bangumi 分集") {
                Text(item.title).font(.headline)
                if !candidates.isEmpty {
                    Menu("从搜索结果选择") {
                        ForEach(candidates.prefix(12)) { anime in
                            Button(anime.airdate.map { "\(anime.title) (\($0))" } ?? anime.title) {
                                subject = String(anime.id)
                                Task { await loadSubject() }
                            }
                        }
                    }
                    .disabled(busy)
                }
                HStack {
                    TextField("Bangumi 条目 ID 或链接", text: $subject)
                        .disabled(busy)
                        .onSubmit { Task { await loadSubject() } }
                    Button("读取分集") { Task { await loadSubject() } }
                        .disabled(subjectID == nil || busy)
                }
                if let series, series.id == subjectID, !episodes.isEmpty {
                    Picker(series.title, selection: $selectedEpisode) {
                        Text("选择对应分集").tag(Int?.none)
                        ForEach(episodes) { episode in
                            Text("\(episode.sort.formatted(.number.grouping(.never))) · \(episode.title)")
                                .tag(Optional(episode.id))
                        }
                    }
                    Toggle("记住这集的对应关系", isOn: $remember)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }.disabled(busy)
                Button("确认并同步", action: confirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || selectedEpisode == nil || series?.id != subjectID || account.user == nil)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .padding(12)
        .interactiveDismissDisabled(busy)
    }

    private var subjectID: Int? {
        Anime.subjectID(from: subject)
    }

    private func loadSubject() async {
        guard let subjectID, !busy else { return }
        busy = true
        error = nil
        selectedEpisode = nil
        defer { busy = false }
        do {
            let api = BangumiAPI()
            let value = try await api.anime(subjectID)
            guard value.type == 2 else { error = "请选择动画条目。"; return }
            let list = try await api.episodes(for: subjectID)
            series = value
            episodes = list
            if let details = item.episode {
                selectedEpisode = EpisodeAlignment.target(for: item.sourceEpisodeID, in: details.parts,
                                                          episodes: list, confirmed: [:])?.id
            }
            if list.isEmpty { error = "这个条目没有正片分集。" }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func confirm() {
        guard let id = subjectID, id == series?.id, let selectedEpisode,
              episodes.contains(where: { $0.id == selectedEpisode }) else { return }
        busy = true
        Task {
            await sync.confirm(item, subjectID: id, episodeID: selectedEpisode, remember: remember, account: account)
            busy = false
            dismiss()
        }
    }
}
