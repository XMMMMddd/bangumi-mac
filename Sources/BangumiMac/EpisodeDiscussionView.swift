import SwiftUI

struct EpisodeDiscussionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [EpisodeComment] = []
    @State private var loading = true
    @State private var error: String?
    @State private var webPage: BangumiWebPage?
    @State private var showingWebsite = false

    let episode: Episode

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("分集讨论")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("第 \(episode.sort.formatted(.number.grouping(.never))) 集 · \(episode.title)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            ZStack {
                discussion
                    .opacity(showingWebsite ? 0 : 1)
                    .allowsHitTesting(!showingWebsite)
                    .accessibilityHidden(showingWebsite)
                if let webPage {
                    BangumiWebContent(page: webPage)
                        .opacity(showingWebsite ? 1 : 0)
                        .allowsHitTesting(showingWebsite)
                        .accessibilityHidden(!showingWebsite)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            actions
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: 820, height: 600)
        .task { await load() }
    }

    @ViewBuilder
    private var discussion: some View {
        if !comments.isEmpty {
            List(comments) { comment in
                VStack(alignment: .leading, spacing: 12) {
                    row(comment, canReply: comment.canReply)
                    ForEach(comment.visibleReplies) { reply in
                        Divider()
                        row(reply, canReply: false)
                            .padding(.leading, 16)
                    }
                }
                .padding(.vertical, 8)
            }
            .listStyle(.inset)
        } else if loading {
            ProgressView("正在读取讨论…")
        } else if let error {
            LoadFailure(message: error) { Task { await load() } }
        } else {
            ContentUnavailableView("暂无讨论", systemImage: "bubble.left")
        }
    }

    private func row(_ comment: EpisodeComment, canReply: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(comment.author).font(.headline).lineLimit(1)
                Spacer(minLength: 4)
                if let date = comment.date {
                    Text(date.formatted(.dateTime.year().month().day()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if canReply {
                    Button("回复") { openDiscussion(at: "post_\(comment.id)") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("回复 \(comment.author)")
                }
            }
            if comment.content.isEmpty {
                Text("原评论已隐藏").foregroundStyle(.secondary)
            } else if comment.isFolded {
                DisclosureGroup("查看已折叠的评论") {
                    commentText(comment.content)
                }
            } else {
                commentText(comment.content)
            }
        }
    }

    private func commentText(_ content: String) -> some View {
        Text(verbatim: content)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if showingWebsite {
                Button("返回讨论列表") {
                    showingWebsite = false
                    Task { await load() }
                }
                Text("首次发言时，请在网页中登录 Bangumi。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("回到本集网页") { openDiscussion() }
            } else {
                if let error, !comments.isEmpty {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await load() }
                } label: {
                    Label("刷新讨论", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .disabled(loading)
                .help("刷新讨论")
                Button {
                    if webPage == nil { openDiscussion() }
                    showingWebsite = true
                } label: {
                    Label("发表评论", systemImage: "square.and.pencil")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func openDiscussion(at fragment: String = "comment_list") {
        var address = URLComponents(url: episode.webURL, resolvingAgainstBaseURL: false)
        address?.fragment = fragment
        webPage = BangumiWebPage(url: address?.url ?? episode.webURL)
        showingWebsite = true
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let result = try await BangumiAPI().episodeComments(for: episode.id)
            try Task.checkCancellation()
            comments = result.filter { !$0.content.isEmpty || !$0.visibleReplies.isEmpty }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

