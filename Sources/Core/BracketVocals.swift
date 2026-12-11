import CryptoKit
import Foundation

enum BracketVocals {
    private static let brackets: [Character: Character] = ["(": ")", "（": "）", "[": "]", "【": "】", "{": "}"]
    private static let punctuation = Set(".,;:!?…，。！？、；：")

    private struct PhraseSlice {
        let range: Range<Int>
        let id: UUID
    }

    static func placeLinkedVocals(_ lines: [LyricLine]) -> [LyricLine] {
        let leadIDs = Set(lines.lazy.filter { !$0.backing }.map(\.id))
        let attached = Dictionary(grouping: lines.filter { $0.backing && $0.backingFor.map(leadIDs.contains) == true },
                                  by: \.backingFor)
        guard !attached.isEmpty else { return lines }
        return lines.flatMap { line in
            if line.backing { return line.backingFor.map(leadIDs.contains) == true ? [] : [line] }
            return [line] + (attached[line.id] ?? [])
        }
    }

    static func restoreDraftOrder(_ lines: [LyricLine], from source: [LyricLine]) -> [LyricLine] {
        guard let lastLead = lines.lastIndex(where: { !$0.backing }), lastLead < lines.count - 1 else { return lines }
        let body = lines[...lastLead]
        let tail = lines[(lastLead + 1)...]
        let sourceLeads = Dictionary(grouping: source.filter { !$0.backing }, by: \.id)
        var placements = [Int: [LyricLine]]()
        var moved = Set<Int>()

        for index in tail.indices {
            var vocal = lines[index]
            guard vocal.section == nil, vocal.start < vocal.end else { continue }
            let anchor: Int
            if let owner = vocal.backingFor {
                let matches = body.indices.filter { !lines[$0].backing && lines[$0].id == owner }
                guard matches.count == 1, let match = matches.first else { continue }
                anchor = match
            } else {
                let text = lyricText(vocal)
                let start = milliseconds(vocal.start)
                let end = milliseconds(vocal.end)
                func matchesVocal(_ line: LyricLine) -> Bool {
                    line.backing && milliseconds(line.start) == start && milliseconds(line.end) == end && lyricText(line) == text
                }
                guard tail.filter(matchesVocal).count == 1 else { continue }
                let matches = source.filter(matchesVocal)
                guard matches.count == 1, let owner = matches.first?.backingFor,
                      let leads = sourceLeads[owner], leads.count == 1, let original = leads.first else { continue }
                let originalText = lyricText(original)
                let anchors = body.indices.filter {
                    let line = lines[$0]
                    return !line.backing && line.start < original.end && line.end > original.start &&
                        lyricText(line) == originalText
                }
                guard anchors.count == 1, let match = anchors.first else { continue }
                anchor = match
                vocal.backingFor = lines[anchor].id
            }
            guard anchor < lastLead else { continue }
            var after = anchor
            while after < lastLead {
                let next = lines[after + 1]
                guard next.backing, next.section == nil, next.start <= vocal.start,
                      next.backingFor == nil || next.backingFor == vocal.backingFor else { break }
                after += 1
            }
            placements[after, default: []].append(vocal)
            moved.insert(index)
        }
        guard !moved.isEmpty else { return lines }
        return lines.indices.flatMap { index in
            moved.contains(index) ? [] : [lines[index]] + (placements[index] ?? [])
        }
    }

