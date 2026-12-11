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

    struct Proposal: Sendable {
        var lines: [LyricLine]
        var missing = [MissingLine]()
        var backingLines = [Int: [LyricLine]]()
    }

    struct MissingLine: Identifiable, Sendable {
        let index: Int
        let line: LyricLine
        var id: UUID { line.id }
    }

    func proposals(for draft: [LyricLine], text: String, song: Song) -> Proposal {
        let reference = GeniusLyrics.parse(text, for: song)
        switch self {
        case .lyrics: return Proposal(lines: reference)
        case .sections, .fixes:
            return Self.align(draft, reference: reference, sections: self == .sections)
        }
    }

    private struct Word {
        let name: String
        let line: Int
    }

    private static func tokens(_ text: String, limit: Int = 4_001) -> [String] {
        text.matches(of: #/[\p{L}\p{N}][\p{L}\p{N}\p{M}'’]*/#).prefix(limit).map { token in
            String(token.output).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .replacingOccurrences(of: "’", with: "'")
        }
    }

    private static func words(_ lines: [LyricLine], includeBacking: Bool) -> [Word] {
        var result = [Word]()
        for (index, line) in lines.enumerated() where includeBacking || !line.backing {
            for name in tokens(line.text, limit: 4_001 - result.count) {
                result.append(Word(name: name, line: index))
                if result.count > 4_000 { return result }
            }
        }
        return result
    }

    private static func align(_ draft: [LyricLine], reference: [LyricLine], sections: Bool) -> Proposal {
        let ours = words(draft, includeBacking: !sections)
        let theirs = words(reference, includeBacking: !sections)
        guard !ours.isEmpty, !theirs.isEmpty, ours.count <= 4_000, theirs.count <= 4_000 else {
            return Proposal(lines: draft)
        }
        let difference = theirs.map(\.name).difference(from: ours.map(\.name))
        let removed = Set(difference.removals.map(offset))
        let inserted = Set(difference.insertions.map(offset))
        let matched = zip(ours.indices.filter { !removed.contains($0) }, theirs.indices.filter { !inserted.contains($0) })
        var updated = draft
        let draftCounts = Dictionary(grouping: ours, by: \.line).mapValues(\.count)
        let referenceCounts = Dictionary(grouping: theirs, by: \.line).mapValues(\.count)
        let pairs = Dictionary(grouping: matched, by: { ours[$0.0].line })
        let mapped = pairs.compactMapValues { matches -> Int? in
            guard let first = matches.first else { return nil }
            let row = ours[first.0].line
            let source = theirs[first.1].line
            return matches.count == draftCounts[row] && matches.count == referenceCounts[source] &&
                matches.allSatisfy { theirs[$0.1].line == source } ? source : nil
        }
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
            var sectionHasSingers = false
            let attributed = Set(reference.indices.filter { index in
                if let section = reference[index].section {
                    sectionHasSingers = !CreatorLyricText.sectionFields(section).singers.isEmpty
                }
                return sectionHasSingers
            })
            for (row, source) in mapped where attributed.contains(source) {
                applyVoices(to: &updated[row], reference: reference[source])
            }
        } else {
            for (row, matches) in pairs {
                guard let first = matches.first else { continue }
                let source = theirs[first.1].line
                guard let total = draftCounts[row], total == referenceCounts[source], matches.count > total / 2,
                      matches.allSatisfy({ theirs[$0.1].line == source }) else { continue }
                if matches.count < total { applyWholeWordFixes(to: &updated[row], reference: reference[source]) }
                applyPunctuation(to: &updated[row], reference: reference[source])
            }
            let referenceRows = Dictionary(reference.enumerated().map { ($0.element.id, $0.offset) },
                                           uniquingKeysWith: { first, _ in first })
            let draftRows = Dictionary(mapped.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
            let existingParents = Set(updated.compactMap(\.backingFor))
            for (row, source) in mapped where !updated[row].backing && reference[source].backing {
                guard !existingParents.contains(updated[row].id),
                      let parent = reference[source].backingFor,
                      let referenceParent = referenceRows[parent], let draftParent = draftRows[referenceParent],
                      !updated[draftParent].backing else { continue }
                updated[row].backing = true
                updated[row].backingFor = updated[draftParent].id
            }
            let referenceBacking = Dictionary(grouping: reference.filter { $0.backing && $0.backingFor != nil }, by: \.backingFor)
            let backingAlreadyPresent = Dictionary(grouping: draft.filter(\.backing), by: \.backingFor)
            var backingLines = [Int: [LyricLine]]()
            for (row, matches) in pairs where !updated[row].backing {
                let sources = Set(matches.map { theirs[$0.1].line }.filter { !reference[$0].backing })
                guard sources.count == 1, let source = sources.first,
                      let candidates = referenceBacking[reference[source].id],
                      let split = splitBacking(updated[row], lead: reference[source], candidates: candidates,
                                               existing: backingAlreadyPresent[updated[row].id] ?? []) else { continue }
                updated[row] = split.lead
                backingLines[row] = split.backing
            }
            let matches = Dictionary(grouping: matched, by: { theirs[$0.1].line })
                .mapValues { $0.map { ours[$0.0].line } }
            let parents = Dictionary(uniqueKeysWithValues: draftRows.map { (reference[$0.key].id, draft[$0.value].id) })
            let missing = mapped.isEmpty ? [] : missingLines(reference, ours: ours, theirs: theirs,
                                                             matches: matches, parents: parents)
            return Proposal(lines: updated, missing: missing, backingLines: backingLines)
        }
        return Proposal(lines: updated)
    }

    private static func splitBacking(_ line: LyricLine, lead: LyricLine, candidates: [LyricLine],
                                     existing: [LyricLine]) -> (lead: LyricLine, backing: [LyricLine])? {
        guard line.words.count > 1, line.words.allSatisfy(\.hasTiming),
              line.romanizedWords?.isEmpty != false, line.displayTranslationWords?.isEmpty != false else { return nil }
        // A timed syllable belongs to the whole word that begins at the preceding space.
        var groups = [[LyricWord]]()
        for word in line.words {
            if groups.isEmpty || word.text.first?.isWhitespace == true || groups.last?.last?.text.last?.isWhitespace == true {
                groups.append([word])
            } else {
                groups[groups.count - 1].append(word)
            }
        }
        let groupTokens = groups.map { tokens($0.map(\.text).joined()) }
        let leadTokens = tokens(lead.text)
        guard !leadTokens.isEmpty, groupTokens.flatMap({ $0 }) == tokens(line.text) else { return nil }
        var consumed = Set<Int>()
        var backing = [LyricLine]()
        for candidate in candidates {
            let expected = tokens(candidate.text)
            guard !expected.isEmpty, !existing.contains(where: { tokens($0.text) == expected }) else { continue }
            let ranges = groupTokens.indices.compactMap { start -> Range<Int>? in
                guard groupTokens[start].first == expected.first else { return nil }
                var offset = 0
                for end in start..<groups.count where offset < expected.count {
                    let group = groupTokens[end]
                    guard !consumed.contains(end), !group.isEmpty,
                          group.elementsEqual(expected.dropFirst(offset).prefix(group.count)) else { return nil }
                    offset += group.count
                    if offset == expected.count { return start..<(end + 1) }
                }
                return nil
            }
            guard ranges.count == 1, let range = ranges.first else { continue }
            var words = groups[range].flatMap { $0 }
            guard let first = words.first, let last = words.last else { continue }
            words[0].text = String(first.text.stripped.drop(while: { "(（".contains($0) }))
            words[words.count - 1].text = words[words.count - 1].text.replacing(
                #/[)）](?=[,，、.!?。！？…]*\s*$)/#, with: "")
            guard words.allSatisfy({ !$0.text.stripped.isEmpty }) else { continue }
            consumed.formUnion(range)
            backing.append(LyricLine(text: words.map(\.text).joined(), start: first.start, end: last.end,
                                     words: words, singer: line.singer, backing: true, backingFor: line.id))
        }
        let leadGroups = groups.indices.filter { !consumed.contains($0) }
        guard !backing.isEmpty, leadGroups.flatMap({ groupTokens[$0] }) == leadTokens else { return nil }
        var revised = line
        revised.words = leadGroups.flatMap { groups[$0] }
        revised.words[0].text = revised.words[0].text.stripped
        revised.text = revised.words.map(\.text).joined().stripped
        return (revised, backing.sorted { $0.start < $1.start })
    }

    private static func missingLines(_ reference: [LyricLine], ours: [Word], theirs: [Word],
                                     matches: [Int: [Int]], parents: [UUID: UUID]) -> [MissingLine] {
        let draftWords = Dictionary(grouping: ours, by: \.line).mapValues {
            Dictionary(grouping: $0, by: \.name).mapValues(\.count)
        }
        let referenceWords = Dictionary(grouping: theirs, by: \.line)
        var index = 0
        var result = [MissingLine]()
        for row in reference.indices {
            guard let words = referenceWords[row] else { continue }
            let hits = matches[row] ?? []
            if hits.count * 4 < words.count {
                let counts = Dictionary(grouping: words, by: \.name).mapValues(\.count)
                let nearby = (max(0, index - 5)..<(index + 4)).contains { neighbor in
                    guard let possible = draftWords[neighbor] else { return false }
                    let overlap = counts.reduce(0) { $0 + min($1.value, possible[$1.key, default: 0]) }
                    return overlap * 2 >= words.count
                }
                if !nearby {
                    var line = reference[row]
                    line.section = nil
                    if let parent = line.backingFor { line.backingFor = parents[parent] ?? parent }
                    result.append(MissingLine(index: index, line: line))
                }
            }
            if let end = hits.max() { index = max(index, end + 1) }
        }
        return result
    }

    private static func applyVoices(to line: inout LyricLine, reference: LyricLine) {
        let original = line.singer
        line.singer = reference.singer
        let source = reference.words.filter { !$0.text.stripped.isEmpty }
        let lengths = source.map { $0.text.filter { !$0.isWhitespace }.count }
        let target = line.words.map { $0.text.filter { !$0.isWhitespace }.count }
        guard !source.isEmpty, lengths.reduce(0, +) == target.reduce(0, +) else { return }
        var remaining = lengths[0]
        var cursor = 0
        for index in line.words.indices where target[index] > 0 {
            while remaining == 0, cursor + 1 < source.count {
                cursor += 1
                remaining = lengths[cursor]
            }
            let voice = source[cursor].singer ?? reference.singer
            var agrees = true
            var size = target[index]
            while size > remaining, cursor + 1 < source.count {
                size -= remaining
                cursor += 1
                remaining = lengths[cursor]
                agrees = agrees && (source[cursor].singer ?? reference.singer) == voice
            }
            remaining = max(0, remaining - size)
            let selected = agrees ? voice : line.words[index].singer ?? original
            line.words[index].singer = selected == line.singer ? nil : selected
        }
    }

    private static func applyWholeWordFixes(to line: inout LyricLine, reference: LyricLine) {
        guard line.romanizedWords?.isEmpty != false else { return }
        let pattern = #/[\p{L}\p{N}][\p{L}\p{N}\p{M}'’]*/#
        let corrections = reference.text.matches(of: pattern).map { String($0.output) }
        let originals = line.text.matches(of: pattern)
        guard originals.count == corrections.count else { return }
        let pairs = zip(originals, corrections)
        let changes = pairs.enumerated().filter {
            $0.element.0.output.caseInsensitiveCompare($0.element.1) != .orderedSame
        }
        guard !changes.isEmpty else { return }
        if line.words.isEmpty {
            for change in changes.reversed() {
                line.text.replaceSubrange(change.element.0.range, with: change.element.1)
            }
            return
        }
        // Only replace complete words. Joined pieces can have their own syllable timing.
        var groups = [[Int]]()
        for index in line.words.indices {
            let word = line.words[index]
            if index > 0, word.text.first?.isWhitespace == false, line.words[index - 1].text.last?.isWhitespace == false {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        let vocalGroups = groups.compactMap { indices -> [Int]? in
            let text = indices.map { line.words[$0].text }.joined()
            let tokens = text.matches(of: pattern)
            guard tokens.count == 1 else { return nil }
            return indices
        }
        guard vocalGroups.count == originals.count else { return }
        for change in changes {
            let indices = vocalGroups[change.offset]
            guard indices.count == 1, let index = indices.first,
                  let token = line.words[index].text.firstMatch(of: pattern),
                  token.output == change.element.0.output else { continue }
            line.words[index].text.replaceSubrange(token.range, with: change.element.1)
        }
        line.text = line.words.map(\.text).joined().stripped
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
