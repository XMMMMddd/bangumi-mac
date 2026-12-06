import AppKit
import SwiftUI

struct AnimeDetailView: View {
    @Environment(AccountSession.self) private var account
    @Environment(\.openURL) private var openURL
    @State private var anime: Anime?
    @State private var episodes: [Episode] = []
    @State private var collection: AnimeCollection?
    @State private var episodeTypes: [Int: Int] = [:]
    @State private var loading = true
    @State private var collectionReady = false
    @State private var collectionLoading = false
    @State private var progressReady = false
    @State private var collectionRequest = UUID()
    @State private var writing = false
    @State private var completing = false
    @State private var editingReview = false
    @State private var readingComments = false
    @State private var subjectWebsite: SubjectWebsite?
    @State private var discussionEpisode: Episode?
    @State private var contentError: String?
    @State private var episodeError: String?
    @State private var collectionError: String?
    @State private var writeError: String?
    @State private var completionMessage: String?
    @State private var completionError: String?

    let subjectID: Int

    var body: some View {
        Group {
            if let anime {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        header(anime)
                        if let contentError { Text(contentError).foregroundStyle(.red) }
                        if let summary = anime.summary, !summary.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("剧情简介").font(.headline)
                                Text(summary).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        episodeList
                    }
                    .frame(maxWidth: 820, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
            } else if loading {
                ProgressView("正在读取番剧…")
            } else if let contentError {
                LoadFailure(message: contentError) { Task { await loadContent() } }
            }
        }
        .navigationTitle(anime?.title ?? "番剧详情")
        .toolbar {
            Button {
                Task {
                    async let content: Void = loadContent()
                    async let personal: Void = loadCollection()
                    _ = await (content, personal)
                }
            } label: {
                Label("刷新条目", systemImage: "arrow.clockwise")
            }
            .disabled(loading || collectionLoading || writing)
        }
        .task { await loadContent() }
        .task(id: account.collectionEdits.date(forSubject: subjectID)) { await loadCollection() }
        .sheet(isPresented: $editingReview) {
            if let collection {
                ReviewEditor(collection: collection) { edit in await saveReview(edit) }
            }
        }
        .sheet(isPresented: $readingComments) {
            if let anime { SubjectCommentsView(anime: anime) }
        }
        .sheet(item: $subjectWebsite) { website in
            if let anime {
                BangumiWebsiteSheet(
                    title: website == .overview ? "Bangumi 条目" : "作品讨论",
                    subtitle: anime.title,
                    url: website == .overview ? anime.webURL : anime.webURL.appending(component: "board")
                )
            }
        }
        .sheet(item: $discussionEpisode) { episode in
            EpisodeDiscussionView(episode: episode)
        }
    }

