import Foundation

enum EpisodeAlignment {
    struct Source: Sendable {
        let id: Int
        let number: Double?
        let title: String?
        var date: Date? = nil
        let duration: Double?
        var excluded = false
        var hasExplicitNumber = false
    }

    private struct Target {
        let episode: Episode
        let titles: Set<String>
        let date: Date?
    }

    private struct Route {
        var score: Int
        var target: Int?

        func adding(_ points: Int, target: Int? = nil) -> Self {
            .init(score: score + points, target: target ?? self.target)
        }
    }

    static func target(for sourceID: Int, in parts: [Source], episodes: [Episode],
                       confirmed: [Int: Int], trustNumbering: Bool = true) -> Episode? {
        if let id = confirmed[sourceID] { return episodes.first { $0.id == id } }
        let source = parts.filter { !$0.excluded }
        let destination = episodes.sorted { ($0.sort, $0.id) < ($1.sort, $1.id) }
        guard source.count <= 500, destination.count <= 500,
              Set(source.map(\.id)).count == source.count,
              Set(destination.map(\.id)).count == destination.count,
              let index = source.firstIndex(where: { $0.id == sourceID }) else { return nil }

        let targetIndices = Dictionary(uniqueKeysWithValues: destination.enumerated().map { ($0.element.id, $0.offset) })
        let anchors = source.enumerated().compactMap { index, part -> (source: Int, target: Int)? in
            guard let id = confirmed[part.id], let target = targetIndices[id] else { return nil }
            return (index, target)
        }
        guard zip(anchors, anchors.dropFirst()).allSatisfy({ $0.0.target < $0.1.target }) else { return nil }
        let before = anchors.last { $0.source < index }
        let after = anchors.first { $0.source > index }
        let agreesWithAnchors = [before, after].compactMap { $0 }.allSatisfy { anchor in
            guard let number = source[anchor.source].number else { return true }
            let episode = destination[anchor.target]
            return number == episode.sort || number == episode.ep
        }
        let sourceStart = (before?.source ?? -1) + 1
        let targetStart = (before?.target ?? -1) + 1
        let segment = Array(source[sourceStart..<(after?.source ?? source.count)])
        let candidates = Array(destination[targetStart..<(after?.target ?? destination.count)])
        guard !candidates.isEmpty else { return nil }

        var confirmedNumberingTarget: Int?
        if trustNumbering, agreesWithAnchors, let anchor = before ?? after {
            confirmedNumberingTarget = sameNumberTarget(from: anchor, to: index, source: source, destination: destination)
        }

        // An offset is usable only between two agreeing anchors with no missing numbers in the interval.
        var offset: Double?
        if let before, let after, let first = source[before.source].number,
           consecutive(source[before.source...after.source].map(\.number)),
           consecutive(destination[before.target...after.target].map { Optional($0.sort) }),
           after.source - before.source == after.target - before.target {
            offset = destination[before.target].sort - first
        }

        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.timeZone = TimeZone(identifier: "Asia/Shanghai")
        dates.dateFormat = "yyyy-MM-dd"
        let targets = candidates.map { episode in
            Target(episode: episode, titles: Set([episode.name, episode.nameCn].compactMap(normalizedTitle)),
                   date: episode.airdate.flatMap(dates.date(from:)))
        }
        let titles = segment.map { normalizedTitle($0.title) }
        let titleCounts = frequencies(source.compactMap { normalizedTitle($0.title) })
        let targetTitleCounts = frequencies(targets.flatMap(\.titles))
        let numberCounts = frequencies(source.compactMap(\.number))
        let sourceRow = index - sourceStart
        let scores = segment.enumerated().map { row, part in
            targets.map { target in
                score(part, title: titles[row], target: target, offset: offset,
                      trustNumbering: trustNumbering && agreesWithAnchors,
                      confirmedNumbering: row == sourceRow && target.episode.id == confirmedNumberingTarget,
                      titleCounts: titleCounts, targetTitleCounts: targetTitleCounts, numberCounts: numberCounts)
            }
        }
        let best = align(scores, row: sourceRow)
        guard let column = best.target, let evidence = scores[sourceRow][column], evidence >= 5 else { return nil }
        let alternative = align(scores, row: sourceRow, excluding: column)
        return best.score - alternative.score >= 4 ? candidates[column] : nil
    }

