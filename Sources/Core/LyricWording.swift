import Foundation
import NaturalLanguage

enum LyricLanguageMode: String, CaseIterable, Codable, Identifiable {
    case off = "Off"
    case inline = "Inline"
    case replace = "Replace"

    var id: Self { self }
}

struct LyricWording: Equatable {
    var filter: LyricWordCase
    var romanization: LyricLanguageMode
    var translation: LyricLanguageMode
    var romajiAsWritten = true

    func apply(to document: inout LyricDocument, engineReadings: [LyricRomanizer.Reading?]? = nil) {
        guard !document.instrumental,
              filter != .original || romanization != .off || translation != .off else { return }
        document.lines = document.lines.enumerated().map { index, line in
            let reading = engineReadings.flatMap { $0.indices.contains(index) ? $0[index] : nil }
            return displayLine(line, reading: reading, allowFallback: engineReadings == nil)
        }
    }

    private func displayLine(_ original: LyricLine, reading engineReading: LyricRomanizer.Reading?, allowFallback: Bool) -> LyricLine {
        var line = original
        if filter == .gibberish {
            let spellings = LyricGibberish.syllables(line.words.map(\.text))
            line.text = spellings.isEmpty ? LyricGibberish.line(line.text) : spellings.joined().stripped
            for (index, spelling) in spellings.enumerated() { line.words[index].text = spelling }
        } else if filter != .original {
            line.text = filter.apply(line.text)
            for index in line.words.indices { line.words[index].text = filter.apply(line.words[index].text) }
        }

        if romanization != .off {
            let reading = engineReading?.text ?? (original.romanization.isEmpty
                ? (allowFallback ? Self.generatedReading(original.text) : nil)
                : original.romanization)
            if let reading, !reading.isEmpty {
                let engineWords = engineReading?.timedWords(from: original.words).filter(\.hasTiming) ?? []
                let words = original.romanizedWords.flatMap { $0.isEmpty ? nil : $0 }
                    ?? (engineWords.isEmpty ? Self.timedWords(for: reading, from: original.words) : engineWords)
                if romanization == .replace {
                    line.text = reading
                    line.words = words
                    line.romanization = ""
                    line.romanizedWords = nil
                } else {
                    line.romanization = reading
                    line.romanizedWords = words
                }
            }
        }

        if translation != .off, !original.translation.stripped.isEmpty {
            let words = Self.authoredTranslationWords(for: original)
                ?? Self.timedWords(for: original.translation, from: original.words, preferWholeWords: true)
            if translation == .replace {
                line.text = original.translation
                line.words = words
                line.translation = ""
                line.displayTranslationWords = nil
            } else {
                line.displayTranslationWords = words
            }
        }
        return line
    }

    static func authoredTranslationWords(for line: LyricLine) -> [LyricWord]? {
        guard let words = line.translationWords, words.contains(where: \.hasTiming),
              words.map(\.text).joined().split(whereSeparator: \.isWhitespace) ==
                line.translation.split(whereSeparator: \.isWhitespace) else { return nil }
        return words
    }

    static func generatedReading(_ text: String) -> String? {
        guard let transformed = text.applyingTransform(.toLatin, reverse: false)?.stripped,
              transformed != text.stripped else { return nil }
        return transformed
    }

    static func timedWords(for text: String, from cues: [LyricWord], preferWholeWords: Bool = false) -> [LyricWord] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let starts = tokenizer.tokens(for: text.startIndex..<text.endIndex).map(\.lowerBound)
        guard !starts.isEmpty else { return [] }
        let timed = cues.filter(\.hasTiming)
        var spans = timed
        if preferWholeWords {
            var groups = [LyricWord]()
            var priorEndsWithSpace = true
            for word in timed {
                if let index = groups.indices.last, !priorEndsWithSpace, word.text.first?.isWhitespace != true {
                    groups[index].end = max(groups[index].end, word.end)
                } else {
                    groups.append(word)
                }
                priorEndsWithSpace = word.text.last?.isWhitespace == true
            }
            if groups.count == starts.count { spans = groups }
        }
        spans.sort { $0.start < $1.start }
        guard let end = spans.map(\.end).max() else { return [] }

        // Map tokens onto the original vocal spans, retaining gaps at span boundaries.
        func time(at boundary: Int, ending: Bool) -> TimeInterval {
            let position = Double(boundary) * Double(spans.count) / Double(starts.count)
            let index = min(spans.count - 1, ending ? Int(ceil(position)) - 1 : Int(position))
            let span = spans[index]
            let limit = spans.indices.contains(index + 1) ? min(span.end, spans[index + 1].start) : span.end
            return span.start + max(0, limit - span.start) * (position - Double(index))
        }

        return starts.indices.map { index in
            let lower = index == 0 ? text.startIndex : starts[index]
            let upper = index + 1 == starts.count ? text.endIndex : starts[index + 1]
            let start = time(at: index, ending: false)
            let stop = index + 1 == starts.count ? end : time(at: index + 1, ending: true)
            return LyricWord(text: String(text[lower..<upper]), start: start, end: max(start, stop))
        }
    }
}

enum LyricGibberish {
    private struct Entry {
        var index: Int
        var spelling: String
    }