    private func header(_ anime: Anime) -> some View {
        HStack(alignment: .top, spacing: 20) {
            AnimeCover(url: anime.cover, width: 128, height: 178)
            VStack(alignment: .leading, spacing: 10) {
                Text(anime.title).font(.largeTitle.bold()).textSelection(.enabled)
                if anime.title != anime.name {
                    Text(anime.name).foregroundStyle(.secondary).textSelection(.enabled)
                }
                let episodeCount = episodes.isEmpty || episodeError != nil ? nil : "\(episodes.count) 集正片"
                let metadata = [anime.airdate, anime.platform, episodeCount]
                    .compactMap { $0 }.filter { !$0.isEmpty }
                if !metadata.isEmpty {
                    Text(metadata.joined(separator: " · ")).foregroundStyle(.secondary)
                }
                if let score = anime.communityScore {
                    Label("Bangumi \(score.formatted(.number.precision(.fractionLength(1))))", systemImage: "star.fill")
                        .font(.subheadline)
                }
                collectionActions
                if let score = collection?.rate, score > 0 {
                    Text("我的评分 \(score) / 10").font(.subheadline)
                }
                if let review = collection?.comment, !review.isEmpty {
                    Text(review).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let error = writeError ?? collectionError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
                HStack(spacing: 14) {
                    Button("Bangumi 条目") { subjectWebsite = .overview }
                        .buttonStyle(.link)
                    Button("看短评") { readingComments = true }
                        .buttonStyle(.link)
                    Button("看讨论") { subjectWebsite = .discussion }
                        .buttonStyle(.link)
                    if let searchURL = anime.bilibiliSearchURL {
                        Button {
                            Task { await openBilibiliSearch(searchURL) }
                        } label: {
                            Label("B 站搜索", systemImage: "magnifyingglass")
                        }
                        .buttonStyle(.link)
                        .help("在浏览器搜索这部动画")
                    }
                }
                .font(.subheadline)
            }
            Spacer(minLength: 0)
        }
    }

    private func openBilibiliSearch(_ url: URL) async {
        let workspace = NSWorkspace.shared
        if let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome"),
           (try? await workspace.open([url], withApplicationAt: chrome, configuration: .init())) != nil {
            return
        }
        openURL(url)
    }

    @ViewBuilder
    private var collectionActions: some View {
        if account.user == nil {
            SettingsLink { Label("连接账号以收藏", systemImage: "person.crop.circle") }
        } else if collectionLoading && !collectionReady {
            ProgressView().controlSize(.small)
        } else if collectionReady {
            HStack {
                Menu {
                    ForEach(CollectionStatus.allCases) { type in
                        Button {
                            Task { await changeStatus(to: type) }
                        } label: {
                            Label(type.title, systemImage: collection?.type == type ? "checkmark" : type.icon)
                        }
                        .disabled(collection?.type == type)
                    }
                } label: {
                    Label(collection?.type.title ?? "加入收藏", systemImage: collection?.type.icon ?? "plus")
                }
                .fixedSize()
                if collection != nil {
                    Button("评分与短评") { editingReview = true }
                }
                if writing { ProgressView().controlSize(.small) }
            }
            .disabled(!canEditCollection)
        }
    }

    @ViewBuilder
    private var episodeList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分集").font(.headline)
                Spacer()
                if progressReady && !episodes.isEmpty {
                    Text("已看 \(episodes.count { episodeTypes[$0.id] == 2 }) / \(episodes.count) 集")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if account.user != nil && !episodes.isEmpty && episodeError == nil {
                    let plan = completionPlan
                    Button {
                        Task { await completeEpisodes() }
                    } label: {
                        Label(completing ? "正在标记…" : "全部看完", systemImage: "checkmark.circle")
                    }
                    .disabled(!canComplete(plan))
                    .help("标记已播出的正片。列表中的正片全部看完后，将作品设为看过。")
                }
            }
            if let completionMessage {
                Text(completionMessage).font(.callout).foregroundStyle(.secondary)
            }
            if let completionError {
                Text(completionError).font(.callout).foregroundStyle(.red)
            }
            if let episodeError {
                Text(episodeError).foregroundStyle(.secondary)
            } else if !episodes.isEmpty {
                VStack(spacing: 0) {
                    ForEach(episodes) { episode in
                        episodeRow(episode)
                        if episode.id != episodes.last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .background(.quaternary.opacity(0.30), in: .rect(cornerRadius: 8))
            } else if loading {
                ProgressView().controlSize(.small)
            } else {
                Text("暂无正片分集。").foregroundStyle(.secondary)
            }
        }
    }

    private var completionPlan: EpisodeCompletion {
        EpisodeCompletion(episodes: episodes, statuses: episodeTypes)
    }

    private func canComplete(_ plan: EpisodeCompletion) -> Bool {
        !loading && episodeError == nil && canEditCollection && (collection == nil || progressReady) &&
            (!plan.episodeIDs.isEmpty || (plan.finishesSubject && collection?.type != .watched))
    }

    private var canEditCollection: Bool {
        account.user != nil && collectionReady && !collectionLoading && !writing
    }

    private func episodeRow(_ episode: Episode) -> some View {
        let watched = episodeTypes[episode.id] == 2
        let number = episode.sort.formatted(.number.grouping(.never))
        return HStack(spacing: 12) {
            if progressReady {
                Button {
                    Task { await changeEpisode(episode, watched: !watched) }
                } label: {
                    Image(systemName: watched ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(watched ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(!canEditCollection)
                .help(watched ? "撤销看过" : "标为看过")
                .accessibilityLabel(watched ? "第 \(number) 集，撤销看过" : "第 \(number) 集，标为看过")
            }
            Text(number)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 28, alignment: .trailing)
            Text(episode.title)
            Spacer()
            if let date = episode.airdate, !date.isEmpty {
                Text(date).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                discussionEpisode = episode
            } label: {
                Image(systemName: "bubble.left").foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.borderless)
            .help("查看分集讨论")
            .accessibilityLabel("第 \(number) 集讨论")
        }
        .padding(.vertical, 8)
    }

    private func loadContent() async {
        loading = true
        contentError = nil
        episodeError = nil
        defer { loading = false }
        let api = BangumiAPI()
        do {
            let value = try await api.anime(subjectID)
            try Task.checkCancellation()
            anime = value
        } catch {
            if !Task.isCancelled { contentError = error.localizedDescription }
            return
        }

        do {
            let values = try await api.episodes(for: subjectID)
            try Task.checkCancellation()
            episodes = values
        } catch {
            if !Task.isCancelled { episodeError = error.localizedDescription }
        }
    }

    private func loadCollection() async {
        guard let user = account.user, !Task.isCancelled else { return }
        let api = account.api
        let generation = account.generation
        let editedAt = account.collectionEdits.date(forSubject: subjectID)
        let request = UUID()
        collectionRequest = request
        collectionLoading = true
        collectionError = nil
        var didReadCollection = false
        defer { if collectionRequest == request { collectionLoading = false } }

        func isCurrent() -> Bool {
            collectionRequest == request && account.generation == generation &&
                account.collectionEdits.date(forSubject: subjectID) == editedAt && !Task.isCancelled
        }

        do {
            let item = try await api.collection(for: user, subjectID: subjectID)
            guard isCurrent() else { return }
            collection = item
            didReadCollection = true
            collectionReady = true
            if item == nil {
                episodeTypes = [:]
                progressReady = false
            } else {
                let values = try await api.episodeCollections(for: subjectID)
                guard isCurrent() else { return }
                episodeTypes = values
                progressReady = true
            }
        } catch {
            guard isCurrent() else { return }
            collectionReady = didReadCollection
            progressReady = false
            collectionError = error.localizedDescription
        }
    }

    private func changeStatus(to type: CollectionStatus) async {
        let previous = collection?.type
        guard canEditCollection, previous != type else { return }
        writing = true
        writeError = nil
        defer { writing = false }
        let generation = account.generation
        do {
            try await account.api.save(CollectionEdit(type: type), subjectID: subjectID, creating: previous == nil)
            account.collectionChanged(subjectID: subjectID, categories: Set([previous, type].compactMap { $0 }), in: generation)
        } catch {
            writeError = error.localizedDescription
        }
    }

    private func changeEpisode(_ episode: Episode, watched: Bool) async {
        guard canEditCollection, progressReady, let status = collection?.type else { return }
        writing = true
        writeError = nil
        completionMessage = nil
        completionError = nil
        defer { writing = false }
        let generation = account.generation
        do {
            try await account.api.setEpisodeWatched(watched, episodeID: episode.id)
            guard account.generation == generation else { return }
            let progress = episodeProgressUpdate([episode.id: watched])
            account.collectionChanged(subjectID: subjectID, categories: [status], progress: progress, in: generation)
            episodeTypes[episode.id] = watched ? 2 : 0
        } catch {
            writeError = error.localizedDescription
        }
    }

    private func completeEpisodes() async {
        let plan = completionPlan
        guard let user = account.user, canComplete(plan) else { return }
        writing = true
        completing = true
        completionMessage = nil
        completionError = nil
        defer { writing = false; completing = false }
        let generation = account.generation
        do {
            try await account.api.completeEpisodes(plan.episodeIDs, subjectID: subjectID, user: user,
                                                   finish: plan.finishesSubject) {
                account.generation == generation && !Task.isCancelled
            } onChange: { categories, completed in
                let changes = Dictionary(uniqueKeysWithValues: completed.map { ($0, true) })
                let progress = completed.isEmpty ? nil : episodeProgressUpdate(changes)
                account.collectionChanged(subjectID: subjectID, categories: categories, progress: progress, in: generation)
            }
            guard account.generation == generation, !Task.isCancelled else { return }
            for id in plan.episodeIDs { episodeTypes[id] = 2 }
            completionMessage = plan.finishesSubject ? "已标为看过。" : "已标记 \(plan.episodeIDs.count) 集。"
        } catch {
            guard account.generation == generation, !Task.isCancelled else { return }
            completionError = "标记未完成。\(error.localizedDescription) 请核对分集后重试。"
        }
    }

    private func episodeProgressUpdate(_ changes: [Int: Bool]) -> EpisodeProgressUpdate {
        EpisodeProgressUpdate(watchedIDs: Set(episodeTypes.compactMap { $0.value == 2 ? $0.key : nil }), changes: changes)
    }

    private func saveReview(_ edit: CollectionEdit) async -> String? {
        guard canEditCollection, let status = collection?.type else {
            return "请先连接账号并收藏这部番剧。"
        }
        writing = true
        writeError = nil
        defer { writing = false }
        let generation = account.generation
        do {
            try await account.api.save(edit, subjectID: subjectID)
            account.collectionChanged(subjectID: subjectID, categories: [status], in: generation)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

private struct ReviewEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rating: Int
    @State private var review: String
    @State private var privateCollection: Bool
    @State private var saving = false
    @State private var error: String?
    let collection: AnimeCollection
    let save: (CollectionEdit) async -> String?

    init(collection: AnimeCollection, save: @escaping (CollectionEdit) async -> String?) {
        self.collection = collection
        self.save = save
        _rating = State(initialValue: collection.rate)
        _review = State(initialValue: collection.comment ?? "")
        _privateCollection = State(initialValue: collection.private)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("评分与短评").font(.title2.bold())
            Picker("评分", selection: $rating) {
                Text("未评分").tag(0)
                ForEach(1...10, id: \.self) { score in Text("\(score) / 10").tag(score) }
            }
            Text("短评").font(.subheadline)
            TextEditor(text: $review)
                .accessibilityLabel("短评")
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 110)
                .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 6))
            Toggle("将此收藏设为仅自己可见", isOn: $privateCollection)
            if let error { Text(error).foregroundStyle(.red) }

            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }
                    .disabled(saving)
                Button("保存") { Task { await submit() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || !hasChanges)
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(saving)
    }

    private var hasChanges: Bool {
        rating != collection.rate || review != (collection.comment ?? "") || privateCollection != collection.private
    }

    private func submit() async {
        guard !saving, hasChanges else { return }
        saving = true
        error = await save(CollectionEdit(
            rate: rating == collection.rate ? nil : rating,
            comment: review == (collection.comment ?? "") ? nil : review,
            private: privateCollection == collection.private ? nil : privateCollection
        ))
        saving = false
        if error == nil { dismiss() }
    }
}

private enum SubjectWebsite: String, Identifiable {
    case overview, discussion

    var id: Self { self }
}
