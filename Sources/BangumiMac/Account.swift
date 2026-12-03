import AppKit
import CryptoKit
import Foundation
import Observation
import Security
import ServiceManagement
import SwiftUI

private actor TokenKeychain {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法访问系统钥匙串（\(status)）。" }

        var requiresAuthorization: Bool {
            status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecUserCanceled
        }
    }

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.xmmmmddd.bangumi-mac",
         kSecAttrAccount as String: "bangumi-access-token"]
    }

    func read(allowPrompt: Bool) throws -> String? {
        if allowPrompt { return try readItem() }
        // Existing accounts use the file-based keychain, which can show its own ACL prompts.
        var interactionAllowed = DarwinBoolean(false)
        let previous = SecKeychainGetUserInteractionAllowed(&interactionAllowed)
        guard previous == errSecSuccess else { throw Failure(status: previous) }
        let status = SecKeychainSetUserInteractionAllowed(false)
        guard status == errSecSuccess else { throw Failure(status: status) }
        defer { SecKeychainSetUserInteractionAllowed(interactionAllowed.boolValue) }
        return try readItem()
    }

    private func readItem() throws -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw Failure(status: errSecDecode)
        }
        return token
    }

    func save(_ token: String) throws {
        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            let attributes = item.merging(value) { _, new in new }
            let added = SecItemAdd(attributes as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure(status: added) }
        } else if status != errSecSuccess {
            throw Failure(status: status)
        }
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

@MainActor
@Observable
final class AccountSession {
    private struct SavedProfile: Codable {
        let tokenDigest: Data
        let user: BangumiUser
    }

    private static let savedProfileKey = "account.cachedProfile"
    private(set) var user: BangumiUser?
    private(set) var busy = false
    private(set) var error: String?
    private(set) var needsKeychainAuthorization = false
    private(set) var generation = 0
    private(set) var collectionRevision = 0
    private var restored = false
    private var token: String?
    private let keychain = TokenKeychain()

    var api: BangumiAPI { BangumiAPI(token: token) }
    var collectionEditedAt: Date {
        guard let user else { return .distantPast }
        return UserDefaults.standard.object(forKey: collectionEditKey(user)) as? Date ?? .distantPast
    }

    func restore(allowKeychainPrompt: Bool = false) async {
        guard !busy, !restored || (allowKeychainPrompt && needsKeychainAuthorization) else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let saved = try await keychain.read(allowPrompt: allowKeychainPrompt)
            try Task.checkCancellation()
            needsKeychainAuthorization = false
            if let saved {
                let digest = tokenDigest(saved)
                if let data = UserDefaults.standard.data(forKey: Self.savedProfileKey),
                   let profile = try? JSONDecoder().decode(SavedProfile.self, from: data),
                   profile.tokenDigest == digest, user == nil {
                    activate(profile.user, token: saved)
                }
                let profile = try await BangumiAPI(token: saved).user()
                if user?.username == profile.username, token == saved {
                    user = profile
                    error = nil
                } else {
                    activate(profile, token: saved)
                }
                saveProfile(profile, digest: digest)
            }
            restored = true
        } catch {
            if Task.isCancelled { return }
            if let failure = error as? TokenKeychain.Failure, failure.requiresAuthorization {
                needsKeychainAuthorization = true
                restored = true
                return
            }
            if case BangumiAPI.Failure.http(401) = error {
                UserDefaults.standard.removeObject(forKey: Self.savedProfileKey)
                if user != nil { activate(nil, token: nil) }
            }
            restored = true
            self.error = error.localizedDescription
        }
    }

    func connect(_ token: String) async -> Bool {
        guard !busy else { return false }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let profile = try await BangumiAPI(token: token).user()
            try Task.checkCancellation()
            try await keychain.save(token)
            saveProfile(profile, digest: tokenDigest(token))
            activate(profile, token: token)
            return true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
            return false
        }
    }

    func disconnect() async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await keychain.remove()
            UserDefaults.standard.removeObject(forKey: Self.savedProfileKey)
            activate(nil, token: nil)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func collectionChanged(in generation: Int) {
        guard self.generation == generation, let user else { return }
        UserDefaults.standard.set(Date.now, forKey: collectionEditKey(user))
        collectionRevision += 1
    }

    private func collectionEditKey(_ user: BangumiUser) -> String { "collection.lastEdit.\(user.username)" }

    private func tokenDigest(_ token: String) -> Data { Data(SHA256.hash(data: Data(token.utf8))) }

    private func saveProfile(_ user: BangumiUser, digest: Data) {
        let profile = SavedProfile(tokenDigest: digest, user: user)
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: Self.savedProfileKey)
        }
    }

    private func activate(_ user: BangumiUser?, token: String?) {
        self.user = user
        self.token = token
        error = nil
        needsKeychainAuthorization = false
        generation += 1
    }
}