    private static let entries: [String: [Entry]] = {
        guard let url = LyssnaResources.url("GibberishDictionary", extension: "txt"),
              let dictionary = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var entries = [String: [Entry]]()
        for (index, line) in dictionary.split(whereSeparator: \.isNewline).enumerated() {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                entries[String(parts[0]), default: []].append(Entry(index: index, spelling: String(parts[1])))
            }
        }
        return entries
    }()

    private static let rules = [
        ("ough", "o"), ("augh", "af"), ("ight", "ai"), ("ould", "u"),
        ("tion", "shun"), ("sion", "shun"), ("cious", "shus"), ("tious", "shus"),
        ("ious", "yus"), ("eous", "yus"), ("ture", "cha"), ("sure", "sha"),
        ("wh", "w"), ("ck", "k"), ("ph", "f"), ("gh", ""), ("kn", "n"),
        ("wr", "r"), ("mb$", "m"), ("mn", "n"), ("th", "t"), ("ness$", "nes"),
        ("ment$", "men"), ("able$", "abo"), ("ible$", "ibo"), ("ble$", "bo"),
        ("ple$", "po"), ("tle$", "to"), ("ful$", "fo"), ("ally$", "ali"),
        ("ously$", "usli"), ("ely$", "li"), ("ly$", "li"), ("ery$", "ri"),
        ("ary$", "ari"), ("ory$", "ori"), ("ity$", "iti"), ("ety$", "eti"),
        ("ier$", "ia"), ("er$", "a"), ("or$", "a"), ("ar$", "a"), ("our$", "a"),
        ("re$", "a"), ("ied$", "id"), ("([aeiou])ted$", "$1d"), ("([aeiou])ded$", "$1d"),
        ("([^aeiou])ed$", "$1"), ("ing$", "in"), ("eigh", "e"), ("ea", "e"),
        ("oo", "u"), ("ee", "i"), ("ie", "i"), ("ei", "e"), ("ou", "u"),
        ("oi", "oy"), ("au", "o"), ("aw", "o"), ("ow", "o"), ("ai", "e"), ("ay$", "e"),
        (#"([bcdfghjklmnpqrstvwxyz])\1"#, "$1"), ("([bcdfghjklmnpqrstvwxyz])e$", "$1")
    ].compactMap { pattern, replacement in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, replacement) }
    }

    static func line(_ text: String) -> String {
        let pattern = #/\S+\s*/#
        let words = text.matches(of: pattern).map { String($0.output) }
        guard !words.isEmpty else { return text }
        var output = [(text: String, respelled: Bool)]()
        var previousLatin: String?
        for word in words {
            guard var spelling = respell(word) else {
                output.append((word, false))
                previousLatin = nil
                continue
            }
            if let previousLatin, let index = output.indices.last {
                if plain(word).firstMatch(of: #/^y[aeiou]/#) != nil {
                    switch previousLatin.last {
                    case "t": output[index].text += "ch"
                    case "d": output[index].text += "j"
                    default: break
                    }
                }
                if let previous = output[index].text.last, spelling.first == previous,
                   "bcdfghjklmnpqrstvwxyz".contains(previous) { spelling.removeFirst() }
            }
            output.append((spelling, true))
            previousLatin = plain(word).replacing(#/[^a-z]+$/#, with: "")
        }
        return output.map { $0.respelled ? deduplicate($0.text) : $0.text }.joined()
    }

    static func syllables(_ pieces: [String]) -> [String] {
        var output = pieces
        var start = 0
        while start < pieces.count {
            var end = start + 1
            while end < pieces.count, pieces[end - 1].last?.isWhitespace != true,
                  pieces[end].first?.isWhitespace != true { end += 1 }
            let group = pieces[start..<end]
            if let spelling = respell(group.joined()) {
                let letters = Array(deduplicate(spelling))
                let weights = group.map { max(1, $0.filter { $0.isLetter || $0.isNumber }.count) }
                let total = weights.reduce(0, +)
                var used = 0
                var seen = 0
                for (index, weight) in weights.enumerated() {
                    seen += weight
                    let boundary = Int((Double(letters.count * seen) / Double(total)).rounded())
                    output[start + index] = String(letters[used..<boundary])
                    used = boundary
                }
            }
            start = end
        }
        return output
    }

    private static func deduplicate(_ spelling: String) -> String {
        spelling.replacing(#/([bcdfghjklmnpqrstvwxyz])\1/#, with: { String($0.1) })
    }

    private static func plain(_ value: String) -> String {
        value.decomposedStringWithCanonicalMapping
            .replacing(#/\p{M}/#, with: "")
            .replacing(#/[‘’ʼ`]/#, with: "'")
            .lowercased()
    }

    private static func respell(_ value: String) -> String? {
        let normalized = plain(value)
        guard normalized.firstMatch(of: #/[a-z]/#) != nil else { return nil }
        return normalized.split { "-‐‑‒–—―".contains($0) }.map { part in
            let word = String(part).replacing(#/[^a-z0-9']/#, with: "").replacing(#/^'+|'+$/#, with: "")
            if let spelling = lookup(word) { return spelling }
            let pieces = word.split(separator: "'").map(String.init)
            let known = pieces.map(lookup)
            if pieces.count > 1, known.contains(where: { $0 != nil }) {
                return zip(pieces, known).map { $0.1 ?? $0.0 }.joined()
            }
            return rules.reduce(word.replacing("'", with: "")) { text, rule in
                rule.0.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: rule.1)
            }
        }.joined()
    }

    private static func lookup(_ word: String) -> String? {
        var spelling = word
        var index = -1
        while let next = entries[spelling]?.first(where: { $0.index > index }) {
            index = next.index
            spelling = next.spelling
        }
        return index >= 0 ? spelling : nil
    }
}
