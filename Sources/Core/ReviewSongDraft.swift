import Foundation

enum ReviewSongDraft {
    static func merge(_ draft: LyricDocument, into submission: LyricDocument) -> LyricDocument? {
        guard !draft.instrumental, !submission.instrumental else { return nil }
        let submitted = lyricRows(submission.lines)
        let saved = lyricRows(draft.lines)
        guard !submitted.isEmpty, submitted.count == saved.count else { return nil }

        let ids = Dictionary(zip(saved.map(\.id), submitted.map(\.id)), uniquingKeysWith: { first, _ in first })
        let hasSections = saved.contains { $0.section != nil }
        let leadIDs = Set(saved.filter { !$0.backing }.map(\.id))
        var result = submission
        result.lines = []
        for (original, draft) in zip(submitted, saved) {
            var line = original
            guard let words = mergeWords(words(in: draft), into: words(in: original)) else { return nil }
            line.text = words.map(\.text).joined()
            line.words = original.words.isEmpty ? [] : words
            line.section = hasSections ? draft.section : original.section
            line.singer = draft.singer
            line.backing = draft.backing
            line.backingFor = draft.backing ? draft.backingFor.flatMap { leadIDs.contains($0) ? ids[$0] : nil } : nil
            result.lines.append(line)
        }
        return result
    }

    private static func lyricRows(_ lines: [LyricLine]) -> [LyricLine] {
        var section: String?
        return lines.compactMap { line in
            if let heading = line.section { section = heading }
            guard !line.text.stripped.isEmpty else { return nil }
            var row = line
            row.section = section
            section = nil
            return row
        }
    }

    private static func words(in line: LyricLine) -> [LyricWord] {
        if !line.words.isEmpty { return line.words }
        return line.text.matches(of: #/\s*\S+/#).map {
            LyricWord(text: String($0.output), start: 0, end: 0)
        }
    }

    private static func compact(_ word: LyricWord) -> String {
        String(word.text.filter { !$0.isWhitespace })
    }

    private static func key(_ word: LyricWord) -> String {
        let text = compact(word).lowercased()
        let significant = text.filter { $0.isLetter || $0.isNumber }
        return significant.isEmpty ? text : significant
    }

    private static func mergeWords(_ draft: [LyricWord], into submitted: [LyricWord]) -> [LyricWord]? {
        guard !draft.isEmpty, !submitted.isEmpty else { return nil }
        let oldText = submitted.map(compact)
        let newText = draft.map(compact)
        if oldText.joined() == newText.joined() {
            var remaining = newText[0].count
            var index = 0
            var merged = [LyricWord]()
            for (word, text) in zip(submitted, oldText) {
                while remaining == 0, index < draft.count - 1 {
                    index += 1
                    remaining = newText[index].count
                }
                let singer = draft[index].singer
                var characters = text.count
                while characters > remaining {
                    characters -= remaining
                    index += 1
                    guard index < draft.count, draft[index].singer == singer else { return nil }
                    remaining = newText[index].count
                }
                remaining -= characters
                var updated = word
                updated.singer = singer
                merged.append(updated)
            }
            return merged
        }

        guard draft.count == submitted.count else { return nil }
        let pairs = zip(submitted, draft)
        let anchors = pairs.filter { key($0.0) == key($0.1) }.count
        guard anchors > submitted.count / 2 else { return nil }
        return pairs.map { original, draft in
            var updated = original
            updated.text = draft.text
            updated.singer = draft.singer
            return updated
        }
    }
}