struct AccountSettings: View {
    @Environment(AccountSession.self) private var account
    @AppStorage(CoverImages.mirrorPreferenceKey) private var mirrorEnabled = false
    @AppStorage(WatchSync.enabledKey) private var syncEnabled = true
    @AppStorage(WatchSync.autoAddKey) private var autoAdd = WatchSync.defaultAutoAdd
    @AppStorage(MenuBarPanel.enabledKey) private var menuBarEnabled = true
    @State private var token = ""
    @State private var registeringChrome = false
    @State private var chromeRegistrationMessage: String?
    @State private var loginItemStatus = SMAppService.Status.notRegistered
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("通用") {
                Toggle("登录 macOS 时启动", isOn: Binding(
                    get: { loginItemStatus == .enabled || loginItemStatus == .requiresApproval },
                    set: updateLoginItem
                ))
                if loginItemStatus == .requiresApproval {
                    Text("请在系统设置的「登录项与扩展」中允许 Bangumi Mac 启动。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("打开系统登录项") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginItemError {
                    Text(loginItemError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Bangumi 账号") {
                if let user = account.user {
                    LabeledContent("当前账号", value: "\(user.nickname) (@\(user.username))")
                    Button("退出登录", role: .destructive) { Task { await account.disconnect() } }
                        .disabled(account.busy)
                } else {
                    if account.needsKeychainAuthorization {
                        Button("授权读取已保存的令牌") {
                            Task { await account.restore(allowKeychainPrompt: true) }
                        }
                        .disabled(account.busy)
                        Text("macOS 需要授权才能恢复 Bangumi 登录。若出现「始终允许」，可用它记住当前版本。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    SecureField("访问令牌", text: $token)
                        .onSubmit(connect)
                    Link("在 Bangumi 创建访问令牌", destination: URL(string: "https://next.bgm.tv/demo/access-token/create")!)
                    Button("连接账号", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(account.busy || trimmedToken.isEmpty)
                }
                if account.busy { ProgressView().controlSize(.small) }
                if let error = account.error {
                    Text(error).foregroundStyle(.red)
                }
            }
            Section("封面图片") {
                Toggle("使用图片镜像", isOn: $mirrorEnabled)
                Text("通过 wsrv.nl 加载 Bangumi 封面。失败时自动尝试原图。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Chrome 自动同步") {
                Toggle("自动标记看过", isOn: $syncEnabled)
                Toggle("未收藏的番剧自动加入在看", isOn: $autoAdd).disabled(!syncEnabled)
                Button("注册并复制扩展路径") { Task { await registerChrome() } }
                    .disabled(registeringChrome)
                if let chromeRegistrationMessage {
                    Text(chromeRegistrationMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("菜单栏") {
                Toggle("显示菜单栏图标", isOn: $menuBarEnabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 560)
        .padding(12)
        .onAppear { loginItemStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItemStatus = SMAppService.mainApp.status
        }
    }

    private var trimmedToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func connect() {
        let value = trimmedToken
        guard !value.isEmpty, !account.busy else { return }
        Task { if await account.connect(value) { token = "" } }
    }

    private func updateLoginItem(_ enabled: Bool) {
        let service = SMAppService.mainApp
        loginItemError = nil
        defer { loginItemStatus = service.status }
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            if service.status != .requiresApproval {
                loginItemError = "无法更新登录启动设置。\(error.localizedDescription)"
            }
        }
    }

    private func registerChrome() async {
        guard !registeringChrome, let resources = Bundle.main.resourceURL else { return }
        registeringChrome = true
        chromeRegistrationMessage = nil
        defer { registeringChrome = false }
        let folder = resources.appending(path: "ChromeExtension", directoryHint: .isDirectory)
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/BangumiMacChromeHost")
        let manifest = folder.appending(component: "manifest.json")
        do {
            let registered = try await Task.detached {
                let process = Process()
                process.executableURL = helper
                process.arguments = ["--register", manifest.path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            }.value
            if registered {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.path, forType: .string)
                chromeRegistrationMessage = "已复制路径。在 Chrome 扩展页启用开发者模式，点「加载已解压的扩展程序」，按 ⌘⇧G 并粘贴路径。"
            } else {
                chromeRegistrationMessage = "注册失败，请从「应用程序」打开 Bangumi Mac 后重试。"
            }
        } catch {
            chromeRegistrationMessage = "注册失败。\(error.localizedDescription)"
        }
    }
}