    private static func sameNumberTarget(from anchor: (source: Int, target: Int), to index: Int,
                                         source: [Source], destination: [Episode]) -> Int? {
        let target = anchor.target + index - anchor.source
        guard let number = source[index].number, destination.indices.contains(target),
              source[anchor.source].number == destination[anchor.target].sort,
              destination[target].sort == number,
              destination.count(where: { $0.sort == number || $0.ep == number }) == 1,
              consecutive(source[min(anchor.source, index)...max(anchor.source, index)].map(\.number)),
              consecutive(destination[min(anchor.target, target)...max(anchor.target, target)].map { Optional($0.sort) })
        else { return nil }
        return destination[target].id
    }

    private static func score(_ source: Source, title: String?, target: Target, offset: Double?, trustNumbering: Bool,
                              confirmedNumbering: Bool,
                              titleCounts: [String: Int], targetTitleCounts: [String: Int],
                              numberCounts: [Double: Int]) -> Int? {
        let episode = target.episode
        var points = 0
        if let video = source.duration, let runtime = episode.durationSeconds, runtime > 0 {
            if video >= Double(runtime) * 1.75 { return nil }
            if abs(video - Double(runtime)) <= 90 {
                // A continuous run from a confirmed match can outweigh a title translation difference.
                points += confirmedNumbering ? 3 : 1
            }
        }
        if let title, target.titles.contains(title) {
            points += titleCounts[title] == 1 && targetTitleCounts[title] == 1 ? 10 : 2
        } else if title != nil && !target.titles.isEmpty {
            points -= 3
        }
        if let number = source.number, numberCounts[number] == 1 {
            if let offset {
                if number + offset == episode.sort { points += 6 }
            } else if trustNumbering && (number == episode.sort || number == episode.ep) {
                points += 6
            }
        }
        if let date = source.date, let airdate = target.date, abs(date.timeIntervalSince(airdate)) < 86_400 {
            points += 2
        }
        return points > 0 ? points : nil
    }

    private static func align(_ scores: [[Int?]], row: Int, excluding column: Int? = nil) -> Route {
        let width = scores[row].count
        var previous = (0...width).map { Route(score: -$0, target: nil) }
        for i in scores.indices {
            var current = [previous[0].adding(-2)]
            for j in 0..<width {
                var best = previous[j + 1].adding(-2)
                let skip = current[j].adding(-1)
                if skip.score > best.score { best = skip }
                if !(i == row && j == column), let points = scores[i][j] {
                    let match = previous[j].adding(points, target: i == row ? j : nil)
                    if match.score > best.score { best = match }
                }
                current.append(best)
            }
            previous = current
        }
        return previous[width]
    }

    private static func frequencies<T: Hashable>(_ values: [T]) -> [T: Int] {
        values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    private static func consecutive(_ numbers: [Double?]) -> Bool {
        zip(numbers, numbers.dropFirst()).allSatisfy { pair in
            guard let first = pair.0, let second = pair.1 else { return false }
            return first + 1 == second
        }
    }

    private static func normalizedTitle(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: #"^\s*[【〖\[(（]?\s*(?:第\s*\d+\s*[集话話]|ep[ ._-]*\d+|p\s*\d+\s*$)"#,
                                  with: "", options: .regularExpression)
            .filter { $0.isLetter || $0.isNumber }
        guard normalized.count >= 2, normalized.contains(where: \.isLetter),
              !["全片", "正片", "本篇", "完整版"].contains(normalized) else { return nil }
        return normalized
    }

    static func isExtra(_ title: String) -> Bool {
        title.range(of: #"预告|預告|总集篇|總集篇|総集編|回顾篇|回顧篇|特别篇|特別篇|特別編|点赞关注|點讚關注|感谢观看|感謝觀看|\b(?:SP|OP|ED|PV|recap|trailer)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }
}
