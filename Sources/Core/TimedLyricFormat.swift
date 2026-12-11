import Foundation

enum TimedLyricFormat: String, CaseIterable, Identifiable {
    case lrc, qrc, yrc, lys, eslrc

    var id: Self { self }
    var title: String { self == .eslrc ? "ESLyric" : rawValue.uppercased() }

    func read(_ source: String, duration: TimeInterval, origin: LyricSource) -> LyricDocument {
        if self == .lrc { return LyricFiles.lrc(source, duration: duration, source: origin) }
        let content = self == .qrc ? Self.unwrapQRC(source) : source
        var lines = [LyricLine]()
        var lead: LyricLine?
        for row in content.split(whereSeparator: \.isNewline).prefix(4_000) {
            guard var line = readLine(String(row).stripped) else { continue }
            if !line.backing { lead = line }
            else if let lead, line.start < lead.end, line.end > lead.start { line.backingFor = lead.id }
            lines.append(line)
            if lines.count == 2_000 { break }
        }
        return LyricDocument(lines: lines, timing: .word, source: origin).prepared(for: duration)
    }

    private func readLine(_ row: String) -> LyricLine? {
        var property = 0
        var words: [LyricWord]
        switch self {
        case .lrc: return nil
        case .qrc, .yrc:
            guard let header = row.firstMatch(of: #/^\[[0-9]+,[0-9]+\]/#) else { return nil }
            let body = row[header.range.upperBound...]
            if self == .qrc { words = Self.trailingTimes(body) }
            else {
                let stamps = body.matches(of: #/\(([0-9]+),([0-9]+),[0-9]+\)/#)
                words = stamps.enumerated().compactMap { index, stamp in
                    let end = index + 1 < stamps.count ? stamps[index + 1].range.lowerBound : body.endIndex
                    return Self.word(body[stamp.range.upperBound..<end], start: stamp.1, length: stamp.2)
                }
            }
        case .lys:
            guard let header = row.firstMatch(of: #/^\[([0-9]+)\]/#) else { return nil }
            property = Int(header.1).flatMap { (0...8).contains($0) ? $0 : nil } ?? 0
            words = Self.trailingTimes(row[header.range.upperBound...])
        case .eslrc:
            let stamps = row.matches(of: #/\[([0-9]+):([0-9]+(?:\.[0-9]+)?)\]/#)
            words = zip(stamps, stamps.dropFirst()).compactMap { first, next in
                guard let start = Self.seconds(minutes: first.1, seconds: first.2),
                      let end = Self.seconds(minutes: next.1, seconds: next.2), end >= start else { return nil }
                return LyricWord(text: String(row[first.range.upperBound..<next.range.lowerBound]), start: start, end: end)
            }
        }

        let text = words.map(\.text).joined().stripped
        let bracketed = text.first.map { "(（".contains($0) } == true && text.last.map { ")）".contains($0) } == true
        let backing = property > 2 ? property >= 6 : bracketed
        let singer: Singer = property % 3 == 2 ? .duet : .lead
        if backing, bracketed,
           let first = words.firstIndex(where: { !$0.text.stripped.isEmpty }),
           let last = words.lastIndex(where: { !$0.text.stripped.isEmpty }) {
            words[first].text = words[first].text.replacingOccurrences(of: #"^\s*[(（]"#, with: "", options: .regularExpression)
            words[last].text = words[last].text.replacingOccurrences(of: #"[)）]\s*$"#, with: "", options: .regularExpression)
        }
        var pieces = [LyricWord]()
        for word in words {
            if !word.text.stripped.isEmpty { pieces.append(word) }
            else if let last = pieces.indices.last { pieces[last].text += word.text }
        }
        guard let first = pieces.indices.first, let last = pieces.indices.last,
              let start = pieces.map(\.start).min(), let end = pieces.map(\.end).max() else { return nil }
        pieces[first].text = String(pieces[first].text.drop(while: \.isWhitespace))
        pieces[last].text = pieces[last].text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        return LyricLine(text: pieces.map(\.text).joined(), start: start, end: end, words: pieces,
                         singer: singer, backing: backing)
    }

    private static func trailingTimes(_ body: Substring) -> [LyricWord] {
        var start = body.startIndex
        return body.matches(of: #/\(([0-9]+),([0-9]+)\)/#).compactMap { stamp in
            let text = body[start..<stamp.range.lowerBound]
            start = stamp.range.upperBound
            return word(text, start: stamp.1, length: stamp.2)
        }
    }

    private static func word(_ text: Substring, start: Substring, length: Substring) -> LyricWord? {
        guard let start = Double(start), let length = Double(length), start + length <= 604_800_000 else { return nil }
        return LyricWord(text: String(text), start: start / 1_000, end: (start + length) / 1_000)
    }

    private static func seconds(minutes: Substring, seconds: Substring) -> TimeInterval? {
        guard let minutes = Double(minutes), let seconds = Double(seconds), seconds < 60,
              minutes * 60 + seconds <= 604_800 else { return nil }
        return minutes * 60 + seconds
    }

    private static func unwrapQRC(_ source: String) -> String {
        guard let content = source.firstMatch(of: #/LyricContent="([^"]*)"\s*\/?>/#)?.1 else { return source }
        return String(content)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    func write(_ document: LyricDocument) -> String? {
        guard document.timing != .text, !document.instrumental else { return nil }
        let rows = document.lines.compactMap { line -> String? in
            let offset = document.offset
            let words = line.words.filter(\.hasTiming)
            if self == .lrc {
                let text = line.backing ? "(\(line.text))" : line.text
                return "[\(Self.stamp(line.start + offset))]\(text)"
            }
            guard let first = words.first, let last = words.last else { return nil }
            let start = Self.milliseconds(first.start + offset)
            let length = max(0, Self.milliseconds(last.end + offset) - start)
            let body = words.enumerated().map { index, word in
                var text = word.text
                if line.backing, index == 0 { text = "(" + text }
                if line.backing, index == words.count - 1 { text += ")" }
                let start = Self.milliseconds(word.start + offset)
                let length = max(0, Self.milliseconds(word.end + offset) - start)
                switch self {
                case .qrc, .lys: return "\(text)(\(start),\(length))"
                case .yrc: return "(\(start),\(length),0)\(text)"
                case .eslrc: return "[\(Self.stamp(word.start + offset))]\(text)"
                case .lrc: return text
                }
            }.joined()
            switch self {
            case .qrc, .yrc: return "[\(start),\(length)]\(body)"
            case .lys: return "[\((line.backing ? 6 : 3) + (line.singer == .duet ? 2 : 1))]\(body)"
            case .eslrc: return "\(body)[\(Self.stamp(last.end + offset))]"
            case .lrc: return nil
            }
        }
        return rows.isEmpty ? nil : rows.joined(separator: "\n")
    }

    private static func milliseconds(_ time: TimeInterval) -> Int {
        guard time.isFinite else { return 0 }
        return Int((min(604_800, max(0, time)) * 1_000).rounded())
    }

    private static func stamp(_ time: TimeInterval) -> String {
        let centiseconds = (milliseconds(time) + 5) / 10
        return String(format: "%02d:%02d.%02d", centiseconds / 6_000, (centiseconds / 100) % 60, centiseconds % 100)
    }
}
