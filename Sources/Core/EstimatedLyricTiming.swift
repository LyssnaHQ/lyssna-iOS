import AVFoundation
import Foundation
import NaturalLanguage

enum EstimatedLyricTiming {
    struct Token {
        let text: String
        let weight: Double
        let gap: Double
    }

    static func tokens(_ text: String) -> [Token] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let starts = tokenizer.tokens(for: text.startIndex..<text.endIndex).prefix(512).map(\.lowerBound)
        return starts.indices.map { index in
            let start = index == 0 ? text.startIndex : starts[index]
            let end = index + 1 == starts.count ? text.endIndex : starts[index + 1]
            let piece = String(text[start..<end])
            let letters = piece.filter { $0.isLetter || $0.isNumber }
            let weight = max(1, min(12, Double(letters.count)))
            let gap: Double
            if index + 1 == starts.count { gap = 0 }
            else if piece.stripped.last.map({ ".!?。！？…".contains($0) }) == true { gap = 2.0 }
            else if piece.stripped.last.map({ ",，、;；:：".contains($0) }) == true { gap = 1.1 }
            else { gap = 0 }
            return Token(text: piece, weight: pow(weight, 0.65), gap: gap)
        }
    }

    static func words(for line: LyricLine) -> [LyricWord] {
        let pieces = tokens(line.text)
        let total = pieces.reduce(0.0) { $0 + $1.weight + $1.gap }
        guard total > 0, line.end > line.start else { return [] }
        let unit = (line.end - line.start) / total
        var time = line.start
        return pieces.map { token in
            let start = time
            let end = min(line.end, start + token.weight * unit)
            time = end + token.gap * unit
            return LyricWord(text: token.text, start: start, end: end)
        }
    }

    static func refine(_ lines: [LyricLine], for song: Song, offset: TimeInterval) -> [UUID: [LyricWord]] {
        let coverage = CreatorRecordingCoverage(takes: CreatorTake.takes(for: song), duration: song.duration)
        guard !coverage.sections.isEmpty else { return [:] }
        let assistant = CreatorTimingAssistance(softness: 28, accuracy: 65)
        var files = [URL: AVAudioFile]()
        var updated = [UUID: [LyricWord]]()
        var remaining = 350
        for line in lines where line.words.count > 1 && !line.backing {
            guard !Task.isCancelled else { return [:] }
            guard remaining >= line.words.count else { break }
            var words = line.words
            for index in words.indices.dropFirst() {
                let original = words[index].start
                let trackTime = original + offset
                guard let section = coverage.sections.filter({
                    $0.range.contains(trackTime - 0.12) && $0.range.contains(trackTime + 0.12)
                }).max(by: { $0.range.upperBound < $1.range.upperBound }) else { continue }
                let url = section.take.url
                if files[url] == nil, files.count < 6 {
                    files[url] = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                }
                guard let file = files[url],
                      let estimated = assistant.adjusted(trackTime - section.take.offset, ending: false, file: file) else { continue }
                let lower = words[index - 1].start + 0.04
                let upper = words[index].end - 0.04
                guard lower <= upper else { continue }
                let delta = estimated + section.take.offset - trackTime
                let start = min(upper, max(lower, original + delta))
                if abs(start - original) <= 0.1 {
                    let gap = max(0, original - words[index - 1].end)
                    words[index - 1].end = max(lower, start - gap)
                    words[index].start = start
                }
            }
            if words != line.words { updated[line.id] = words }
            remaining -= words.count
        }
        return updated
    }
}
