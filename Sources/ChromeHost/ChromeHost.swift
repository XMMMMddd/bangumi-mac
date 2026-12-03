import AppKit
import CryptoKit
import Foundation

@main
struct ChromeHost {
    private static let hostName = "io.github.xmmmmddd.bangumi_mac"

    private struct Command: Decodable {
        let kind: String
        let version: Int
    }

    private struct Response: Encodable {
        let ok: Bool
    }

    private struct HistoryBatch: Decodable {
        let items: [WatchEvent]
    }

    private struct HistoryResponse: Encodable {
        let ok = true
        let added: Int
    }

    private struct ExtensionManifest: Decodable { let key: String }

    private struct Registration: Encodable {
        let name = ChromeHost.hostName
        let description = "Bangumi Mac playback sync"
        let type = "stdio"
        let path: String
        let allowed_origins: [String]
    }

    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--register" {
            do {
                try register(manifestPath: arguments[2])
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(EXIT_FAILURE)
            }
            return
        }

        let input = FileHandle.standardInput
        do {
            guard let size = try read(4, from: input) else { return }
            let count = size.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            guard (1...1_250_000).contains(count), let body = try read(Int(count), from: input) else {
                reply(false)
                return
            }

            let command = try JSONDecoder().decode(Command.self, from: body)
            guard command.version == 1,
                  count <= 16_384 || command.kind == "follow-list" || (command.kind == "review-history" && count <= 131_072) else {
                reply(false)
                return
            }
            switch command.kind {
            case "ping":
                reply(true)
            case "watched":
                let event = try JSONDecoder().decode(WatchEvent.self, from: body)
                guard event.isSupported, event.version == 1 else { reply(false); return }
                try WatchInbox().add(event)
                wakeApp()
                reply(true)
            case "review-history":
                let batch = try JSONDecoder().decode(HistoryBatch.self, from: body)
                guard (1...90).contains(batch.items.count),
                      batch.items.allSatisfy({ $0.version == 2 && $0.isSupported && $0.historyApproved == nil }) else {
                    reply(false)
                    return
                }
                let inbox = WatchInbox()
                var added = 0
                for item in batch.items where try inbox.addHistory(item) { added += 1 }
                if added > 0 { wakeApp() }
                reply(HistoryResponse(added: added))
            case "follow-list":
                let snapshot = try JSONDecoder().decode(BilibiliFollowSnapshot.self, from: body)
                guard snapshot.isSupported else { reply(false); return }
                try snapshot.save()
                wakeApp()
                reply(true)
            default:
                reply(false)
            }
        } catch {
            reply(false)
        }
    }

    private static func read(_ count: Int, from input: FileHandle) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try input.read(upToCount: count - data.count), !chunk.isEmpty else { return nil }
            data.append(chunk)
        }
        return data
    }

    private static func reply(_ ok: Bool) {
        reply(Response(ok: ok))
    }

    private static func reply(_ response: some Encodable) {
        guard let data = try? JSONEncoder().encode(response) else { return }
        var count = UInt32(data.count)
        let size = withUnsafeBytes(of: &count) { Data($0) }
        try? FileHandle.standardOutput.write(contentsOf: size + data)
    }

    private static var executableURL: URL {
        URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    }

    private static func register(manifestPath: String) throws {
        let manifestFile = URL(fileURLWithPath: manifestPath)
        let extensionManifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(contentsOf: manifestFile))
        guard let key = Data(base64Encoded: extensionManifest.key), !key.isEmpty else {
            throw NSError(domain: "ChromeHost", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "找不到 Chrome 扩展的公钥。"
            ])
        }
        let alphabet = Array("abcdefghijklmnop")
        let id = String(SHA256.hash(data: key).prefix(16).flatMap { byte in
            [alphabet[Int(byte >> 4)], alphabet[Int(byte & 15)]]
        })
        let directory = URL.applicationSupportDirectory
            .appending(path: "Google/Chrome/NativeMessagingHosts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = Registration(path: executableURL.path, allowed_origins: ["chrome-extension://\(id)/"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let url = directory.appending(component: "\(hostName).json")
        try encoder.encode(manifest).write(to: url, options: .atomic)
        print("已注册 Chrome 扩展 \(id)。")
    }

    private static func wakeApp() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.xmmmmddd.bangumi-mac").isEmpty else {
            return
        }
        let app = executableURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", app.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
}
