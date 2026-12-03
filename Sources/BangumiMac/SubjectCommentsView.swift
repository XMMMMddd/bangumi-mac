import SwiftUI

struct SubjectCommentsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var results = PagedResults<SubjectComment>()
    let anime: Anime

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bangumi 短评")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(anime.title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            comments
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 470)
        .task { await load() }
    }

    @ViewBuilder
    private var comments: some View {
        if !results.items.isEmpty {
            List {
                ForEach(results.items) { comment in row(comment) }
                PaginationRow(loading: results.loading, error: results.error, hasMore: results.nextOffset != nil) {
                    Task { await load() }
                }
            }
            .listStyle(.inset)
        } else if let error = results.error {
            LoadFailure(message: error) { Task { await load() } }
        } else if results.nextOffset == nil {
            ContentUnavailableView("暂无公开短评", systemImage: "text.bubble")
        } else {
            ProgressView("正在读取短评…")
        }
    }

    private func row(_ comment: SubjectComment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(comment.author).font(.headline).lineLimit(1)
                if let rate = comment.rate, (1...10).contains(rate) {
                    Label("\(rate) / 10", systemImage: "star")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let date = comment.date {
                    Text(date.formatted(.dateTime.year().month().day()))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: comment.comment)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    private func load() async {
        await results.load { offset in
            try await BangumiAPI().subjectComments(for: anime.id, offset: offset)
        }
    }
}
