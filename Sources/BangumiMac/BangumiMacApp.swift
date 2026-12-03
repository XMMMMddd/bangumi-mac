import AppKit
import SwiftUI

@main
struct BangumiMacApp: App {
    @NSApplicationDelegateAdaptor(BangumiDockDelegate.self) private var dock
    @State private var account = AccountSession()
    @State private var watchSync = WatchSync()
    @State private var followImport = BilibiliFollowImport()
    private let navigation = WindowNavigation()
    @AppStorage(MenuBarPanel.enabledKey) private var menuBarEnabled = true

    var body: some Scene {
        WindowGroup("Bangumi Mac", id: BangumiWindow.sceneID, for: BangumiWindow.self) { _ in
            RootView(navigation: navigation, dock: dock)
                .environment(account)
                .environment(watchSync)
                .environment(followImport)
                .frame(minWidth: 680, minHeight: 470)
                .task {
                    await account.restore()
                }
        } defaultValue: { .library }
        .defaultSize(width: 1020, height: 680)

        Settings {
            AccountSettings()
                .environment(account)
                .navigationTitle("设置")
                .task { await account.restore() }
        }

        MenuBarExtra(isInserted: $menuBarEnabled) {
            MenuBarPanel(navigation: navigation)
                .environment(account)
                .environment(watchSync)
        } label: {
            MenuBarGlyph()
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
private final class BangumiDockDelegate: NSObject, NSApplicationDelegate {
    var openPending: (() -> Bool)?

    func updateBadge(_ count: Int) {
        NSApplication.shared.dockTile.badgeLabel = count == 0 ? nil : (count > 99 ? "99+" : String(count))
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        !(openPending?() ?? false)
    }
}

private enum Destination: Hashable {
    case collection(CollectionStatus)
    case overview, search, calendar, watchSync, pending, followImport
}

private struct RootView: View {
    @Environment(AccountSession.self) private var account
    @Environment(WatchSync.self) private var watchSync
    @Environment(\.openWindow) private var openWindow
    let navigation: WindowNavigation
    let dock: BangumiDockDelegate
    @State private var selection: Destination? = .collection(.watching)
    @State private var path: [Int] = []

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("我的追番") {
                    Label("追番看板", systemImage: "square.grid.2x2").tag(Destination.overview)
                    ForEach(CollectionStatus.allCases) { type in
                        Label(type.title, systemImage: type.icon).tag(Destination.collection(type))
                    }
                }
                Section("发现") {
                    Label("搜索番剧", systemImage: "magnifyingglass").tag(Destination.search)
                    Label("每日放送", systemImage: "calendar").tag(Destination.calendar)
                }
                Section("Chrome") {
                    Label("自动同步", systemImage: "arrow.triangle.2.circlepath").tag(Destination.watchSync)
                    Label("待确认", systemImage: "tray")
                        .badge(watchSync.needsAttentionCount)
                        .tag(Destination.pending)
                    Label("导入 B 站追番", systemImage: "tray.and.arrow.down").tag(Destination.followImport)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 165, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                SettingsLink {
                    Label(account.user?.nickname ?? "连接 Bangumi", systemImage: "person.crop.circle")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    switch selection ?? .collection(.watching) {
                    case .overview:
                        OverviewView { selection = .collection($0) }.id(account.generation)
                    case .collection(let type):
                        CollectionView(type: type).id("\(account.generation)-\(type.rawValue)")
                    case .search: SearchView()
                    case .calendar: CalendarView()
                    case .watchSync: WatchSyncView()
                    case .pending: WatchSyncView(showingConfirmations: true)
                    case .followImport: BilibiliFollowImportView()
                    }
                }
                .navigationDestination(for: Int.self) { id in
                    AnimeDetailView(subjectID: id)
                        .id(account.generation)
                }
            }
        }
        .onChange(of: selection) { _, _ in path.removeAll() }
        .onAppear(perform: connectDock)
        .onChange(of: navigation.requestedPage, initial: true) { _, requested in
            guard let requested else { return }
            path.removeAll()
            selection = requested == .pending ? .pending : .watchSync
            navigation.requestedPage = nil
        }
    }

    private func connectDock() {
        let firstWindow = dock.openPending == nil
        watchSync.attentionChanged = { [weak dock] count in dock?.updateBadge(count) }
        watchSync.start(account: account)
        dock.updateBadge(watchSync.needsAttentionCount)
        let open = openWindow
        dock.openPending = { [weak watchSync, weak navigation] in
            guard let watchSync, watchSync.needsAttentionCount > 0, let navigation else { return false }
            navigation.requestedPage = .pending
            open(id: BangumiWindow.sceneID, value: BangumiWindow.library)
            return true
        }
        if firstWindow, NSApplication.shared.isActive, watchSync.needsAttentionCount > 0 {
            selection = .pending
        }
    }
}
