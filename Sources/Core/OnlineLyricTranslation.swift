import Foundation

actor OnlineLyricTranslation {
    static let shared = OnlineLyricTranslation()

    private struct Key: Hashable {
        let language: String
        let lines: [String]
    }

    private let http = LyricsHTTP()
    private var cache = [Key: (values: [String: String], expires: Date)]()
    private var retryAt = Date.distantPast

    static var language: String {
        let locale = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
        guard let code = locale.languageCode?.identifier.lowercased(), code.wholeMatch(of: #/[a-z]{2,3}/#) != nil else { return "en" }
        if code == "zh" {
            return locale.script?.identifier == "Hant" || ["TW", "HK"].contains(locale.region?.identifier ?? "") ? "zh-TW" : "zh-CN"
        }
        return code
    }

    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func translateReview(_ document: LyricDocument, submitted: LyricDocument, to language: String) async -> [String: String] {
        guard !document.instrumental, !submitted.instrumental else { return [:] }
        let submittedTexts = Set(submitted.lines.map { Self.normalized($0.text) })
        return await translate(document.lines.filter { submittedTexts.contains(Self.normalized($0.text)) }, to: language)
    }

    func translate(_ lines: [LyricLine], to language: String) async -> [String: String] {
        var seen = Set<String>()
        let missing = lines.lazy.filter { $0.translation.stripped.isEmpty }.map { Self.normalized($0.text) }
        var unique = [String]()
        for line in missing where !line.isEmpty && line.utf16.count <= 500 && line.contains(where: \.isLetter) {
            if seen.insert(line).inserted { unique.append(line) }
            if unique.count == 250 { break }
        }
        guard !unique.isEmpty else { return [:] }
        let key = Key(language: language, lines: unique)
        if let entry = cache[key], entry.expires > Date() { return entry.values }

        var batches = [[String]]()
        var batch = [String]()
        var bytes = 0
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        for line in unique {
            let length = (line.addingPercentEncoding(withAllowedCharacters: allowed)?.utf8.count ?? 6_000) + 3
            if !batch.isEmpty, bytes + length > 6_000 {
                batches.append(batch)
                batch = []
                bytes = 0
            }
            batch.append(line)
            bytes += length
        }
        if !batch.isEmpty { batches.append(batch) }

        var translated = [String: String]()
        for batch in batches {
            guard !Task.isCancelled, Date() >= retryAt else { break }
            let url = LyricsHTTP.url(host: "translate.googleapis.com", path: "/translate_a/single", query: [
                .init(name: "client", value: "gtx"), .init(name: "sl", value: "auto"),
                .init(name: "tl", value: language), .init(name: "dt", value: "t"),
                .init(name: "q", value: batch.joined(separator: "\n"))
            ])
            guard let reply = try? await http.request(url), !Task.isCancelled else { break }
            if reply.status == 429 || reply.status >= 500 { retryAt = reply.retryDate() }
            guard reply.succeeded else { break }
            guard let result = try? JSONSerialization.jsonObject(with: reply.data) as? [Any],
                  let parts = result.first as? [[Any]] else { continue }
            func lines(at column: Int) -> [String] {
                parts.compactMap { $0.indices.contains(column) ? $0[column] as? String : nil }
                    .joined().stripped.split(whereSeparator: \.isNewline).map { Self.normalized(String($0)) }
            }
            let resultLines = lines(at: 0)
            guard lines(at: 1) == batch, resultLines.count == batch.count else { continue }
            for (source, target) in zip(batch, resultLines) where !target.isEmpty && source.caseInsensitiveCompare(target) != .orderedSame {
                translated[source] = target
            }
        }
        guard !Task.isCancelled else { return [:] }
        if cache.count >= 32, let oldest = cache.min(by: { $0.value.expires < $1.value.expires })?.key {
            cache.removeValue(forKey: oldest)
        }
        cache[key] = (translated, Date().addingTimeInterval(translated.isEmpty ? 60 : 1_800))
        return translated
    }
}