    private static func lyricText(_ line: LyricLine) -> String {
        line.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func milliseconds(_ time: TimeInterval) -> Double {
        (time * 1_000).rounded()
    }

    static func split(_ lines: [LyricLine], preserveStandalone: Bool, joinsAcrossLines: Bool = false) -> [LyricLine] {
        let phrases = joinsAcrossLines ? multilinePhrases(in: lines) : [:]
        let phraseIDs = Set(phrases.values.flatMap { $0.map(\.id) })
        var fragments = [UUID: Int]()
        var output = [LyricLine]()
        var pending = [LyricLine]()
        var lastLead: UUID?

        func append(_ backing: [LyricLine], to lead: UUID?) {
            for var line in backing {
                if phraseIDs.contains(line.id) {
                    if let earlier = fragments[line.id] {
                        join(&output[earlier], with: line)
                        continue
                    }
                    fragments[line.id] = output.count
                }
                line.backingFor = lead
                output.append(line)
            }
        }

        for (index, line) in lines.enumerated() {
            if line.backing {
                output.append(line)
                continue
            }
            let slices = phrases[index] ?? []
            let parts = separated(line, slices: slices)
            if !slices.isEmpty, parts == nil {
                return split(lines, preserveStandalone: preserveStandalone)
            }
            if let parts, parts.lead == nil, !preserveStandalone, line.section == nil || !slices.isEmpty {
                pending.append(contentsOf: parts.backing)
                continue
            }
            let lead = parts?.lead ?? line
            output.append(lead)
            lastLead = lead.id
            if !pending.isEmpty {
                append(pending, to: lead.id)
                pending.removeAll()
            }
            if let parts, parts.lead != nil { append(parts.backing, to: lead.id) }
            if output.count > 2_000 { return lines }
        }
        if !pending.isEmpty {
            guard lastLead != nil || !phraseIDs.isEmpty else { return lines }
            append(pending, to: lastLead)
        }
        return output.count <= 2_000 ? output : lines
    }

    private static func join(_ phrase: inout LyricLine, with continuation: LyricLine) {
        if let last = phrase.words.indices.last, let final = phrase.words[last].text.stripped.last,
           !punctuation.contains(final) {
            phrase.words[last].text += ","
        }
        var words = continuation.words
        if !words.isEmpty { words[0].text = " " + words[0].text }
        phrase.words.append(contentsOf: words)
        phrase.text = phrase.words.map(\.text).joined().stripped
        phrase.end = max(phrase.end, continuation.end)
        if !continuation.translation.stripped.isEmpty {
            if !phrase.translation.stripped.isEmpty { phrase.translation += " " }
            phrase.translation += continuation.translation
        }
    }

    private static func compatibleCharacters(_ line: LyricLine) -> [Character]? {
        guard !line.backing, !line.words.isEmpty,
              line.romanizedWords?.isEmpty != false, line.romanization.stripped.isEmpty,
              line.translationWords?.isEmpty != false else { return nil }
        let text = line.words.map(\.text).joined()
        return text.stripped == line.text.stripped ? line.words.flatMap(\.text) : nil
    }

    private static func multilinePhrases(in lines: [LyricLine]) -> [Int: [PhraseSlice]] {
        var rows = [Int: [PhraseSlice]]()
        var stack = [Character]()
        var start: (row: Int, column: Int)?
        var previousSinger: Singer?
        for (row, line) in lines.enumerated() {
            let characters = compatibleCharacters(line)
            if line.singer != previousSinger || line.section != nil || characters == nil {
                stack.removeAll()
                start = nil
            }
            previousSinger = line.singer
            guard let characters else { continue }
            for (column, character) in characters.enumerated() {
                if let closing = brackets[character] {
                    if stack.isEmpty, character == "(" || character == "（" { start = (row, column) }
                    stack.append(closing)
                } else if brackets.values.contains(character) {
                    guard stack.last == character else {
                        stack.removeAll()
                        start = nil
                        continue
                    }
                    stack.removeLast()
                    guard stack.isEmpty, let opening = start else { continue }
                    start = nil
                    guard opening.row < row else { continue }
                    let phraseID = id(for: lines[opening.row].id, part: -opening.column - 1)
                    let afterClosing = column + 1
                    let suffix = characters[afterClosing...].filter { !$0.isWhitespace }
                    let end = suffix.allSatisfy(punctuation.contains) ? characters.count : afterClosing
                    for covered in opening.row...row {
                        let lower = covered == opening.row ? opening.column : 0
                        let upper = covered == row ? end : lines[covered].words.reduce(0) { $0 + $1.text.count }
                        rows[covered, default: []].append(PhraseSlice(range: lower..<upper, id: phraseID))
                    }
                }
            }
        }
        return rows
    }

    private static func separated(_ line: LyricLine, slices: [PhraseSlice]) -> (lead: LyricLine?, backing: [LyricLine])? {
        guard !slices.isEmpty || line.text.contains(where: { brackets[$0] != nil }),
              let characters = compatibleCharacters(line) else { return nil }
        var groups = [Int?]()
        var stack = [Character]()
        var group = 0
        var phraseIDs = [Int: UUID]()
        var remaining = slices[...]
        for (index, character) in characters.enumerated() {
            if let slice = remaining.first, slice.range.contains(index) {
                if index == slice.range.lowerBound {
                    group += 1
                    phraseIDs[group] = slice.id
                }
                groups.append(brackets[character] != nil || brackets.values.contains(character) ? nil : group)
                if index + 1 == slice.range.upperBound { remaining.removeFirst() }
                continue
            }
            if let close = brackets[character] {
                if stack.isEmpty { group += 1 }
                stack.append(close)
                groups.append(nil)
            } else if brackets.values.contains(character) {
                guard stack.last == character else { return nil }
                stack.removeLast()
                groups.append(nil)
            } else {
                groups.append(stack.isEmpty ? 0 : group)
            }
        }
        guard stack.isEmpty, group > 0 else { return nil }

        var sections = [[LyricWord]](repeating: [], count: group + 1)
        var offset = 0
        for word in line.words {
            let characters = Array(word.text)
            let voicedIndices = characters.indices.filter { groups[offset + $0] != nil && !characters[$0].isWhitespace }
            var start = 0
            while start < characters.count {
                let group = groups[offset + start]
                var end = start + 1
                while end < characters.count, groups[offset + end] == group { end += 1 }
                if let group {
                    var part = word
                    part.text = String(characters[start..<end])
                    let duration = max(0, word.end - word.start)
                    // Brackets attached to a single word have no sung duration.
                    if let first = voicedIndices.first, let last = voicedIndices.last, first < last,
                       voicedIndices.contains(where: { groups[offset + $0] != group }) {
                        part.start += duration * Double(max(start, first) - first) / Double(last - first + 1)
                        part.end = word.start + duration * Double(min(end, last + 1) - first) / Double(last - first + 1)
                    }
                    if !part.text.stripped.isEmpty || !sections[group].isEmpty { sections[group].append(part) }
                }
                start = end
            }
            offset += characters.count
        }

        func clean(_ words: [LyricWord]) -> [LyricWord] {
            var result = words
            while let last = result.last, last.text.stripped.isEmpty { result.removeLast() }
            if let index = result.indices.first {
                result[index].text = String(result[index].text.drop(while: \.isWhitespace))
            }
            return result
        }
        let backing = sections.dropFirst().enumerated().compactMap { index, pieces -> LyricLine? in
            let words = clean(pieces)
            guard let start = words.map(\.start).min(), let end = words.map(\.end).max() else { return nil }
            return LyricLine(id: phraseIDs[index + 1] ?? id(for: line.id, part: index), text: words.map(\.text).joined().stripped,
                             start: start, end: end, words: words, translation: sections[0].isEmpty && index == 0 ? line.translation : "",
                             singer: line.singer, backing: true,
                             section: sections[0].isEmpty && index == 0 && !slices.isEmpty ? line.section : nil)
        }
        guard !backing.isEmpty else { return nil }
        var lead = line
        lead.words = clean(sections[0])
        lead.text = lead.words.map(\.text).joined().stripped
        return (lead.text.isEmpty ? nil : lead, backing)
    }

    private static func id(for source: UUID, part: Int) -> UUID {
        let bytes = Array(SHA256.hash(data: Data("\(source.uuidString):\(part)".utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
