import Foundation

enum GeniusLyrics {
    private struct Glyph {
        let character: Character
        let style: Int
    }

    static func parse(_ text: String, for song: Song) -> [LyricLine] {
        let main = song.artistCredits?.first?.name ?? song.artist
        var artists = [artistKey(main)] + (song.artistCredits?.dropFirst().map { artistKey($0.name) } ?? [])
        artists = artists.reduce(into: []) { names, name in
            if !names.contains(name) { names.append(name) }
        }
        var voices = [Singer.lead]
        var pending: String?
        var anchor: UUID?
        var lines = [LyricLine]()
        for row in styledRows(text) {
            let plain = String(row.map(\.character)).stripped
            guard !plain.isEmpty else { continue }
            if plain.first == "[", plain.last == "]", !plain.dropFirst().dropLast().contains("]") {
                if let pending { lines.append(LyricLine(text: "", section: pending)) }
                let header = String(plain.dropFirst().dropLast()).stripped
                let normalized = CreatorLyricText.recognizedHeading(plain)
                let fields = normalized?.components(separatedBy: " - ") ?? []
                let nameOnly = normalized == nil && header.contains(where: \.isLetter) && !header.contains(":") && !header.contains("?")
                pending = normalized ?? (nameOnly ? "Verse - \(header)" : header)
                let names = nameOnly ? header : fields.dropFirst().joined(separator: " - ")
                voices = singers(names, artists: &artists)
                anchor = nil
                continue
            }
            for (glyphs, backing) in vocalRows(row) {
                guard let line = lyricLine(glyphs, backing: backing, parent: anchor, section: pending, voices: voices) else { continue }
                lines.append(line)
                pending = nil
                if !line.backing { anchor = line.id }
                if lines.count >= 2_000 { return Array(lines.prefix(2_000)) }
            }
        }
        if let pending, !pending.isEmpty { lines.append(LyricLine(text: "", section: pending)) }
        return Array(lines.prefix(2_000))
    }

    private static func artistKey(_ name: String) -> String {
        name.stripped.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func singers(_ names: String, artists: inout [String]) -> [Singer] {
        let voices = names.replacingOccurrences(of: #"\s*(?:,|&|\band\b)\s*"#, with: "\n",
                                                 options: [.regularExpression, .caseInsensitive])
            .split(whereSeparator: \.isNewline).map { artistKey(String($0)) }.filter { !$0.isEmpty }
        return voices.isEmpty ? [.lead] : voices.map { name in
            if !artists.contains(name) { artists.append(name) }
            return switch artists.firstIndex(of: name) {
            case 0: .lead
            case 1: .duet
            default: .third
            }
        }
    }

    private static func styledRows(_ text: String) -> [[Glyph]] {
        var italic = false
        var bold = false
        return text.split(whereSeparator: \.isNewline).prefix(4_000).map { row in
            row.compactMap { character in
                switch character {
                case "\u{E000}": italic = true
                case "\u{E001}": italic = false
                case "\u{E002}": bold = true
                case "\u{E003}": bold = false
                default: return Glyph(character: character, style: bold ? 2 : italic ? 1 : 0)
                }
                return nil
            }
        }
    }

    private static func vocalRows(_ row: [Glyph]) -> [([Glyph], Bool)] {
        var main = [Glyph]()
        var backing = [[Glyph]]()
        var group = [Glyph]()
        var depth = 0
        for glyph in row {
            switch glyph.character {
            case "(", "（":
                if depth > 0 { group.append(glyph) }
                depth += 1
            case ")", "）":
                guard depth > 0 else { return [(row, false)] }
                depth -= 1
                if depth > 0 { group.append(glyph) }
                else {
                    backing.append(group)
                    group.removeAll(keepingCapacity: true)
                    main.append(Glyph(character: " ", style: glyph.style))
                }
            default:
                if depth > 0 { group.append(glyph) } else { main.append(glyph) }
            }
        }
        guard depth == 0, !backing.isEmpty else { return [(row, false)] }
        return [(main, false)] + backing.flatMap { $0.split { $0.character == ";" }.map { (Array($0), true) } }
    }

    private static func lyricLine(_ glyphs: [Glyph], backing: Bool, parent: UUID?, section: String?, voices: [Singer]) -> LyricLine? {
        var words = [LyricWord]()
        for token in glyphs.split(whereSeparator: { $0.character.isWhitespace }) {
            let parts = token.split { $0.character == "|" }
            for (index, part) in parts.enumerated() {
                guard let first = part.first else { continue }
                let style = (part.first { $0.character.isLetter } ?? first).style
                let voice = voices.indices.contains(style) ? voices[style] : voices[0]
                let split = CreatorSyllables.characters(String(part.map(\.character)))
                for (piece, text) in split.enumerated() {
                    let joins = words.last?.text.firstMatch(of: #/[\p{L}\p{N}’']-$/#) != nil
                    let punctuation = text.first.map { ",.!?，。！？".contains($0) } == true
                    let space = words.isEmpty || index > 0 || piece > 0 || joins || punctuation ? "" : " "
                    words.append(LyricWord(text: space + text, start: 0, end: 0, singer: voice))
                }
            }
        }
        guard let first = words.first else { return nil }
        let singer = first.singer ?? .lead
        for index in words.indices where words[index].singer == singer { words[index].singer = nil }
        return LyricLine(text: words.map(\.text).joined(), words: words, singer: singer, backing: backing,
                         backingFor: backing ? parent : nil, section: section)
    }
}
