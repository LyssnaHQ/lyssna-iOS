import Foundation

enum ReviewQuoteDestination: String, CaseIterable, Identifiable {
    case comment = "Comment"
    case decision = "Review note"

    var id: Self { self }
}

enum ReviewQuote {
    static func format(line: LyricLine, word: Int? = nil, in document: LyricDocument) -> String? {
        let matches = document.lines.filter { normalized($0.text) == normalized(line.text) }
        let text: String
        let times: [TimeInterval]
        if let word {
            guard line.words.indices.contains(word) else { return nil }
            text = normalized(line.words[word].text)
            let prefix = line.words.prefix(word).map { normalized($0.text) }
            times = matches.compactMap { match in
                guard match.words.indices.contains(word), match.words[word].hasTiming,
                      normalized(match.words[word].text) == text,
                      match.words.prefix(word).map({ normalized($0.text) }) == prefix else { return nil }
                return match.words[word].start + document.offset
            }
        } else {
            text = normalized(line.text)
            times = matches.filter { $0.start >= 0 && $0.end > $0.start }.map { $0.start + document.offset }
        }
        guard !text.isEmpty else { return nil }
        let stamps = Set(times.filter { $0.isFinite && (0...359_999).contains($0) }.map { Int(($0 * 1_000).rounded()) })
            .sorted().map(stamp).joined(separator: ", ")
        return (stamps.isEmpty ? "" : stamps + " ") + "\"\(text)\""
    }

    static func messageLinks(_ body: String, timestamps: Bool, policy: ReviewLinkPolicy?) -> AttributedString {
        let pattern = #/(?i)(https?://[^\s<>"`]+)|(?:[0-9]{1,3}:)?[0-9]{1,3}:[0-5][0-9](?:[.,][0-9]{1,3})?(?![0-9:])/#
        var result = AttributedString()
        var cursor = body.startIndex
        for match in body.matches(of: pattern) {
            if let rawURL = match.1 {
                let trimmed = ReviewLinkPolicy.trimToken(rawURL)
                if let url = policy?.url(String(trimmed)) {
                    result += AttributedString(body[cursor..<match.range.lowerBound])
                    var link = AttributedString(trimmed)
                    link.link = url
                    result += link
                    cursor = trimmed.endIndex
                }
                continue
            }
            guard timestamps else { continue }
            if match.range.lowerBound > body.startIndex {
                let prior = body[body.index(before: match.range.lowerBound)]
                if prior.isNumber || prior == ":" { continue }
            }
            result += AttributedString(body[cursor..<match.range.lowerBound])
            let seconds = match.0.replacingOccurrences(of: ",", with: ".").split(separator: ":")
                .reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            var token = AttributedString(match.0)
            token.link = URL(string: "lyssna-review://timestamp/\(Int((seconds * 1_000).rounded()))")
            result += token
            cursor = match.range.upperBound
        }
        return result + AttributedString(body[cursor...])
    }

    private static func stamp(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1_000
        let base = seconds >= 3_600 ?
            String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60) :
            clockText(Double(seconds))
        let remainder = milliseconds % 1_000
        return remainder == 0 ? base : base + String(format: ".%03d", remainder)
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
    }
}
