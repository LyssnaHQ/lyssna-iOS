import Foundation

enum AppleWordTiming {
    static func split(_ lines: inout [LyricLine]) -> Bool {
        var changed = false
        for index in lines.indices {
            let words = lines[index].words.flatMap(parts)
            if words.count > lines[index].words.count {
                lines[index].words = words
                changed = true
            }
            if let reading = lines[index].romanizedWords {
                lines[index].romanizedWords = reading.flatMap(parts)
            }
        }
        return changed
    }

    private static func parts(_ word: LyricWord) -> [LyricWord] {
        guard word.hasTiming else { return [word] }
        let text = word.text
        let tokens = text.matches(of: #/\S+\s*/#)
        var starts = [text.startIndex]
        for (index, token) in tokens.enumerated() {
            if index > 0 { starts.append(token.range.lowerBound) }
            // Keep a hyphen with its preceding syllable and preserve all spacing.
            for split in text[token.range].matches(of: #/[^\s-]-(?=[^\s-])/#) {
                starts.append(split.range.upperBound)
            }
        }
        guard starts.count > 1 else { return [word] }
        let pieces = zip(starts, starts.dropFirst() + [text.endIndex]).map { String(text[$0..<$1]) }
        let weights = pieces.map { piece in
            max(1, piece.filter { $0.isLetter || $0.isNumber }.utf16.count)
        }
        let total = Double(weights.reduce(0, +))
        var used = 0
        var start = word.start
        return zip(pieces, weights).map { piece, weight in
            used += weight
            let end = Double(used) == total ? word.end : word.start + (word.end - word.start) * Double(used) / total
            defer { start = end }
            return LyricWord(text: piece, start: start, end: end, singer: word.singer)
        }
    }
}
