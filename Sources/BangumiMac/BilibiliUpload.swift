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
    let tname: String?
    let pages: [Part]

    func episode(for part: Part) -> BilibiliEpisode {
        let title = title.folding(options: .widthInsensitive, locale: nil)
        let bracketed = Self.capture(#"[【〖「『《\[]([^】〗」』》\]]{2,})[】〗」』》\]]"#, in: title)
        let anime = Self.clean(bracketed.flatMap { Self.noise($0) ? nil : $0 } ?? title)
        let total = Self.capture(#"(?:全|共)\s*([0-9]+)\s*[集话話]"#, in: title).flatMap(Int.init)
        let sequence = alignmentParts(title: title)
        let number = sequence.first(where: { $0.id == part.cid && !$0.excluded })?.number
        // Keep season and edition qualifiers outside the brackets when comparing uploads.
        let seriesKey = Self.clean(title).folding(options: .caseInsensitive, locale: nil)
            .filter { $0.isLetter || $0.isNumber }
        let hasSeriesName = seriesKey.count >= 2 && seriesKey.contains(where: \.isLetter) &&
            !["动画", "動漫", "动漫", "番剧", "番劇", "新番", "合集", "正片", "完整版"].contains(seriesKey)
        return BilibiliEpisode(title: anime.isEmpty ? self.title : anime, originalTitle: nil, episodeTitle: part.part,
                               number: number ?? Double(part.page), releaseDate: nil, total: total,
                               isFeature: false, isUpload: true, hasEpisodeNumber: number != nil, parts: sequence,
                               uploadSeriesKey: hasSeriesName ? seriesKey : nil)
    }

    private func alignmentParts(title: String) -> [EpisodeAlignment.Source] {
        let multipart = pages.count > 1
        let titleNumber = multipart ? nil : Self.number(in: title, allowBare: false)
        let spansSeasons = title.range(of: #"全\s*(?:[2-9]|[两兩二三四五六七八九十])\s*季|[1-9]\s*[-~～至]\s*[1-9]\s*季"#,
                                     options: .regularExpression) != nil
        let film = #"剧场版|劇場版|电影|電影|映画|长片|長片|全片|\b(?:movie|film)\b"#
        let splitFilm = multipart && "\(title) \(tname ?? "")".range(of: film, options: [.regularExpression, .caseInsensitive]) != nil
        let excludedTitle = Self.noise(title) || EpisodeAlignment.isExtra(title) || spansSeasons || splitFilm
        let episodeRange = #"(?:第\s*)?\d+\s*[集话話]?\s*[-–—~～至+＋、&]\s*第?\s*\d+\s*[集话話]|(?:第\s*\d+\s*[集话話]|\bEP\s*\d+)\s*[(（]?[上下](?:半|篇|集|话|[)）\s]|$)"#
        var numberedPrefix = true
        return pages.sorted { $0.page < $1.page }.map { part in
            let label = part.part.folding(options: .widthInsensitive, locale: nil)
            let explicit = Self.number(in: label, allowBare: false)
            let bare = multipart ? Self.number(in: label, allowBare: true) : nil
            let number = explicit ?? titleNumber ?? ((bare != part.page || numberedPrefix) ? bare : nil)
            let combined = label.range(of: episodeRange, options: [.regularExpression, .caseInsensitive]) != nil ||
                (!multipart && title.range(of: episodeRange, options: [.regularExpression, .caseInsensitive]) != nil)
            let featurePart = multipart && label.range(of: film, options: [.regularExpression, .caseInsensitive]) != nil
            let updateNotice = label.range(of: #"^\s*(?:[周週]更|\(\s*[周週]更\s*\))\s*$"#, options: .regularExpression) != nil
            let excluded = excludedTitle || Self.noise(label) || EpisodeAlignment.isExtra(label) || combined || featurePart || updateNotice ||
                (explicit != nil && titleNumber != nil && explicit != titleNumber)
            numberedPrefix = numberedPrefix && !excluded && number == part.page
            let episodeTitle = label == title ? nil : label
            return .init(id: part.cid, number: number.map(Double.init), title: episodeTitle,
                         duration: part.duration, excluded: excluded, hasExplicitNumber: explicit != nil || titleNumber != nil)
        }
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
        let bare = allowBare ? (capture(#"^\s*([0-9]{1,4})\s*$"#, in: text) ??
            capture(#"^\s*\(\s*([0-9]{1,4})\s*\)\s*$"#, in: text)) : nil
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
