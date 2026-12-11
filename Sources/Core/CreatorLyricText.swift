import Foundation

enum CreatorLyricText {
    private static let parts: [String: [String]] = {
        guard let url = LyssnaResources.url("CreatorSongParts", extension: "json"),
              let data = try? Data(contentsOf: url),
              let values = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return values
    }()
    private static let standardNames = Dictionary(parts.keys.sorted().map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
    private static let aliases = Dictionary(parts.keys.sorted().flatMap { part in
        (parts[part] ?? []).map { (key($0), part) }
    }, uniquingKeysWith: { a, _ in a })

    static func parse(_ text: String, bareSections: Bool = true) -> [LyricLine] {
        let rows = text.split(whereSeparator: \.isNewline).map { String($0).stripped }.filter { !$0.isEmpty }
        var lines = [LyricLine]()
        var section: String?
        var lead: UUID?
        for (index, row) in rows.enumerated() {
            if let label = heading(row, allowBare: bareSections && index < rows.count - 1) {
                if let section { lines.append(LyricLine(text: "", section: section)) }
                section = label
                lead = nil
                continue
            }
            var singer = Singer.lead
            var body = row
            if let marker = row.firstMatch(of: #/^(?i:v)[1-9][0-9]*:/#),
               let voice = Singer(rawValue: String(marker.output.dropLast())) {
                singer = voice
                body = String(row[marker.range.upperBound...]).stripped
            }
            let backing = enclosed(body)
            if backing { body = String(body.dropFirst().dropLast()).stripped }
            let words = pieces(body)
            guard !words.isEmpty else { continue }
            let line = LyricLine(text: words.map(\.text).joined(), words: words, singer: singer, backing: backing,
                                 backingFor: backing ? lead : nil, section: section)
            lines.append(line)
            if !backing { lead = line.id }
            section = nil
        }
        if let section { lines.append(LyricLine(text: "", section: section)) }
        return lines
    }

    static func format(_ lines: [LyricLine]) -> String {
        lines.flatMap { line -> [String] in
            var rows = [String]()
            if let section = line.section { rows.append("[\(section)]") }
            if line.text.isEmpty { return rows }
            let text = line.words.isEmpty ? line.text : line.words.enumerated().reduce(into: "") { result, item in
                if item.offset > 0, item.element.text.first?.isWhitespace == false,
                   result.last?.isWhitespace == false {
                    result += "|"
                }
                result += item.element.text
            }
            let body = line.backing ? "(\(text))" : text
            rows.append((line.singer == .lead ? "" : "\(line.singer.agentID): ") + body)
            return rows
        }.joined(separator: "\n")
    }

    static func preservingTimings(_ parsed: [LyricLine], from original: [LyricLine]) -> [LyricLine] {
        let before = original.map { format([$0]) }
        let after = parsed.map { format([$0]) }
        let difference = after.difference(from: before)
        let removals = Set(difference.removals.compactMap { change -> Int? in
            if case .remove(let offset, _, _) = change { return offset }
            return nil
        })
        let insertions = Set(difference.insertions.compactMap { change -> Int? in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        var preserved = original.indices.filter { !removals.contains($0) }.makeIterator()
        let merged = parsed.enumerated().map { index, line -> LyricLine in
            guard !insertions.contains(index), let match = preserved.next() else { return line }
            return original[match]
        }
        let ids = Dictionary(uniqueKeysWithValues: zip(parsed.map(\.id), merged.map(\.id)))
        return zip(parsed, merged).map { fresh, original in
            var line = original
            line.backingFor = fresh.backingFor.flatMap { ids[$0] }
            return line
        }
    }

    static func recognizedHeading(_ text: String) -> String? {
        heading(text, allowBare: false, knownOnly: true)
    }

    static let sectionSuggestions = ["Intro", "Verse", "Pre-Chorus", "Chorus", "Post-Chorus", "Hook",
                                     "Bridge", "Breakdown", "Interlude", "Instrumental", "Pre-Drop",
                                     "Drop", "Post-Drop", "Outro", "Non-Lyrical Vocals"]

    static func sectionNames(matching input: String) -> [String] {
        let query = key(input)
        let names = sectionSuggestions + parts.keys.sorted().filter { !sectionSuggestions.contains($0) }
        return query.isEmpty ? sectionSuggestions : names.filter { key($0).contains(query) }
    }

    static func sectionLabel(_ name: String, singers: String = "") -> String? {
        let label = name.stripped
        guard !label.isEmpty else { return nil }
        let number = label.firstMatch(of: #/\d+$/#)
        let base = number.map { String(label[..<$0.range.lowerBound]).stripped } ?? label
        let normalized: String
        if let canonical = standardNames[key(base)] ?? aliases[key(base)] {
            normalized = canonical + (number.map { " " + String($0.output) } ?? "")
        } else { normalized = label }
        let voices = singers.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return voices.isEmpty ? normalized : "\(normalized) - \(voices.prefix(80))"
    }

    static func sectionFields(_ label: String) -> (name: String, singers: String) {
        guard let split = label.firstMatch(of: #/\s+[-–—]\s+|:\s*/#) else { return (label, "") }
        return (String(label[..<split.range.lowerBound]).stripped, String(label[split.range.upperBound...]).stripped)
    }

    private static func heading(_ text: String, allowBare: Bool, knownOnly: Bool = false) -> String? {
        let bracketed = text.first == "[" && text.last == "]" && !text.dropFirst().dropLast().contains("]")
        guard bracketed || allowBare else { return nil }
        let raw = bracketed ? String(text.dropFirst().dropLast()).stripped : text
        guard !raw.isEmpty else { return nil }
        let fields = raw.replacingOccurrences(of: #"\s+[–—-]\s+"#, with: ":", options: .regularExpression)
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = fields.first else { return nil }
        let name = first.replacingOccurrences(of: #"\s*\([^)]*\)\s*|\s+\d+$"#, with: "", options: .regularExpression).stripped
        let token = key(name)
        guard let part = standardNames[token] ?? (bracketed ? aliases[token] : nil) else {
            return bracketed && !knownOnly ? raw : nil
        }
        if bracketed, fields.count > 1, !String(fields[1]).stripped.isEmpty {
            return "\(part) - \(String(fields[1].prefix(80)).stripped)"
        }
        return part
    }

    private static func key(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: #"[\s\p{Pd}]+"#, with: "", options: .regularExpression)
    }

    private static func enclosed(_ text: String) -> Bool {
        guard text.first == "(", text.last == ")" else { return false }
        var depth = 0
        for index in text.indices {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                depth -= 1
                if depth == 0, text.index(after: index) != text.endIndex { return false }
            }
        }
        return depth == 0
    }

    private static func pieces(_ body: String) -> [LyricWord] {
        var words = [LyricWord]()
        for token in body.split(whereSeparator: \.isWhitespace) {
            let parts = token.split(separator: "|").flatMap { CreatorSyllables.characters(String($0)) }
            for (index, part) in parts.enumerated() {
                let runsOn = words.last?.text.firstMatch(of: #/[\p{L}\p{N}’']-$/#) != nil
                let space = !words.isEmpty && index == 0 && !runsOn ? " " : ""
                words.append(LyricWord(text: space + part, start: 0, end: 0))
            }
        }
        return words
    }
}
