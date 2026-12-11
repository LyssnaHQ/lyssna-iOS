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

    static func placePlainLines(_ lines: inout [LyricLine], duration: TimeInterval) {
        guard let first = lines.first else { return }
        let phrases = lines.map { Phrasing($0.text) }
        let spoken = phrases.map { ($0.duration + $0.commaPause) * ($0.vocable ? 1.2 : 1) }
        let gaps = lines.indices.map { index -> TimeInterval in
            guard index > 0 else { return 0 }
            let previous = phrases[index - 1]
            let stanza = Double(min(2, max(0, lines[index].blankLinesBefore ?? 0)))
            return 0.12 + previous.pause * 1.3 + (previous.vocable ? 0.04 : 0) + stanza * 0.45
        }
        let total = spoken.reduce(0, +) + gaps.reduce(0, +)
        let blank = Double(min(3, max(0, first.blankLinesBefore ?? 0)))
        let extra = max(0, duration - total)
        // Very short clips need nearly the entire playback window.
        let start = duration < 8 ? 0 : min(duration * 0.16, 3.1 + blank * 0.55, 0.18 + blank * 0.7 + extra * 0.05)
        let outro = duration < 8 ? 0 : min(duration * 0.18, 10, max(0.55, 0.45 + extra * 0.28))
        let end = duration - outro
        let scale = (end - start) / total
        var time = start
        for index in lines.indices {
            time += gaps[index] * scale
            lines[index].start = min(end, time)
            time += spoken[index] * scale
            lines[index].end = min(end, time)
        }
        lines[lines.count - 1].end = end
    }

    static func trimImplicitLineEnds(_ lines: inout [LyricLine]) {
        var nextLead: TimeInterval?
        for index in lines.indices.reversed() where !lines[index].backing {
            let line = lines[index]
            defer { nextLead = line.start }
            guard let nextLead, abs(line.end - nextLead) <= 0.05 else { continue }
            let phrasing = Phrasing(line.text)
            let bracketed = line.text.contains { "([{（【".contains($0) }
            let prediction = phrasing.duration * (bracketed ? 1.2 : 1) * (phrasing.vocable ? 1.65 : 1)
            let threshold = (bracketed ? 1.95 : 1.6) * (phrasing.vocable ? 1.42 : 1)
            if line.end - line.start > prediction * threshold {
                let tail = bracketed ? 1.1 : (phrasing.vocable ? 1.62 : 1.22)
                lines[index].end = min(line.end, line.start + prediction * tail)
            }
        }
    }

    private struct Phrasing {
        private static let vocables: Set<String> = [
            "oh", "ooh", "oooh", "whoa", "woah", "ah", "aah", "ha", "hey", "yeah", "ya",
            "na", "la", "da", "dum", "doo", "wo"
        ]
        let duration: TimeInterval
        let pause: TimeInterval
        let commaPause: TimeInterval
        let vocable: Bool

        init(_ text: String) {
            let pieces = EstimatedLyricTiming.tokens(text)
            let letters = text.reduce(into: 0) { count, character in
                if character.isLetter || character.isNumber { count += 1 }
            }
            let ending = text.stripped.last
            if let ending, ".!?。！？…".contains(ending) { pause = 0.12 }
            else if let ending, ",，、;；:：".contains(ending) { pause = 0.07 }
            else { pause = 0 }
            let commas = pieces.dropLast().filter { $0.gap == 1.1 }.count
            commaPause = commas == 0 ? 0 : 0.18 + Double(commas - 1) * 0.1
            vocable = (1...5).contains(pieces.count) && pieces.allSatisfy {
                Self.vocables.contains($0.text.lowercased().filter(\.isLetter))
            }
            duration = max(0.4, 0.18 + Double(pieces.count) * 0.16 + Double(letters) * 0.045 + pause)
        }
    }

    struct Adjustment: Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let words: [LyricWord]

        func apply(to line: inout LyricLine) {
            line.start = start
            line.end = end
            line.words = words
        }
    }

    static func refine(_ lines: [LyricLine], source: LyricDocument, for song: Song,
                       offset: TimeInterval) -> [UUID: Adjustment] {
        let coverage = CreatorRecordingCoverage(takes: CreatorTake.takes(for: song), duration: song.duration)
        guard !coverage.sections.isEmpty else { return [:] }
        let assistant = CreatorTimingAssistance(softness: 28, accuracy: 65)
        var files = [URL: AVAudioFile]()
        var remaining = 350
        func boundary(_ target: TimeInterval, ending: Bool, radius: TimeInterval, cost: Int) -> TimeInterval? {
            guard !Task.isCancelled, remaining >= cost else { return nil }
            let trackTime = target + offset
            guard let section = coverage.sections.filter({
                $0.range.contains(trackTime - radius) && $0.range.contains(trackTime + radius)
            }).max(by: { $0.range.upperBound < $1.range.upperBound }) else { return nil }
            let url = section.take.url
            if files[url] == nil, files.count < 6 {
                files[url] = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            guard let file = files[url] else { return nil }
            remaining -= cost
            return assistant.adjusted(trackTime - section.take.offset, ending: ending, file: file, radius: radius)
                .map { $0 + section.take.offset - offset }
        }

        let plain = source.timing == .text
        let originalEnds = source.lines.reduce(into: [UUID: TimeInterval]()) { $0[$1.id] = $1.end }
        let leads = lines.filter { !$0.backing }
        var updated = [UUID: Adjustment]()
        for (index, line) in leads.enumerated() {
            guard !Task.isCancelled else { return [:] }
            guard remaining > 0 else { break }
            let duration = line.end - line.start
            guard duration > 0 else { continue }
            let next = index + 1 < leads.count ? leads[index + 1].start : max(line.end, song.duration - offset)
            let previous = index > 0 ? leads[index - 1].end : 0
            let earliest = min(line.start, (previous + line.start) / 2)
            let latest = max(line.end, (next + line.end) / 2)
            let minimum = min(0.14, duration)
            var start = line.start
            var end = line.end
            if plain, let onset = boundary(start, ending: false, radius: 0.32, cost: 3),
               onset >= earliest, onset <= end - minimum {
                start = onset
            }
            if plain || (originalEnds[line.id] ?? line.end) > line.end + 0.05,
               let release = boundary(end, ending: true, radius: 0.32, cost: 3),
               release >= start + minimum, release <= latest {
                end = release
            }

            var words = line.words
            if start != line.start || end != line.end {
                let scale = (end - start) / duration
                for word in words.indices {
                    words[word].start = start + (words[word].start - line.start) * scale
                    words[word].end = start + (words[word].end - line.start) * scale
                }
            }
            for index in words.indices.dropFirst() {
                let original = words[index].start
                let lower = words[index - 1].start + 0.04
                let upper = words[index].end - 0.04
                guard lower <= upper,
                      let onset = boundary(original, ending: false, radius: 0.12, cost: 1) else { continue }
                let start = min(upper, max(lower, onset))
                if abs(start - original) <= 0.1 {
                    let gap = max(0, original - words[index - 1].end)
                    words[index - 1].end = max(lower, start - gap)
                    words[index].start = start
                }
            }
            if start != line.start || end != line.end || words != line.words {
                updated[line.id] = Adjustment(start: start, end: end, words: words)
            }
        }
        return updated
    }
}
