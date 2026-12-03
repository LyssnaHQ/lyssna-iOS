import Foundation

/// The desktop marker's handoff and ink timing, expressed in playback seconds.
enum HighlighterTiming {
    static func words(for line: LyricLine, endingAt end: TimeInterval) -> [LyricWord] {
        if !line.words.isEmpty { return line.words }
        let pieces = line.text.split(whereSeparator: \.isWhitespace)
        guard !pieces.isEmpty else { return [] }
        let weights = pieces.map { max(1, $0.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count) }
        let beat = max(0, end - line.start) / Double(weights.reduce(0, +))
        var start = line.start
        return pieces.enumerated().map { index, word in
            let finish = start + beat * Double(weights[index])
            defer { start = finish }
            return LyricWord(text: (index == 0 ? "" : " ") + word, start: start, end: finish)
        }
    }

    static func strokeEnd(start: TimeInterval, end: TimeInterval, following: TimeInterval?) -> TimeInterval {
        guard let following, following > start, end - following <= 0.085, following - end <= 0.045 else { return end }
        let handoff = min(end, following)
        return handoff - min(0.042, (handoff - start) * 0.2)
    }

    static func progress(at time: TimeInterval, start: TimeInterval, end: TimeInterval) -> Double {
        min(1, max(0, (time - start) / max(0.001, end - start)))
    }

    static func alpha(widthEm: Double, duration: TimeInterval) -> Double {
        min(0.8, max(0.66, 0.8 - 0.016 * widthEm / max(0.05, duration)))
    }

    static func depth(widthEm: Double, duration: TimeInterval) -> Double {
        min(0.42, max(0, 0.42 - 0.05 * widthEm / max(0.05, duration)))
    }

    static func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}
