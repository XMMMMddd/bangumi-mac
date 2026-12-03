import AppKit
import Foundation

enum CoverImages {
    static let mirrorPreferenceKey = "coverImageMirrorEnabled"

    private static let cache = CoverDiskCache(directory: URL.cachesDirectory
        .appending(path: "io.github.xmmmmddd.bangumi-mac/Covers", directoryHint: .isDirectory))

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 0)
        return URLSession(configuration: configuration)
    }()

    struct Request: Equatable {
        let url: URL?
        let mirrorEnabled: Bool

        var urls: [URL] {
            guard let url, var origin = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  origin.user == nil, origin.password == nil else { return [] }

            let isBangumiArtwork = origin.host?.lowercased() == "lain.bgm.tv" && origin.port == nil
            if isBangumiArtwork && origin.scheme == "http" { origin.scheme = "https" }
            origin.fragment = nil
            guard origin.scheme == "https", let original = origin.url else { return [] }

            // The proxy only receives the public CDN path for Bangumi covers.
            guard mirrorEnabled, isBangumiArtwork, origin.query == nil,
                  origin.path.contains("/pic/cover/") else { return [original] }
            var mirror = URLComponents()
            mirror.scheme = "https"
            mirror.host = "wsrv.nl"
            mirror.path = "/"
            mirror.queryItems = [URLQueryItem(name: "url", value: original.absoluteString)]
            guard let mirrorURL = mirror.url else { return [original] }
            return [mirrorURL, original]
        }
    }

    @MainActor
    static func load(_ request: Request, session: URLSession = session,
                     cache: CoverDiskCache = cache, onCached: (NSImage) -> Void) async -> NSImage? {
        let urls = request.urls
        guard let origin = urls.last, !Task.isCancelled else { return nil }

        let entry = await cache.entry(for: origin)
        guard !Task.isCancelled else { return nil }
        let cachedImage = entry.flatMap { image(from: $0.data) }
        if entry?.isFresh == true, let cachedImage { return cachedImage }
        if let cachedImage { onCached(cachedImage) }

        for url in urls {
            guard !Task.isCancelled else { return nil }
            guard let (data, response) = try? await session.data(from: url),
                  !Task.isCancelled,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let image = image(from: data) else { continue }
            await cache.store(data, for: origin)
            return image
        }
        return Task.isCancelled ? nil : cachedImage
    }

    @MainActor
    private static func image(from data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return image
    }
}
