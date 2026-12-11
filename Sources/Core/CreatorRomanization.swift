import Foundation

struct CreatorRomanization: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let id: UUID
        let text: String
        let reading: String
        let pieces: [String]
        let timedReading: [String]

        init(_ line: LyricLine) {
            id = line.id
            text = line.text
            reading = line.romanization
            pieces = line.words.map(\.text)
            timedReading = line.romanizedWords?.map(\.text) ?? []
        }
    }

    let line: String?
    let pieces: [String?]

    static func writtenReading(in original: LyricLine, generate: Bool) -> LyricLine {
        var line = original
        if generate {
            guard line.romanization.stripped.isEmpty,
                  let reading = LyricWording.generatedReading(line.text) else { return original }
            line.romanization = reading
        }
        guard !line.romanization.stripped.isEmpty else { return original }
        let words = LyricWording.timedWords(for: line.romanization, from: line.words)
        line.romanizedWords = words.isEmpty ? nil : words
        return line
    }

    static func read(_ row: Row, cached: inout [String: String]) -> Self {
        func generated(_ text: String) -> String? {
            let source = text.stripped
            guard !source.isEmpty else { return nil }
            if let previous = cached[source] { return previous.isEmpty ? nil : previous }
            let result = LyricWording.generatedReading(source)
            if cached.count < 8_000 { cached[source] = result ?? "" }
            return result
        }

        let supplied = row.reading.stripped
        let line = supplied.isEmpty ? generated(row.text) : supplied
        let readings: [String]
        if row.timedReading.count == row.pieces.count, !row.timedReading.isEmpty {
            readings = row.timedReading
        } else if !supplied.isEmpty {
            let words = supplied.split(whereSeparator: \.isWhitespace).map(String.init)
            let starts = row.pieces.filter { !$0.stripped.isEmpty }
            readings = words.count == 1 && starts.count == 1 ? words :
                words.count == row.pieces.count && row.pieces.dropFirst().allSatisfy { $0.first?.isWhitespace == true } ? words : []
        } else {
            readings = []
        }
        let pieces = row.pieces.enumerated().map { index, piece -> String? in
            let reading = readings.indices.contains(index) ? readings[index].stripped : generated(piece)
            return reading == piece.stripped || reading?.isEmpty == true ? nil : reading
        }
        return Self(line: line == row.text.stripped ? nil : line, pieces: pieces)
    }
}
