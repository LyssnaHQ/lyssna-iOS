import Foundation

struct ReviewDiff: Sendable {
    enum Change: String, CaseIterable, Sendable {
        case lyrics = "Lyrics"
        case timing = "Timing"
        case offset = "Lyric offset"
        case syllables = "Syllables"
        case sections = "Sections"
        case singers = "Singers"
        case backing = "Backing vocals"
        case translation = "Translations"
        case romanization = "Romanization"
    }

    enum Kind: Sendable { case same, added, removed }

    struct Row: Identifiable, Sendable {
        var id: Int
        var kind: Kind
        var before: LyricLine?
        var after: LyricLine?
        var changes = [Change]()
    }

    let rows: [Row]
    let truncated: Bool
    let earlierOffset: TimeInterval
    let submittedOffset: TimeInterval

    var offsetChanged: Bool { abs(earlierOffset - submittedOffset) >= 0.000_5 }

    var changes: [Change] {
        var all = Set(rows.flatMap(\.changes))
        if offsetChanged { all.insert(.offset) }
        return Change.allCases.filter(all.contains)
    }

    static func compare(_ earlier: LyricDocument, _ submitted: LyricDocument) throws -> Self {
        let lineLimit = 2_000
        let base = Array(earlier.lines.prefix(lineLimit))
        let head = Array(submitted.lines.prefix(lineLimit))
        let truncated = earlier.lines.count > base.count || submitted.lines.count > head.count
        let oldWords = base.map { $0.text.stripped.lowercased() }
        let newWords = head.map { $0.text.stripped.lowercased() }
        let columns = head.count + 1
        var table = [UInt16](repeating: 0, count: (base.count + 1) * columns)
        for row in base.indices.reversed() {
            try Task.checkCancellation()
            for column in head.indices.reversed() {
                let index = row * columns + column
                table[index] = oldWords[row] == newWords[column] ? table[index + columns + 1] + 1
                    : max(table[index + columns], table[index + 1])
            }
        }

        var result = [Row]()
        var row = 0
        var column = 0
        while row < base.count || column < head.count {
            if row < base.count, column < head.count, oldWords[row] == newWords[column] {
                result.append(Row(id: result.count, kind: .same, before: base[row], after: head[column],
                                  changes: differences(base[row], head[column])))
                row += 1
                column += 1
            } else if row < base.count,
                      column == head.count || table[(row + 1) * columns + column] >= table[row * columns + column + 1] {
                result.append(Row(id: result.count, kind: .removed, before: base[row], changes: [.lyrics]))
                row += 1
            } else {
                result.append(Row(id: result.count, kind: .added, after: head[column], changes: [.lyrics]))
                column += 1
            }
        }
        return ReviewDiff(rows: result, truncated: truncated, earlierOffset: earlier.offset, submittedOffset: submitted.offset)
    }

    private static func differences(_ a: LyricLine, _ b: LyricLine) -> [Change] {
        let oldText = a.words.map(\.text)
        let newText = b.words.map(\.text)
        let lineMoved = abs(a.start - b.start) > 0.04 || abs(a.end - b.end) > 0.04
        let wordMoved = oldText == newText && zip(a.words, b.words).contains {
            abs($0.start - $1.start) > 0.04 || abs($0.end - $1.end) > 0.04
        }
        var changes = [Change]()
        if a.text != b.text { changes.append(.lyrics) }
        if lineMoved || wordMoved { changes.append(.timing) }
        if oldText != newText { changes.append(.syllables) }
        if a.section != b.section { changes.append(.sections) }
        if a.singer != b.singer || a.words.map(\.singer) != b.words.map(\.singer) { changes.append(.singers) }
        if a.backing != b.backing { changes.append(.backing) }
        if a.translation != b.translation { changes.append(.translation) }
        if a.romanization != b.romanization || a.romanizedWords != b.romanizedWords { changes.append(.romanization) }
        return changes
    }
}
