import Foundation

struct BilibiliFollowSnapshot: Codable, Sendable {
    struct Item: Codable, Identifiable, Sendable {
        enum Status: Int, Codable, Sendable {
            case wished = 1, watching = 2, watched = 3
        }

        let seasonID: Int
        let mediaID: Int?
        let title: String
        let status: Status

        var id: Int { seasonID }
    }

    let id: UUID
    let userID: Int
    let items: [Item]

    var isSupported: Bool {
        userID > 0 && items.count <= 2000 && Set(items.map(\.id)).count == items.count &&
            items.allSatisfy { $0.seasonID > 0 && ($0.mediaID ?? 1) > 0 &&
                !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.title.utf8.count <= 480 }
    }

    private static let folder = URL.applicationSupportDirectory
        .appending(path: "io.github.xmmmmddd.bangumi-mac/Follow Import", directoryHint: .isDirectory)
    static let location = folder.appending(component: "bilibili.json")

    func save() throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: Self.location, options: .atomic)
    }

    static func load() throws -> Self? {
        do {
            let snapshot = try JSONDecoder().decode(Self.self, from: Data(contentsOf: location))
            guard snapshot.isSupported else { throw CocoaError(.fileReadCorruptFile) }
            return snapshot
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }
}
