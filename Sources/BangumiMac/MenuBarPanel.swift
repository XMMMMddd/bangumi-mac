import AppKit
import Observation
import SwiftUI

enum BangumiWindow: String, Codable, Hashable {
    case library

    static let sceneID = "bangumi-library"
}

@MainActor
@Observable
final class WindowNavigation {
    enum Page: Equatable { case sync, pending }
    var requestedPage: Page?
}

struct MenuBarPanel: View {
    static let enabledKey = "showMenuBar"

    @Environment(AccountSession.self) private var account
    @Environment(WatchSync.self) private var watchSync
    @Environment(\.openWindow) private var openWindow
    @AppStorage(WatchSync.enabledKey) private var automaticSync = true
    let navigation: WindowNavigation

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            Divider()
            queueStatus
            latestSync
            Divider()
            Toggle(isOn: $automaticSync) {
                Text("自动点格子").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            HStack {
                Button("打开主窗口") { openMain(showSync: false) }
                Spacer()
                Button(watchSync.needsAttentionCount > 0 ? "待确认" : "同步记录") { openMain(showSync: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(15)
        .frame(width: 300)
        .task {
            watchSync.start(account: account)
            await account.restore()
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 35, height: 35)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bangumi Mac").font(.headline)
                Text(account.user?.nickname ?? (account.busy ? "正在连接账号…" : "未连接 Bangumi"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if account.user == nil && !account.busy {
                SettingsLink { Text("连接账号") }
                    .controlSize(.small)
            }
        }
    }

    private var queueStatus: some View {
        HStack(alignment: .firstTextBaseline) {
            Label("同步队列", systemImage: "tray")
                .foregroundStyle(.secondary)
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(watchSync.items.isEmpty ? "无待同步" : "\(watchSync.items.count) 条待同步")
                    .monospacedDigit()
                if watchSync.needsAttentionCount > 0 {
                    Text("\(watchSync.needsAttentionCount) 条需要处理")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var latestSync: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("最近同步", systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let latest = watchSync.latest {
                Text(latest.title)
                    .fontWeight(.medium)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let episode = latest.episodeLabel { Text(episode).lineLimit(1) }
                    Spacer(minLength: 4)
                    Text(latest.completedAt, format: .dateTime.month().day().hour().minute())
                        .monospacedDigit()
                        .fixedSize()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text("暂无同步记录")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openMain(showSync: Bool) {
        if showSync { navigation.requestedPage = watchSync.needsAttentionCount > 0 ? .pending : .sync }
        openWindow(id: BangumiWindow.sceneID, value: BangumiWindow.library)
        NSApplication.shared.activate()
    }
}

struct MenuBarGlyph: View {
    private static let icon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarTemplate", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    var body: some View {
        if let icon = Self.icon {
            Image(nsImage: icon).accessibilityLabel("Bangumi Mac")
        } else {
            Image(systemName: "film").accessibilityLabel("Bangumi Mac")
        }
    }
}
