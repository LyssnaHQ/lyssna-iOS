import Foundation

enum LyricRomanizer {
    struct Reading: Decodable, Sendable {
        let text: String
        let words: [Word]

        struct Word: Decodable, Sendable {
            let text: String
            let start_ms: Double
            let end_ms: Double
            let from: Int?
        }

        func timedWords(from original: [LyricWord]) -> [LyricWord] {
            words.map { word in
                let singer = word.from.flatMap { original.indices.contains($0) ? original[$0].singer : nil }
                return LyricWord(text: word.text, start: word.start_ms / 1_000, end: word.end_ms / 1_000, singer: singer)
            }
        }
    }

    private struct Request: Encodable {
        struct Word: Encodable {
            let text: String
            let start_ms: Double
            let end_ms: Double

            init(_ word: LyricWord) {
                text = word.text
                start_ms = word.start.isFinite ? word.start * 1_000 : 0
                end_ms = word.end.isFinite ? word.end * 1_000 : 0
            }
        }

        struct Line: Encodable {
            let text: String
            let romanization: String
            let words: [Word]
            let romanization_words: [Word]
        }

        struct Options: Encodable { let romaji_as_written: Bool }
        let lines: [Line]
        let options: Options
    }

    static func read(_ lines: [LyricLine], asWritten: Bool) -> [Reading?]? {
        guard !lines.isEmpty, !Task.isCancelled else { return nil }
        let request = Request(lines: lines.map {
            Request.Line(text: $0.text, romanization: $0.romanization, words: $0.words.map(Request.Word.init),
                         romanization_words: ($0.romanizedWords ?? []).map(Request.Word.init))
        }, options: .init(romaji_as_written: asWritten))
        guard let input = try? JSONEncoder().encode(request), !Task.isCancelled else { return nil }
        let result: Data? = input.withUnsafeBytes { bytes in
            var length = 0
            guard let output = lyssna_romanize(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &length) else { return nil }
            defer { lyssna_romanization_free(output, length) }
            guard length > 0, length <= 32 * 1_024 * 1_024 else { return nil }
            return Data(bytes: output, count: length)
        }
        guard let result, !Task.isCancelled,
              let readings = try? JSONDecoder().decode([Reading?].self, from: result), readings.count == lines.count else { return nil }
        return readings
    }
}
