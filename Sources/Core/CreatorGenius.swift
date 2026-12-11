import Foundation

enum CreatorGenius: String, CaseIterable, Identifiable, Sendable {
    case lyrics, sections, fixes

    var id: Self { self }
    var title: String {
        switch self {
        case .lyrics: return "Lyrics from Genius"
        case .sections: return "Sections from Genius"
        case .fixes: return "Lyric fixes from Genius"
        }
    }

    static func url(for song: Song, open: Bool = false) -> URL {
        var query = [
            URLQueryItem(name: "v", value: "3"),
            URLQueryItem(name: "title", value: song.title),
            URLQueryItem(name: "artist", value: song.artistCredits?.first?.name ?? song.artist)
        ]
        if open { query.append(.init(name: "open", value: "1")) }
        return LyricsHTTP.url(host: "lyssna.org", path: "/genius", query: query)
    }

    static func fetch(for song: Song) async throws -> String {
        struct Reply: Decodable { let text: String }
        let response = try await LyricsHTTP().request(url(for: song))
        let message = "Genius lyrics are unavailable for this track."
        guard response.succeeded, let reply = try? response.decode(Reply.self), !reply.text.stripped.isEmpty else {
            throw LyricsServiceError.unavailable(message)
        }
        guard reply.text.utf8.count <= 1_000_000 else { throw LyricsServiceError.responseTooLarge }
        return reply.text
    }

    static func lines(_ text: String, for song: Song) -> [LyricLine] {
        let plain = text.replacingOccurrences(of: "[\u{E000}-\u{E003}]", with: "", options: .regularExpression)
        var lines = CreatorLyricText.parse(plain, bareSections: false)
        let main = song.artistCredits?.first?.name ?? song.artist
        var current = Singer.lead
        for index in lines.indices {
            if let section = lines[index].section {
                let fields = section.components(separatedBy: " - ")
                let first = fields.dropFirst().joined(separator: " - ").firstMatch(of: #/^(.+?)(?:\s*(?:,|&|\band\b)|$)/#)?.1
                current = first.map { String($0).stripped.localizedCaseInsensitiveCompare(main) == .orderedSame ? .lead : .duet } ?? .lead
            }
            lines[index].singer = current
        }
        return lines
    }

    func proposals(for draft: [LyricLine], text: String, song: Song) -> [LyricLine] {
        let reference = Self.lines(text, for: song)
        switch self {
        case .lyrics: return reference
        case .sections, .fixes:
            return Self.align(draft, reference: reference, sections: self == .sections)
        }
    }

    private struct Word {
        let name: String
        let line: Int
    }

    private static func words(_ lines: [LyricLine], includeBacking: Bool) -> [Word] {
        var result = [Word]()
        for (index, line) in lines.enumerated() where includeBacking || !line.backing {
            for token in line.text.matches(of: #/[\p{L}\p{N}][\p{L}\p{N}\p{M}'’]*/#) {
                let name = String(token.output).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .replacingOccurrences(of: "’", with: "'")
                result.append(Word(name: name, line: index))
                if result.count > 4_000 { return result }
            }
        }
        return result
    }

    private static func align(_ draft: [LyricLine], reference: [LyricLine], sections: Bool) -> [LyricLine] {
        let ours = words(draft, includeBacking: !sections)
        let theirs = words(reference, includeBacking: !sections)
        guard !ours.isEmpty, !theirs.isEmpty, ours.count <= 4_000, theirs.count <= 4_000 else { return draft }
        let difference = theirs.map(\.name).difference(from: ours.map(\.name))
        let removed = Set(difference.removals.map(offset))
        let inserted = Set(difference.insertions.map(offset))
        let matched = zip(ours.indices.filter { !removed.contains($0) }, theirs.indices.filter { !inserted.contains($0) })
        var updated = draft
        if sections {
            var headings = reference.indices.filter { reference[$0].section != nil }.makeIterator()
            var heading = headings.next()
            var applied = Set<Int>()
            for (ourIndex, theirIndex) in matched {
                guard let start = heading, start <= theirs[theirIndex].line else { continue }
                // A heading with no matched words in its section gives way to the next.
                var nearest = start
                heading = headings.next()
                while let next = heading, next <= theirs[theirIndex].line {
                    nearest = next
                    heading = headings.next()
                }
                let row = ours[ourIndex].line
                if applied.insert(row).inserted { updated[row].section = reference[nearest].section }
            }
        } else {
            let draftCounts = Dictionary(grouping: ours, by: \.line).mapValues(\.count)
            let referenceCounts = Dictionary(grouping: theirs, by: \.line).mapValues(\.count)
            let pairs = Dictionary(grouping: matched, by: { ours[$0.0].line })
            for (row, matches) in pairs {
                guard let first = matches.first else { continue }
                let source = theirs[first.1].line
                guard matches.count == draftCounts[row], matches.count == referenceCounts[source],
                      matches.allSatisfy({ theirs[$0.1].line == source }) else { continue }
                applyPunctuation(to: &updated[row], reference: reference[source])
            }
        }
        return updated
    }

    private static func offset(_ change: CollectionDifference<String>.Change) -> Int {
        switch change {
        case .insert(let index, _, _), .remove(let index, _, _): return index
        }
    }

    private static func applyPunctuation(to line: inout LyricLine, reference: LyricLine) {
        let uppercase = reference.text.first(where: \.isLetter)?.isUppercase == true
        let dropComma = line.text.last == "," && reference.text.last != ","
        func capitalize(_ text: String) -> String {
            guard uppercase, let first = text.firstIndex(where: \.isLetter) else { return text }
            var capitalized = text
            capitalized.replaceSubrange(first...first, with: String(text[first]).uppercased())
            return capitalized
        }
        if let first = line.words.firstIndex(where: { $0.text.contains(where: \.isLetter) }) {
            line.words[first].text = capitalize(line.words[first].text)
        }
        if dropComma, let last = line.words.indices.last, line.words[last].text.last == "," {
            line.words[last].text.removeLast()
        }
        line.text = capitalize(dropComma ? String(line.text.dropLast()) : line.text)
    }
}
