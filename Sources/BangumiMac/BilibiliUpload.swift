import Foundation

struct BilibiliUpload: Decodable {
    struct Response: Decodable {
        let code: Int
        let data: BilibiliUpload?
    }

    struct Part: Decodable {
        let cid: Int
        let page: Int
        let part: String
        let duration: Double
    }

    let aid: Int
    let bvid: String
    let title: String
    let pages: [Part]

    func episode(for part: Part) -> BilibiliEpisode {
        let title = title.folding(options: .widthInsensitive, locale: nil)
        let partLabel = part.part.folding(options: .widthInsensitive, locale: nil)
        let bracketed = Self.capture(#"[【〖「『《\[]([^】〗」』》\]]{2,})[】〗」』》\]]"#, in: title)
        let anime = Self.clean(bracketed.flatMap { Self.noise($0) ? nil : $0 } ?? title)
        let labelNumber = Self.number(in: partLabel, allowBare: pages.count > 1)
        let titleNumber = pages.count == 1 ? Self.number(in: title, allowBare: false) : nil
        let number = labelNumber ?? titleNumber
        let isClip = Self.noise(title) || Self.noise(partLabel)
        let spansSeasons = title.range(of: #"全\s*(?:[2-9２-９]|[两兩二三四五六七八九十])\s*季|[1-9]\s*[-~～至]\s*[1-9]\s*季"#,
                                        options: .regularExpression) != nil
        let total = Self.capture(#"(?:全|共)\s*([0-9]+)\s*[集话話]"#, in: title).flatMap(Int.init)
        let episodeRange = #"第\s*[0-9]+\s*[集话話]?\s*[-–—~～至+＋、&]\s*第?\s*[0-9]+\s*[集话話]"#
        let spansEpisodes = partLabel.range(of: episodeRange, options: .regularExpression) != nil ||
            (pages.count == 1 && title.range(of: episodeRange, options: .regularExpression) != nil)
        let conflictingNumbers = labelNumber != nil && titleNumber != nil && labelNumber != titleNumber
        let canMatch = number != nil && !isClip && !spansSeasons && !spansEpisodes && !conflictingNumbers
        return BilibiliEpisode(title: anime.isEmpty ? self.title : anime, originalTitle: nil, episodeTitle: part.part,
                               number: Double(number ?? part.page), releaseDate: nil, total: total, airing: false,
                               isFeature: false, isUpload: true, hasEpisodeNumber: canMatch)
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func number(in text: String, allowBare: Bool) -> Int? {
        let explicit = capture(#"第\s*([0-9]{1,4})\s*[集话話]"#, in: text) ??
            capture(#"(?:^|[\s【〖(\[])EP[ ._-]*([0-9]{1,4})(?![0-9])"#, in: text)
        let bare = allowBare ? capture(#"^\s*(?:P\s*)?([0-9]{1,4})\s*$"#, in: text) : nil
        guard let number = (explicit ?? bare).flatMap(Int.init), number > 0 else { return nil }
        return number
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(?:\b(?:4K|1080P|2160P|HEVC)\b|简中|繁中|双语|全集|周更|未删减|第\s*[0-9]+\s*[集话話]|\bEP[ ._-]*[0-9]+\b|(?:全|共)\s*[0-9]+\s*[集话話])"#,
                                  with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "【】〖〗「」『』《》[]()（）-|｜·")))
    }

    private static func noise(_ text: String) -> Bool {
        text.range(of: #"预告|預告|解说|解說|吐槽|速看|一口气|一口氣|剪辑|剪輯|混剪|片段|试看|試看|二创|二創|(?:^|\W)(?:PV|CM|OP|ED|MAD|AMV)(?:\W|$)"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}
