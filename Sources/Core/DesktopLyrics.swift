import Foundation

/// Lyssna for Windows can store older local lyrics as its cached JSON model.
/// Convert that model at the file boundary so playback uses the standard
/// LyricDocument and settings exports can include portable TTML.
enum DesktopLyrics {
    static func decode(_ data: Data, duration: TimeInterval, source: LyricSource) throws -> LyricDocument {
        guard data.count <= LyricFiles.byteLimit else { throw LyricFileError.tooLarge }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let file = try? decoder.decode(File.self, from: data) else { throw LyricFileError.invalidDesktopJSON }

        let lines = file.lines.prefix(2_000).compactMap { $0.lyric(timed: file.synced) }
        let hasWordTiming = lines.contains { $0.words.contains { $0.end > $0.start } }
        let timing: LyricTiming = file.synced ? (hasWordTiming ? .word : .line) : .text
        let sourceName = file.source.stripped
        var links = [LyricCreditLink]()
        var names = (file.credits ?? []).prefix(100).compactMap { $0.username?.stripped }
        var attribution = [(String, Contributor?)]()
        if let value = file.attribution {
            attribution = [("Uploader", value.uploader ?? value.Uploader), ("Lyric sync", value.maker ?? value.Maker)]
        }
        for (role, person) in attribution {
            guard let person, !person.username.stripped.isEmpty else { continue }
            if let url = secureLink(person.url) {
                links.append(LyricCreditLink(name: person.username.stripped, url: url, role: role))
            } else {
                names.append(person.username.stripped)
            }
        }

        let credit = file.sourceCredit?.text.stripped
        if let credit, !credit.isEmpty, let url = secureLink(file.sourceCredit?.url) {
            links.append(LyricCreditLink(name: credit, url: url))
        }
        var seen = Set<String>()
        let contributors = names.filter { !$0.isEmpty && seen.insert($0).inserted }
        seen.removeAll()
        let writers = (file.songwriters ?? []).prefix(100).map(\.stripped).filter { !$0.isEmpty && seen.insert($0).inserted }
        let document = LyricDocument(
            lines: lines, timing: timing, source: source, instrumental: file.instrumental,
            credit: credit?.isEmpty == false ? credit : (sourceName.isEmpty ? nil : sourceName),
            creditLinks: links.isEmpty ? nil : links, contributors: contributors, writers: writers
        ).prepared(for: duration)
        guard document.usable else { throw LyricFileError.noLyrics }
        return document
    }

    private static func secureLink(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func singer(_ name: String?) -> Singer? {
        switch name?.lowercased() {
        case "first": return .lead
        case "second": return .duet
        case "third": return .third
        default: return nil
        }
    }

    private static func clock(_ milliseconds: UInt64) -> TimeInterval? {
        guard milliseconds <= 604_800_000 else { return nil }
        return Double(milliseconds) / 1_000
    }

    private struct File: Decodable {
        var lines: [Line]
        var source: String
        var instrumental: Bool
        var synced: Bool
        var attribution: Attribution?
        var songwriters: [String]?
        var credits: [Credit]?
        var sourceCredit: CreditText?
    }

    private struct Line: Decodable {
        var startMs: UInt64
        var endMs: UInt64
        var text: String
        var translation: String
        var romanization: String
        var words: [Word]
        var background: Bool
        var opposite: Bool
        var sungBy: String?
        var section: String?

        func lyric(timed: Bool) -> LyricLine? {
            let plain = text.stripped.isEmpty ? words.map(\.text).joined() : text
            if !timed, plain.stripped.isEmpty { return LyricLine(text: "") }
            guard !plain.stripped.isEmpty, !timed || DesktopLyrics.clock(startMs) != nil else { return nil }
            let pieces = timed ? words.prefix(512).compactMap { $0.lyric() } : []
            let timedPieces = pieces.filter { $0.end > $0.start }
            var start = timed ? DesktopLyrics.clock(startMs) ?? 0 : 0
            var end = timed ? DesktopLyrics.clock(endMs) ?? 0 : 0
            if let bound = timedPieces.map(\.end).max() { end = max(end, bound) }
            if let bound = timedPieces.map(\.start).min() { start = min(start, bound) }
            return LyricLine(
                text: plain, start: start, end: end, words: pieces, translation: translation,
                romanization: romanization, singer: DesktopLyrics.singer(sungBy) ?? (opposite ? .duet : .lead),
                backing: background, section: section
            )
        }
    }

    private struct Word: Decodable {
        var startMs: UInt64
        var endMs: UInt64
        var text: String
        var sungBy: String?

        func lyric() -> LyricWord? {
            guard !text.isEmpty else { return nil }
            let start = DesktopLyrics.clock(startMs) ?? 0
            let end = DesktopLyrics.clock(endMs) ?? start
            return LyricWord(text: text, start: start, end: max(start, end), singer: DesktopLyrics.singer(sungBy))
        }
    }

    private struct Attribution: Decodable {
        var uploader: Contributor?
        var maker: Contributor?
        var Uploader: Contributor?
        var Maker: Contributor?
    }

    private struct Contributor: Decodable {
        var username: String
        var url: String?
    }

    private struct Credit: Decodable {
        var username: String?
    }

    private struct CreditText: Decodable {
        var text: String
        var url: String?
    }
}
