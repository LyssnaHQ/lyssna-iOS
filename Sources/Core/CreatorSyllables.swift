import CoreFoundation
import Foundation

enum CreatorSyllables {
    private enum Entry: Decodable {
        case lengths([Int])

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let length = try? value.decode(Int.self) { self = .lengths([length]) }
            else { self = .lengths(try value.decode([Int].self)) }
        }
    }

    private static let dictionary: [String: Entry] = {
        guard let url = LyssnaResources.url("CreatorSyllables", extension: "json"),
              let data = try? Data(contentsOf: url),
              let results = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return results
    }()

    private static let opening: Set<Character> = Set("([{<「『（【《〈〔｢“‘«‹¿¡")

    static func remembered(from data: Data) -> [String: [Int]] {
        let decoder = JSONDecoder()
        if let table = try? decoder.decode([String: [Int]].self, from: data) { return table }
        guard let previous = try? decoder.decode([String: String].self, from: data) else { return [:] }
        var table = [String: [Int]]()
        for (word, split) in previous {
            let parts = split.components(separatedBy: "|")
            if let saved = learn(word, parts: parts) { table[saved.key] = saved.offsets }
        }
        return table
    }

    static func learn(_ text: String, parts: [String]) -> (key: String, offsets: [Int])? {
        let token = core(text)
        guard !token.word.isEmpty, parts.joined() == text, parts.count > 1 else { return nil }
        var offset = 0
        let cuts = parts.dropLast().map { part in
            offset += part.count
            return offset - token.start
        }.filter { (1..<token.word.count).contains($0) }
        guard !cuts.isEmpty else { return nil }
        return (key(token.word), cuts)
    }

    static func savedSplit(_ text: String, learned: [String: [Int]]) -> [String]? {
        let token = core(text)
        guard let offsets = learned[key(token.word)] else { return nil }
        let pieces = cut(text, at: offsets.filter { $0 > 0 && $0 < token.word.count }.map { $0 + token.start })
        return pieces.count > 1 ? pieces : nil
    }

    static func split(_ text: String, learned: [String: [Int]]) -> [String] {
        if let saved = savedSplit(text, learned: learned) { return saved }
        let token = core(text)
        let hyphenated = token.word.split(separator: "-", omittingEmptySubsequences: false)
        let parts = hyphenated.allSatisfy { !$0.isEmpty && isEnglishWord(String($0)) } ? hyphenated : [Substring(token.word)]
        var start = token.start
        var cuts = [Int]()
        for (index, part) in parts.enumerated() {
            if index > 0 { cuts.append(start) }
            cuts.append(contentsOf: syllables(String(part)).map { start + $0 })
            start += part.count + 1
        }
        return cut(text, at: cuts)
    }

    static func characters(_ text: String) -> [String] {
        var parts = [String]()
        var prefix = ""
        var word = ""
        func flush() {
            if !word.isEmpty { parts.append(prefix + word); prefix = ""; word = "" }
        }
        for character in text {
            let literal = String(character)
            if Self.opening.contains(character) {
                flush()
                prefix += literal
            } else if literal.wholeMatch(of: #/[ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶㇰ-ㇿーｧ-ｯｰ]/#) != nil {
                if !word.isEmpty { word += literal }
                else if !parts.isEmpty { parts[parts.count - 1] += literal }
                else { prefix += literal }
            } else if literal.firstMatch(of: #/[\p{Script=Latin}\p{Script=Cyrillic}\p{Script=Greek}\p{Script=Arabic}\p{Script=Syriac}\p{Script=Nko}\p{Script=Mongolian}\p{N}]/#) != nil {
                word += literal
            } else if literal.firstMatch(of: #/\p{L}/#) != nil {
                flush()
                parts.append(prefix + literal)
                prefix = ""
            } else if !word.isEmpty {
                word += literal
                if character.isWhitespace { flush() }
            } else if !parts.isEmpty, prefix.isEmpty {
                parts[parts.count - 1] += literal
            } else {
                prefix += literal
            }
        }
        flush()
        if !prefix.isEmpty {
            if !parts.isEmpty { parts[parts.count - 1] += prefix }
            else { parts.append(prefix) }
        }
        return parts
    }

    private static func key(_ word: String) -> String { word.precomposedStringWithCanonicalMapping.lowercased() }

    private static func core(_ text: String) -> (start: Int, word: String) {
        let edge = CharacterSet.punctuationCharacters.union(.symbols)
        let start = text.prefix { $0.unicodeScalars.allSatisfy(edge.contains) }.count
        let remainder = text.dropFirst(start)
        let trailing = remainder.reversed().prefix { $0.unicodeScalars.allSatisfy(edge.contains) }.count
        return (start, String(remainder.dropLast(trailing)))
    }

    private static func isEnglishWord(_ word: String) -> Bool {
        word.wholeMatch(of: #/[A-Za-z’']+/#) != nil
    }

    private static func syllables(_ word: String) -> [Int] {
        guard word.count >= 3, isEnglishWord(word) else { return [] }
        let key = key(word)
        let match = dictionary[key] ?? (key.hasSuffix("in") ? dictionary[key + "g"] : nil)
        if let match, case .lengths(let lengths) = match {
            var position = 0
            return lengths.prefix { length in
                guard length > 0, position + length < word.count else { return false }
                position += length
                return true
            }.reduce(into: [Int]()) { cuts, length in cuts.append((cuts.last ?? 0) + length) }
        }
        let value = word as CFString
        guard let locale = CFLocaleCreate(nil, CFLocaleIdentifier(rawValue: "en_US" as CFString)),
              CFStringIsHyphenationAvailableForLocale(locale) else { return [] }
        let search = CFRange(location: 0, length: CFStringGetLength(value))
        var cursor = search.length
        var cuts = [Int]()
        while cursor > 0 {
            let boundary = CFStringGetHyphenationLocationBeforeIndex(value, cursor, search, 0, locale, nil)
            guard boundary > 0, boundary < cursor else { break }
            cuts.append(boundary)
            cursor = boundary
        }
        return cuts.sorted()
    }

    private static func cut(_ text: String, at offsets: [Int]) -> [String] {
        let characters = Array(text)
        let cuts = Set(offsets).filter { $0 > 0 && $0 < characters.count }.sorted() + [characters.count]
        var start = 0
        return cuts.map { end in
            defer { start = end }
            return String(characters[start..<end])
        }
    }
}
