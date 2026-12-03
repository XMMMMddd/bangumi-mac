import AppKit
import SwiftUI

struct BilibiliFollowImportView: View {
    @Environment(AccountSession.self) private var account
    @Environment(BilibiliFollowImport.self) private var importer
    @State private var editing: BilibiliFollowImport.Row?
    @State private var confirmsImport = false

    var body: some View {
        Group {
            if let snapshot = importer.snapshot, importer.isPrepared(for: account) {
                preview(snapshot)
            } else if account.busy || importer.busy {
                ProgressView(importer.progress ?? "正在读取…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = importer.error {
                ContentUnavailableView("无法预览追番", systemImage: "exclamationmark.triangle",
                    description: Text(error))
            } else if importer.snapshot != nil, account.user == nil {
                ContentUnavailableView {
                    Label("连接 Bangumi", systemImage: "person.crop.circle")
                } description: {
                    Text("连接账号后查看导入预览。")
                } actions: {
                    SettingsLink { Text("打开设置") }
                }
            } else {
                ContentUnavailableView("尚未收到追番列表", systemImage: "tray.and.arrow.down",
                    description: Text("在 Chrome 打开自己的 B 站「追番追剧」页，点 Bangumi Mac 扩展里的「读取全部 B 站追番」。"))
            }
        }
        .navigationTitle("导入 B 站追番")
        .toolbar {
            Button { Task { await importer.prepare(account: account, force: true) } } label: {
                Label("重新读取", systemImage: "arrow.clockwise")
            }
            .disabled(importer.busy)
        }
        .task(id: account.generation) { await importer.prepare(account: account) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await importer.prepare(account: account) }
        }
        .sheet(item: $editing) { row in
            FollowMatchSheet(row: row) { anime in importer.select(anime, for: row, account: account) }
        }
        .alert("导入 \(importer.preview.additions.count) 部到 Bangumi？", isPresented: $confirmsImport) {
            Button("导入") { Task { await importer.apply(account: account) } }
            Button("取消", role: .cancel) { }
        } message: {
            Text("导入到 \(account.user?.nickname ?? "当前账号") 的收藏。新增条目为私密收藏，已有收藏和逐集进度会保留。")
        }
    }

    private func preview(_ snapshot: BilibiliFollowSnapshot) -> some View {
        let preview = importer.preview
        let additions = preview.additions.count
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("B 站追番 \(snapshot.items.count) 部").font(.headline)
                Text("\(additions) 部可导入 · \(preview.existing.count) 条已收藏 · \(preview.unresolved.count) 条待确认")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("导入 \(additions) 部") { confirmsImport = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(importer.busy || additions == 0)
            }
            .padding(14)
            if let progress = importer.progress {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.callout)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
            if let error = importer.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], 14)
            }
            Divider()
            if snapshot.items.isEmpty {
                ContentUnavailableView("B 站追番列表为空", systemImage: "tray")
            } else {
                List {
                    if !preview.unresolved.isEmpty {
                        Section("待确认 · \(preview.unresolved.count)") {
                            ForEach(preview.unresolved) { row in
                                let conflicts = row.target.map { preview.conflicting.contains($0.id) } ?? false
                                item(row, note: conflicts ? "多个 B 站条目指向同一收藏，状态不同" : "请选择对应 Bangumi 条目")
                            }
                        }
                    }
                    if !preview.ready.isEmpty {
                        Section("可导入 · \(additions)") {
                            ForEach(preview.ready) { row in item(row) }
                        }
                    }
                    if !preview.imported.isEmpty {
                        Section("本次已导入 · \(importer.imported.count)") {
                            ForEach(preview.imported) { row in item(row) }
                        }
                    }
                    if !preview.existing.isEmpty {
                        Section("已有收藏 · \(preview.existing.count)") {
                            ForEach(preview.existing) { row in
                                let status = row.target.flatMap { importer.existing[$0.id] }
                                item(row, note: status.map { "Bangumi 当前为\($0.title)" }, editable: false)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func item(_ row: BilibiliFollowImport.Row, note: String? = nil, editable: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Link(row.source.title, destination: URL(string: "https://www.bilibili.com/bangumi/play/ss\(row.id)")!)
                    .font(.headline)
                if let target = row.target {
                    Link(target.title, destination: target.url).font(.subheadline)
                }
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Label(row.status.title, systemImage: row.status.icon)
                .foregroundStyle(.secondary)
            if editable, note != nil {
                Button("选择条目") { editing = row }.disabled(importer.busy)
            }
        }
        .padding(.vertical, 3)
        .contextMenu {
            if editable {
                Button("更换 Bangumi 条目") { editing = row }.disabled(importer.busy)
            }
        }
    }
}

private struct FollowMatchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [Anime] = []
    @State private var selection: Int?
    @State private var busy = false
    @State private var error: String?
    let row: BilibiliFollowImport.Row
    let onSelect: (Anime) -> Void

    init(row: BilibiliFollowImport.Row, onSelect: @escaping (Anime) -> Void) {
        self.row = row
        self.onSelect = onSelect
        _query = State(initialValue: row.source.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.source.title).font(.headline)
            HStack {
                TextField("番名、Bangumi 条目链接或 ID", text: $query)
                    .onSubmit { Task { await search() } }
                Button("搜索") { Task { await search() } }.disabled(busy)
                if busy { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            List(results, selection: $selection) { anime in
                VStack(alignment: .leading, spacing: 3) {
                    Text(anime.title)
                    Text([anime.name, anime.airdate].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .tag(anime.id)
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button("确认条目") {
                    if let anime = results.first(where: { $0.id == selection }) {
                        onSelect(anime)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || selection == nil)
            }
        }
        .padding(16)
        .frame(width: 490, height: 400)
        .task { await search() }
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        busy = true
        defer { busy = false }
        selection = nil
        error = nil
        results = []
        do {
            let api = BangumiAPI()
            if let id = Anime.subjectID(from: text) {
                let anime = try await api.anime(id)
                if anime.type == 2 { results = [anime]; selection = id }
            } else {
                results = try await api.search(text).data.filter { $0.type == 2 }
            }
            if results.isEmpty { error = "未找到动画条目。" }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
