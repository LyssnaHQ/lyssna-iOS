import CryptoKit
import Foundation

enum BracketVocals {
    private static let brackets: [Character: Character] = ["(": ")", "（": "）", "[": "]", "【": "】", "{": "}"]

    static func split(_ lines: [LyricLine], preserveStandalone: Bool) -> [LyricLine] {
        var output = [LyricLine]()
        var pending = [LyricLine]()
        var lastLead: UUID?
        for line in lines {
            if line.backing {
                output.append(line)
                continue
            }
            let parts = separated(line)
            if let parts, parts.lead == nil, !preserveStandalone, line.section == nil {
                pending.append(contentsOf: parts.backing)
                continue
            }
            let lead = parts?.lead ?? line
            output.append(lead)
            lastLead = lead.id
            if !pending.isEmpty {
                output.append(contentsOf: attached(pending, to: lead.id))
                pending.removeAll()
            }
            if let parts, parts.lead != nil { output.append(contentsOf: attached(parts.backing, to: lead.id)) }
            if output.count > 2_000 { return lines }
        }
        if !pending.isEmpty {
            guard let lastLead, output.count + pending.count <= 2_000 else { return lines }
            output.append(contentsOf: attached(pending, to: lastLead))
        }
        return output
    }

    private static func attached(_ lines: [LyricLine], to lead: UUID) -> [LyricLine] {
        lines.map { line in
            var attached = line
            attached.backingFor = lead
            return attached
        }
    }

    private static func separated(_ line: LyricLine) -> (lead: LyricLine?, backing: [LyricLine])? {
        guard line.text.contains(where: { brackets[$0] != nil }), !line.words.isEmpty,
              line.romanizedWords?.isEmpty != false, line.romanization.stripped.isEmpty,
              line.translationWords?.isEmpty != false else { return nil }
        let text = line.words.map(\.text).joined()
        guard text.stripped == line.text.stripped else { return nil }
        var groups = [Int?]()
        var stack = [Character]()
        var group = 0
        for character in line.words.flatMap(\.text) {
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
            return LyricLine(id: id(for: line.id, part: index), text: words.map(\.text).joined().stripped,
                             start: start, end: end, words: words, translation: sections[0].isEmpty && index == 0 ? line.translation : "",
                             singer: line.singer, backing: true)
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
