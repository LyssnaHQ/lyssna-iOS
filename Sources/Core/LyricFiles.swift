import Foundation

enum LyricFileError: LocalizedError {
    case tooLarge
    case invalidText
    case invalidTTML
    case invalidDesktopJSON
    case noLyrics

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Choose a lyric file under 2 MB."
        case .invalidText: return "Could not read the text encoding of this lyric file."
        case .invalidTTML: return "Choose a valid TTML lyrics file without a document type declaration."
        case .invalidDesktopJSON: return "Choose a valid Lyssna for Windows lyrics JSON file."
        case .noLyrics: return "No lyric lines found in this file."
        }
    }
}

enum LyricFiles {
    static let byteLimit = 2_000_000
    private static let lrcLeadingTags = try! NSRegularExpression(pattern: #"^(?:\[\d+:\d{2}(?:[.:]\d+)?\])+"#)
    private static let lrcLineTag = try! NSRegularExpression(pattern: #"\[(\d+:\d{2}(?:[.:]\d+)?)\]"#)
    private static let lrcWordTag = try! NSRegularExpression(pattern: #"<(\d+:\d{2}(?:[.:]\d+)?)>"#)

    static func parse(_ data: Data, duration: TimeInterval = 0, source: LyricSource = .local,
                      filename: String? = nil) throws -> LyricDocument {
        guard data.count <= byteLimit else { throw LyricFileError.tooLarge }
        let prefix = Array(data.prefix(4))
        let encoding: String.Encoding
        switch prefix {
        case [0, 0, 254, 255], [255, 254, 0, 0]: encoding = .utf32
        case [0, 0, 0, 60]: encoding = .utf32BigEndian
        case [60, 0, 0, 0]: encoding = .utf32LittleEndian
        default:
            if prefix.starts(with: [255, 254]) || prefix.starts(with: [254, 255]) {
                encoding = .utf16
            } else if prefix.starts(with: [0, 60]) {
                encoding = .utf16BigEndian
            } else if prefix.starts(with: [60, 0]) {
                encoding = .utf16LittleEndian
            } else {
                encoding = .utf8
            }
        }
        guard let decoded = String(data: data, encoding: encoding) ?? String(data: data, encoding: .windowsCP1252) else {
            throw LyricFileError.invalidText
        }
        let text = decoded.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        guard !text.utf8.contains(0) else { throw LyricFileError.invalidText }
        let result: LyricDocument
        if let filename, let format = TimedLyricFormat(rawValue: URL(fileURLWithPath: filename).pathExtension.lowercased()),
           format != .lrc {
            result = format.read(text, duration: duration, origin: source)
        } else if text.hasPrefix("<") {
            guard text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else { throw LyricFileError.invalidTTML }
            result = try TTML.read(data, duration: duration, source: source)
        } else if text.hasPrefix("{") && text.range(of: #""lines"\s*:"#, options: .regularExpression) != nil {
            result = try DesktopLyrics.decode(Data(text.utf8), duration: duration, source: source)
        } else {
            result = lrc(text, duration: duration, source: source)
        }
        guard result.usable else { throw LyricFileError.noLyrics }
        return result
    }

    static func lrc(_ text: String, duration: TimeInterval = 0, source: LyricSource = .local) -> LyricDocument {
        var document = LyricDocument(source: source)
        var recordedOffset: TimeInterval = 0
        var timed = [LyricLine]()
        var plain = [LyricLine]()

        for raw in text.prefix(byteLimit).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(4_000) {
            var line = String(raw).stripped.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            var starts = [TimeInterval]()
            if let prefix = lrcLeadingTags.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let tags = Range(prefix.range, in: line) {
                lrcLineTag.enumerateMatches(in: line, range: prefix.range) { match, _, stop in
                    guard let match, let stamp = Range(match.range(at: 1), in: line),
                          let start = lrcTime(line[stamp]) else { return }
                    starts.append(start)
                    if starts.count == 32 { stop.pointee = true }
                }
                line.removeSubrange(tags)
            }
            if starts.isEmpty, line.hasPrefix("["), line.hasSuffix("]"),
               let separator = line.firstIndex(of: ":") {
                let key = line[line.index(after: line.startIndex)..<separator].lowercased()
                if !key.isEmpty, key.allSatisfy(\.isLetter) {
                    let value = String(line[line.index(after: separator)..<line.index(before: line.endIndex)]).stripped
                    switch key {
                    case "ti": document.title = value
                    case "ar": document.artist = value
                    case "by", "au": if !value.isEmpty { document.contributors.append(value) }
                    case "sp", "spotify", "spotifyid", "spotifyuri": document.spotifyURI = value.spotifyTrackURI
                    case "isrc": document.isrc = value.replacingOccurrences(of: "-", with: "")
                    case "offset":
                        if let milliseconds = Double(value), milliseconds.isFinite {
                            recordedOffset = max(-600, min(600, milliseconds / 1_000))
                        }
                    default: break
                    }
                    continue
                }
            }

            if let first = starts.first {
                let (words, name) = enhancedLRC(line, at: first)
                guard !name.isEmpty else { continue }
                for start in starts {
                    let delta = start - first
                    let shifted = words.map { LyricWord(text: $0.text, start: $0.start + delta, end: $0.end + delta) }
                    timed.append(LyricLine(text: name, start: start, words: shifted))
                    if timed.count >= 2_000 { break }
                }
            } else {
                plain.append(LyricLine(text: line))
            }
            if timed.count >= 2_000 { break }
        }

        if timed.isEmpty {
            document.lines = plain
        } else {
            document.timing = timed.contains { !$0.words.isEmpty } ? .word : .line
            document.lines = timed.map { original in
                var line = original
                line.start = max(0, line.start + recordedOffset)
                for index in line.words.indices {
                    line.words[index].start = max(0, line.words[index].start + recordedOffset)
                    line.words[index].end = max(0, line.words[index].end + recordedOffset)
                }
                return line
            }
        }
        return finishing(document, duration: duration)
    }

    private static func lrcTime(_ value: Substring) -> TimeInterval? {
        let parts = value.split(separator: ":")
        guard (2...3).contains(parts.count), let minutes = Double(parts[0]), let seconds = Double(parts[1]), seconds < 60 else { return nil }
        let fraction = parts.count == 3 ? (Double("0." + String(parts[2])) ?? 0) : 0
        let time = minutes * 60 + seconds + fraction
        return time.isFinite && time <= 604_800 ? time : nil
    }

    private static func enhancedLRC(_ text: String, at start: TimeInterval) -> ([LyricWord], String) {
        let tags = lrcWordTag.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> (Range<String.Index>, TimeInterval)? in
            guard let range = Range(match.range, in: text), let stamp = Range(match.range(at: 1), in: text),
                  let time = lrcTime(text[stamp]) else { return nil }
            return (range, time)
        }
        guard let first = tags.first else { return ([], text.stripped) }
        var words = [LyricWord]()
        let prefix = String(text[..<first.0.lowerBound])
        if !prefix.stripped.isEmpty {
            words.append(LyricWord(text: prefix, start: start, end: max(start, first.1)))
        }
        for index in tags.indices {
            let (range, stamp) = tags[index]
            let next = index + 1 < tags.count ? tags[index + 1] : nil
            let end = next?.0.lowerBound ?? text.endIndex
            let piece = String(text[range.upperBound..<end])
            if !piece.stripped.isEmpty {
                words.append(LyricWord(text: piece, start: stamp, end: max(stamp, next?.1 ?? stamp)))
            } else if !piece.isEmpty, let last = words.indices.last {
                words[last].text += piece
            }
        }
        return (trimEdges(words), (words.isEmpty ? prefix : words.map(\.text).joined()).stripped)
    }

    fileprivate static func trimEdges(_ words: [LyricWord]) -> [LyricWord] {
        guard !words.isEmpty else { return [] }
        var result = words
        result[0].text = String(result[0].text.drop(while: \.isWhitespace))
        let end = result.count - 1
        result[end].text = String(result[end].text.reversed().drop(while: \.isWhitespace).reversed())
        return result
    }

    fileprivate static func finishing(_ document: LyricDocument, duration: TimeInterval) -> LyricDocument {
        var result = document.prepared(for: duration)
        guard result.timing == .word else { return result }
        for lineIndex in result.lines.indices {
            var line = result.lines[lineIndex]
            for index in line.words.indices where line.words[index].end <= line.words[index].start {
                let start = line.words[index].start
                let next = line.words.dropFirst(index + 1).first { $0.start > start }?.start
                line.words[index].end = max(start, next ?? line.end)
            }
            result.lines[lineIndex] = line
        }
        return result
    }

    static func desktopTTML(_ document: LyricDocument, song: Song? = nil) -> String {
        let delay = document.offset
        guard document.timing != .text, delay.isFinite, delay != 0 else { return ttml(document, song: song) }

        // Desktop readers use the timestamps directly. Lyssna for iOS keeps
        // the original timestamps and document delay in its own TTML.
        func shifted(_ words: [LyricWord]) -> [LyricWord] {
            words.map { word in
                var word = word
                word.start += delay
                word.end += delay
                return word
            }
        }

        var portable = document.prepared(for: song?.duration ?? 0)
        portable.offset = 0
        portable.lines = portable.lines.map { line in
            var line = line
            line.start += delay
            line.end += delay
            line.words = shifted(line.words)
            line.romanizedWords = line.romanizedWords.map(shifted)
            line.translationWords = line.translationWords.map(shifted)
            return line
        }
        return ttml(portable, song: song)
    }

    static func beatSaber(_ document: LyricDocument, song: Song, playbackOffset: TimeInterval) -> Data? {
        struct Packet: Encodable {
            struct Line: Encodable {
                let start: Double
                let end: Double
                let text: String
                let background: Bool

                enum CodingKeys: String, CodingKey {
                    case text, background
                    case start = "start_ms"
                    case end = "end_ms"
                }
            }
            let uri: String?
            let isrc: String?
            let offsetMs: Double
            let lines: [Line]
        }

        guard document.timing != .text, !document.instrumental else { return nil }
        let uri = song.spotifyID.map { "spotify:track:" + $0 }
        let isrc = song.recordingCode ?? document.isrc?.normalizedISRC
        guard uri != nil || isrc != nil else { return nil }
        let offset = (playbackOffset + document.offset) * 1_000
        guard offset.isFinite else { return nil }
        let lines = document.lines.lazy.compactMap { line -> Packet.Line? in
            guard !line.text.stripped.isEmpty, line.start >= 0, line.end >= line.start else { return nil }
            let start = (line.start * 1_000).rounded()
            let end = (line.end * 1_000).rounded()
            guard start.isFinite, end.isFinite else { return nil }
            return Packet.Line(start: start, end: end, text: String(line.text.prefix(512)), background: line.backing)
        }.prefix(2_000)
        guard !lines.isEmpty else { return nil }
        let packet = Packet(uri: uri, isrc: isrc, offsetMs: offset.rounded(), lines: Array(lines))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(packet)
    }

    static func ttml(_ document: LyricDocument, song: Song? = nil, preferDocumentMetadata: Bool = false) -> String {
        func meta(_ key: String, _ value: String?) -> String {
            guard let value, !value.stripped.isEmpty else { return "" }
            return "<amll:meta key=\"\(xml(key))\" value=\"\(xml(value))\"/>"
        }
        func spans(_ words: [LyricWord]) -> String {
            words.map { word in
                let agent = word.singer.map { " ttm:agent=\"\($0.agentID)\"" } ?? ""
                return "<span begin=\"\(timestamp(word.start))\" end=\"\(timestamp(max(word.start, word.end)))\"\(agent)>\(xml(word.text))</span>"
            }.joined()
        }
        func notes(_ line: LyricLine, timedReading: String? = nil) -> String {
            let translatedText = LyricWording.authoredTranslationWords(for: line).map(spans) ?? xml(line.translation)
            let translation = translatedText.isEmpty ? "" : "<span ttm:role=\"x-translation\">\(translatedText)</span>"
            let reading = timedReading ?? xml(line.romanization)
            let romanization = reading.isEmpty ? "" : "<span ttm:role=\"x-roman\">\(reading)</span>"
            return translation + romanization
        }
        func times(_ line: LyricLine) -> String {
            guard document.timing != .text else { return "" }
            return " begin=\"\(timestamp(line.start))\" end=\"\(timestamp(max(line.start, line.end)))\""
        }
        func bodyText(_ line: LyricLine) -> String {
            document.timing == .word && !line.words.isEmpty ? spans(line.words) : xml(line.text)
        }

        var entries = [String]()
        var readings = [String]()
        var openSection = false
        var index = 0
        while index < document.lines.count {
            let line = document.lines[index]
            if !openSection || line.section != nil {
                if openSection { entries.append("</div>") }
                let section = line.section.map { label in
                    let fields = CreatorLyricText.sectionFields(label)
                    let singers = fields.singers.isEmpty ? "" : " lyssna:singer=\"\(xml(fields.singers))\""
                    return " itunes:songPart=\"\(xml(fields.name))\"" + singers
                } ?? ""
                entries.append("<div\(section)>")
                openSection = true
            }
            let role = line.backing ? " ttm:role=\"x-bg\"" : ""
            let key = "L\(index + 1)"
            let reading = line.romanizedWords ?? []
            if !reading.isEmpty { readings.append("<text for=\"\(key)\">\(spans(reading))</text>") }
            var paragraph = "<p\(times(line))\(role) ttm:agent=\"\(line.singer.agentID)\" itunes:key=\"\(key)\">"
                + bodyText(line) + notes(line)
            index += 1
            while !line.backing, index < document.lines.count {
                let backing = document.lines[index]
                guard backing.backing, backing.section == nil,
                      backing.backingFor == line.id || (backing.backingFor == nil && backing.start < line.end) else { break }
                let reading = backing.romanizedWords.flatMap { $0.isEmpty ? nil : spans($0) }
                paragraph += "<span ttm:role=\"x-bg\"\(times(backing)) ttm:agent=\"\(backing.singer.agentID)\">"
                    + bodyText(backing) + notes(backing, timedReading: reading) + "</span>"
                index += 1
            }
            entries.append(paragraph + "</p>")
        }
        if openSection { entries.append("</div>") }

        var usedSingers = Set(Singer.defaults)
        for line in document.lines {
            usedSingers.insert(line.singer)
            usedSingers.formUnion(line.words.compactMap(\.singer))
            usedSingers.formUnion(line.romanizedWords?.compactMap(\.singer) ?? [])
            usedSingers.formUnion(line.translationWords?.compactMap(\.singer) ?? [])
        }
        let identities = usedSingers.sorted { $0.index < $1.index }.map { singer in
            let type = singer == .lead ? "person" : "other"
            return "<ttm:agent type=\"\(type)\" xml:id=\"\(singer.agentID)\"/>"
        }.joined()
        let writers = document.writers.map { "<songwriter>\(xml($0))</songwriter>" }.joined()
        let iTunesMetadata = "<iTunesMetadata xmlns=\"http://music.apple.com/lyric-ttml-internal\">"
            + (writers.isEmpty ? "" : "<songwriters>\(writers)</songwriters>")
            + (readings.isEmpty ? "" : "<transliterations><transliteration>\(readings.joined())</transliteration></transliterations>")
            + "</iTunesMetadata>"
        let title = preferDocumentMetadata ? document.title ?? song?.title : song?.title ?? document.title
        let artist = preferDocumentMetadata ? document.artist ?? song?.artist : song?.artist ?? document.artist
        let album = preferDocumentMetadata ? document.album ?? song?.album : song?.album ?? document.album
        let identity = meta("musicName", title)
            + meta("artists", artist)
            + meta("album", album)
            + meta("spotifyId", song?.spotifyID ?? document.spotifyURI?.replacingOccurrences(of: "spotify:track:", with: ""))
            + meta("isrc", song?.recordingCode ?? document.isrc)
        let authors = document.contributors.map { meta("ttmlAuthorGithubLogin", $0) }.joined()
        let extra = meta("credit", document.credit)
            + meta("instrumental", document.instrumental ? "true" : nil)
            + meta("estimated", document.estimated ? "true" : nil)
            + meta("lyssnaOffsetMs", document.offset == 0 ? nil : String(document.offset * 1_000))
        let custom = (document.ttmlMetadata ?? []).prefix(128).compactMap(\.normalized)
            .map { meta($0.key, $0.value) }.joined()
        let metadata = identities + identity + authors + extra + custom + iTunesMetadata
        let length = max(song?.duration ?? 0, document.lines.map(\.end).max() ?? 0)
        let duration = length > 0 ? " dur=\"\(timestamp(length))\"" : ""
        let sync = document.timing == .text ? "None" : document.timing.rawValue.capitalized
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:amll="http://www.example.com/ns/amll" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" xmlns:lyssna="https://lyssna.org/ns/ttml" itunes:timing="\(sync)">
          <head><metadata>\(metadata)</metadata></head>
          <body\(duration)>\(entries.joined())</body>
        </tt>
        """
    }

    static func reviewTTML(_ edited: LyricDocument, original: LyricDocument, source: Data) -> String {
        let rewritten = ttml(edited)
        return TTML.review(source, original: original, edited: edited, rewritten: rewritten)
    }

    private static func timestamp(_ seconds: TimeInterval) -> String {
        let milliseconds = Int((seconds.isFinite ? min(max(0, seconds), 604_800) * 1_000 : 0).rounded())
        return String(format: "%d:%02d.%03d", milliseconds / 60_000, (milliseconds / 1_000) % 60, milliseconds % 1_000)
    }

    private static func xml(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            [0x9, 0xA, 0xD].contains($0.value) || (0x20...0xD7FF).contains($0.value) ||
                (0xE000...0xFFFD).contains($0.value) || (0x10000...0x10FFFF).contains($0.value)
        }))
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

private struct TTML {
    private struct Timing {
        var start: TimeInterval = 0
        var end: TimeInterval?
        var explicit = false
    }

    private enum Part {
        case text(String)
        case word(LyricWord)
    }

    private struct Vocal {
        var parts = [Part]()
        var translation = ""
        var translationWords = [LyricWord]()
        var romanization = ""
        var reading = [LyricWord]()
        var backgrounds = [(XMLNode, Timing, Singer)]()
    }

    private struct Annotation {
        var translation = ""
        var translationRank = 0
        var translationWords = [LyricWord]()
        var romanization = ""
        var reading = [LyricWord]()

        func applied(to source: LyricLine) -> LyricLine {
            var line = source
            if line.translation.isEmpty {
                line.translation = translation
                if !translationWords.isEmpty { line.translationWords = translationWords }
            }
            if line.romanization.isEmpty { line.romanization = romanization }
            if line.romanizedWords == nil && !reading.isEmpty { line.romanizedWords = reading }
            return line
        }
    }

    private struct Annotations {
        var lead = Annotation()
        var backing = [Int: Annotation]()
    }

    private let absolute: Bool
    private let framesPerSecond: Double
    private let subFramesPerFrame: Double
    private let ticksPerSecond: Double
    private let agents: [String: Singer]
    private let agentNames: [String: String]

    static func read(_ data: Data, duration: TimeInterval, source: LyricSource) throws -> LyricDocument {
        guard let (root, body) = tree(data) else { throw LyricFileError.invalidTTML }
        let reader = TTML(root: root, body: body)
        return reader.document(root: root, body: body, duration: duration, source: source)
    }

    private static func tree(_ data: Data) -> (XMLNode, XMLNode)? {
        guard data.count <= LyricFiles.byteLimit else { return nil }
        let tree = TTMLTree()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = tree
        guard parser.parse(), let root = tree.root, root.name == "tt",
              let body = root.children.first(where: { $0.name == "body" }) else { return nil }
        return (root, body)
    }

    private struct WordKey: Hashable {
        let begin: Int
        let end: Int
        let text: String
    }

    static func review(_ source: Data, original: LyricDocument, edited: LyricDocument, rewritten: String) -> String {
        guard let (root, body) = tree(source) else { return rewritten }
        let reader = TTML(root: root, body: body)
        if reader.absolute, let edits = textEdits(from: original, to: edited), !edits.isEmpty {
            let spans = body.lyricSpans()
            let indexed = Dictionary(grouping: spans.compactMap { span -> (WordKey, XMLNode)? in
                guard let begin = reader.timestamp(span.attribute("begin")),
                      let end = reader.timestamp(span.attribute("end")) else { return nil }
                return (WordKey(begin: milliseconds(begin), end: milliseconds(end), text: span.text.stripped), span)
            }, by: \.0)
            var found = [(XMLNode, String)]()
            var used = Set<ObjectIdentifier>()
            for (key, replacement) in edits {
                guard let matches = indexed[key], matches.count == 1, let span = matches.first?.1,
                      used.insert(ObjectIdentifier(span)).inserted else { break }
                found.append((span, replacement))
            }
            if found.count == edits.count {
                for (span, replacement) in found {
                    let original = span.text
                    let leading = original.prefix(while: \.isWhitespace)
                    let trailing = original.reversed().prefix(while: \.isWhitespace).reversed()
                    span.contents = [.text(String(leading) + replacement + String(trailing))]
                }
                return root.serializedDocument
            }
        }
        guard let rawDuration = body.attributes["dur"], let sourceDuration = reader.timestamp(rawDuration),
              edited.lines.allSatisfy({ $0.end <= sourceDuration }),
              let (updatedRoot, updatedBody) = tree(Data(rewritten.utf8)) else { return rewritten }
        let updatedReader = TTML(root: updatedRoot, body: updatedBody)
        let ends = updatedBody.descendants(named: "p").map { updatedReader.timestamp($0.attribute("end")) }
        guard !ends.isEmpty, ends.allSatisfy({ $0.map { $0 <= sourceDuration } == true }) else { return rewritten }
        updatedBody.attributes["dur"] = updatedReader.timestamp(rawDuration) == sourceDuration
            ? rawDuration : "\(milliseconds(sourceDuration))ms"
        return updatedRoot.serializedDocument
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        Int((max(0, min(604_800, seconds)) * 1_000).rounded())
    }

    private static func textEdits(from original: LyricDocument, to edited: LyricDocument) -> [(WordKey, String)]? {
        guard original.timing == .word, edited.timing == .word, original.offset == edited.offset,
              original.title == edited.title, original.artist == edited.artist, original.album == edited.album,
              original.writers == edited.writers, original.contributors == edited.contributors,
              original.ttmlMetadata == edited.ttmlMetadata,
              original.lines.count == edited.lines.count else { return nil }
        var edits = [(WordKey, String)]()
        for (line, updated) in zip(original.lines, edited.lines) {
            var comparison = updated
            comparison.text = line.text
            comparison.words = line.words
            guard comparison == line, line.words.count == updated.words.count else { return nil }
            for (before, after) in zip(line.words, updated.words) where before != after {
                let old = before.text.stripped
                let new = after.text.stripped
                guard before.start == after.start, before.end == after.end, before.singer == after.singer,
                      before.hasTiming, !old.isEmpty, !new.isEmpty,
                      !old.contains(where: \.isWhitespace), !new.contains(where: \.isWhitespace),
                      before.text.prefix(while: \.isWhitespace) == after.text.prefix(while: \.isWhitespace),
                      before.text.reversed().prefix(while: \.isWhitespace).elementsEqual(after.text.reversed().prefix(while: \.isWhitespace))
                else { return nil }
                edits.append((WordKey(begin: milliseconds(before.start), end: milliseconds(before.end), text: old), new))
            }
        }
        return edits
    }

    private init(root: XMLNode, body: XMLNode) {
        absolute = root.attribute("timing") != nil ||
            root.attributes.values.contains("http://music.apple.com/lyric-ttml-internal") ||
            body.descendants(named: "p").contains { $0.attribute("key") != nil }
        let multiplier = root.attribute("frameRateMultiplier")?.split(whereSeparator: \.isWhitespace).compactMap { Double($0) } ?? []
        let ratio = multiplier.count == 2 && multiplier[1] > 0 ? multiplier[0] / multiplier[1] : 1
        framesPerSecond = Self.positive(Double(root.attribute("frameRate") ?? "").map { $0 * ratio }, fallback: 30)
        subFramesPerFrame = Self.positive(Double(root.attribute("subFrameRate") ?? ""), fallback: 1)
        let defaultTicks = root.attribute("frameRate") == nil ? 1 : framesPerSecond * subFramesPerFrame
        ticksPerSecond = Self.positive(Double(root.attribute("tickRate") ?? ""), fallback: defaultTicks)

        let definitions = root.descendants(named: "agent").compactMap { node -> (id: String, type: String?, name: String?)? in
            guard let id = node.attribute("id") else { return nil }
            return (id, node.attribute("type"), node.children.first(where: { $0.name == "name" })?.text.stripped)
        }
        let numbered = definitions.compactMap { definition -> (String, Singer)? in
            guard definition.type != "group", let singer = Singer(rawValue: definition.id),
                  definition.id.lowercased() == singer.agentID else { return nil }
            return (definition.id, singer)
        }
        var singers = Dictionary(numbered, uniquingKeysWith: { first, _ in first })
        let lead = definitions.first(where: { $0.type == "person" && singers[$0.id] == nil && !$0.id.hasSuffix("000") })?.id ?? "v1"
        if !singers.values.contains(.lead) { singers[lead] = .lead }
        var occupied = Set(singers.values)
        var names = [String: String]()
        var next = 1
        for (id, type, name) in definitions {
            if let name, !name.isEmpty { names[id] = name }
            guard singers[id] == nil, !id.hasSuffix("000"), type != "group" else { continue }
            while occupied.contains(Singer(index: next)) { next += 1 }
            let singer = Singer(index: next)
            singers[id] = singer
            occupied.insert(singer)
        }
        agents = singers
        agentNames = names
    }

    private func document(root: XMLNode, body: XMLNode, duration: TimeInterval, source: LyricSource) -> LyricDocument {
        var result = LyricDocument(source: source)
        let lrcRedNamespace = "http://lrc.red/lyric-ttml-internal"
        if root.attributes.contains(where: { name, namespace in
            guard namespace == lrcRedNamespace, name.hasPrefix("xmlns:") else { return false }
            let prefix = name.dropFirst("xmlns:".count)
            return root.attributes["\(prefix):byModel"] == "true"
        }) {
            result.timingByModel = true
        }
        var metadata = [String: [String]]()
        var custom = [TTMLMetadataField]()
        for entry in root.descendants(named: "meta") {
            guard let key = entry.attribute("key"),
                  let value = (entry.attribute("value") ?? entry.text).nonempty else { continue }
            metadata[key.lowercased(), default: []].append(value)
            if custom.count < 128, let field = TTMLMetadataField(key: key, value: value).normalized {
                custom.append(field)
            }
        }
        result.title = metadata["musicname"]?.first ?? metadata["title"]?.first
            ?? root.descendants(named: "title").first?.text.nonempty
        result.artist = metadata["artists"]?.joined(separator: ", ") ?? metadata["artist"]?.first
        result.album = metadata["album"]?.first
        result.ttmlMetadata = custom.isEmpty ? nil : custom
        result.spotifyURI = (metadata["spotifyid"]?.first ?? metadata["spotifyuri"]?.first)?.spotifyTrackURI
        result.isrc = metadata["isrc"]?.first?.replacingOccurrences(of: "-", with: "")
        result.credit = metadata["credit"]?.first
        let authors = metadata["ttmlauthorgithublogin"] ?? metadata["ttmlauthorgithub"] ?? []
        result.contributors = unique(authors + (metadata["contributor"] ?? []))
        result.writers = unique(root.descendants(named: "songwriter").compactMap { $0.text.nonempty } + (metadata["songwriters"] ?? []))
        result.estimated = metadata["estimated"]?.first?.lowercased() == "true"
        result.instrumental = metadata["instrumental"]?.first?.lowercased() == "true"
        if let rawOffset = metadata["lyssnaoffsetms"]?.first, let offset = Double(rawOffset), offset.isFinite {
            result.offset = max(-600, min(600, offset / 1_000))
        }

        let annotationMap = annotations(in: root)
        var markedTiming = false

        func write(_ ancestors: [XMLNode], inherited: Timing, section: String?, voices: [String], singer inheritedSinger: Singer) {
            var pendingSection = section
            for node in ancestors {
                guard result.lines.count < 2_000 else { break }
                let timing = interval(node, inherited: inherited)
                let singer = self.singer(node, voices: voices, fallback: inheritedSinger)
                switch node.name {
                case "div":
                    let singers = node.attribute("singer")
                    let names = singers.map(sectionVoices) ?? voices
                    let section = node.attribute("songPart").map { name in
                        guard let singers, !singers.stripped.isEmpty, CreatorLyricText.sectionFields(name).singers.isEmpty else { return name }
                        return "\(name) - \(singers)"
                    }
                    write(node.children, inherited: timing, section: section ?? pendingSection,
                          voices: names, singer: singer)
                    pendingSection = nil
                case "p":
                    let key = node.attribute("key") ?? node.attribute("id") ?? ""
                    let backing = node.isBacking
                    let vocal = readVocal(node, timing: timing, singer: singer, voices: voices)
                    let notes = annotationMap[key]
                    var owner: UUID?
                    if var line = self.line(vocal, timing: timing, singer: singer, backing: backing) {
                        if let lead = notes?.lead { line = lead.applied(to: line) }
                        line.section = pendingSection
                        pendingSection = nil
                        markedTiming = markedTiming || timing.explicit || timing.start > 0
                        if !backing { owner = line.id }
                        result.lines.append(line)
                    }
                    for (index, (background, position, voice)) in vocal.backgrounds.enumerated() {
                        let backingVocal = readVocal(background, timing: position, singer: voice, voices: voices)
                        if var line = self.line(backingVocal, timing: position, singer: voice, backing: true) {
                            if let annotation = notes?.backing[index] { line = annotation.applied(to: line) }
                            line.backingFor = owner
                            line.section = pendingSection
                            pendingSection = nil
                            markedTiming = markedTiming || position.explicit || position.start > 0
                            result.lines.append(line)
                            if result.lines.count >= 2_000 { break }
                        }
                    }
                default: break
                }
            }
        }

        let bodyPosition = interval(body, inherited: Timing())
        write(body.children, inherited: bodyPosition, section: nil, voices: [], singer: .lead)
        if result.lines.isEmpty {
            result.instrumental = result.instrumental || body.descendants(named: "div").contains {
                $0.attribute("songPart")?.lowercased() == "instrumental"
            }
        } else {
            result.instrumental = false
        }
        if result.lines.contains(where: { !$0.words.isEmpty }) {
            result.timing = .word
        } else if markedTiming, root.attribute("timing")?.lowercased() != "none" {
            result.timing = .line
        }
        let fallbackDuration = duration.isFinite && duration > 0 ? duration : bodyPosition.end ?? 0
        return LyricFiles.finishing(result, duration: fallbackDuration)
    }

    private func annotations(in root: XMLNode) -> [String: Annotations] {
        let preferred = Locale.preferredLanguages.first?.split(separator: "-").first?.lowercased() ?? "en"
        var result = [String: Annotations]()

        func apply(_ node: XMLNode, to entry: inout Annotation, romanized: Bool, rank: Int) {
            guard let value = node.text(excludingBacking: true).nonempty else { return }
            if romanized {
                if entry.romanization.isEmpty {
                    entry.romanization = value
                    entry.reading = readings(node, timing: Timing())
                }
            } else if rank > entry.translationRank {
                entry.translation = value
                entry.translationRank = rank
                entry.translationWords = readings(node, timing: Timing())
            }
        }

        for (name, romanized) in [("translation", false), ("transliteration", true)] {
            for group in root.descendants(named: name) {
                let language = group.attribute("lang")?.split(separator: "-").first?.lowercased()
                let rank = language == preferred ? 3 : language == "en" ? 2 : 1
                for node in group.descendants(named: "text") {
                    guard let key = node.attribute("for") else { continue }
                    var entry = result[key] ?? Annotations()
                    apply(node, to: &entry.lead, romanized: romanized, rank: rank)
                    for (index, backing) in node.children.filter(\.isBacking).enumerated() {
                        apply(backing, to: &entry.backing[index, default: Annotation()], romanized: romanized, rank: rank)
                    }
                    result[key] = entry
                }
            }
        }
        return result
    }

    private func readings(_ node: XMLNode, timing: Timing) -> [LyricWord] {
        var result = [LyricWord]()
        var pending = ""
        for item in node.contents {
            switch item {
            case .text(let text):
                pending += normalized(text)
            case .node(let span):
                guard !span.isBacking else { continue }
                let bounds = interval(span, inherited: timing)
                guard bounds.explicit, let end = bounds.end else { continue }
                let text = normalized(span.text)
                let prefix = pending.isEmpty || result.isEmpty || text.first?.isWhitespace == true ? "" : " "
                pending = ""
                let pieces = span.attribute("pieces")?.split(separator: "|", omittingEmptySubsequences: false).map(String.init) ?? []
                let encoded = span.attribute("starts")?.split(whereSeparator: \.isWhitespace) ?? []
                let starts = encoded.compactMap { timestamp(String($0)).map { (absolute ? 0 : timing.start) + $0 } }
                let edges = [bounds.start] + starts + [end]
                if pieces.count > 1, encoded.count == starts.count, edges.count == pieces.count + 1,
                   zip(edges, edges.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) {
                    for (index, piece) in pieces.enumerated() {
                        result.append(LyricWord(text: (index == 0 ? prefix : "") + piece,
                                                start: edges[index], end: edges[index + 1]))
                    }
                } else if !text.stripped.isEmpty {
                    result.append(LyricWord(text: prefix + text, start: bounds.start, end: end))
                }
            }
        }
        return LyricFiles.trimEdges(result)
    }

    private func readVocal(_ node: XMLNode, timing: Timing, singer lead: Singer, voices: [String]) -> Vocal {
        var vocal = Vocal()

        func walk(_ items: [XMLNode.Content], bounds: Timing, voice: Singer) {
            for item in items {
                switch item {
                case .text(let text):
                    vocal.parts.append(.text(normalized(text)))
                case .node(let child):
                    let position = interval(child, inherited: bounds)
                    let childSinger = singer(child, voices: voices, fallback: voice)
                    if child.isBacking {
                        var position = position
                        position.end = position.end ?? bounds.end
                        vocal.backgrounds.append((child, position, childSinger))
                    } else if child.isRomanized {
                        vocal.romanization = child.text.stripped
                        vocal.reading = readings(child, timing: position)
                    } else if child.isTranslation {
                        vocal.translation = child.text.stripped
                        vocal.translationWords = readings(child, timing: position)
                    } else if child.name == "br" {
                        vocal.parts.append(.text(" "))
                    } else if child.name == "span", position.explicit, !child.hasTimedDescendant {
                        let word = LyricWord(text: normalized(child.text), start: position.start, end: position.end ?? position.start,
                                             singer: childSinger == lead ? nil : childSinger)
                        vocal.parts.append(word.text.stripped.isEmpty ? .text(word.text) : .word(word))
                    } else if child.name != "metadata" {
                        walk(child.contents, bounds: position, voice: childSinger)
                    }
                }
            }
        }

        walk(node.contents, bounds: timing, voice: lead)
        return vocal
    }

    private func line(_ vocal: Vocal, timing: Timing, singer: Singer, backing: Bool) -> LyricLine? {
        var text = ""
        var words = [LyricWord]()
        for part in vocal.parts {
            switch part {
            case .text(let value):
                text += value
                if let index = words.indices.last { words[index].text += value }
            case .word(var word):
                let segment = word.text
                if words.isEmpty { word.text = text + segment }
                text += segment
                words.append(word)
            }
        }
        text = text.stripped
        var reading = vocal.romanization
        if backing, let wrapper = outerBrackets(text) {
            text = String(text.dropFirst().dropLast()).stripped
            if let first = words.indices.first {
                let value = String(words[first].text.drop(while: \.isWhitespace))
                if value.first == wrapper.0 { words[first].text = String(value.dropFirst()) }
            }
            if let last = words.indices.last {
                let value = String(words[last].text.reversed().drop(while: \.isWhitespace).reversed())
                if value.last == wrapper.1 { words[last].text = String(value.dropLast()) }
            }
            if outerBrackets(reading) != nil { reading = String(reading.dropFirst().dropLast()).stripped }
        }
        guard !text.isEmpty else { return nil }
        words = LyricFiles.trimEdges(words).filter { !$0.text.stripped.isEmpty }
        let start = words.map(\.start).min() ?? timing.start
        let end = max(start, timing.end ?? start, words.map(\.end).max() ?? start)
        return LyricLine(text: text, start: start, end: end, words: words,
                         translation: vocal.translation, romanization: reading,
                         romanizedWords: vocal.reading.isEmpty ? nil : vocal.reading,
                         translationWords: vocal.translationWords.isEmpty ? nil : vocal.translationWords,
                         singer: singer, backing: backing)
    }

    private func outerBrackets(_ value: String) -> (Character, Character)? {
        guard let first = value.first, let last = value.last, let closing = ["(": ")", "[": "]", "（": "）", "［": "］"][String(first)],
              String(last) == closing else { return nil }
        var depth = 0
        for index in value.indices {
            if value[index] == first { depth += 1 }
            if value[index] == last {
                depth -= 1
                if depth == 0, value.index(after: index) != value.endIndex { return nil }
            }
        }
        return depth == 0 ? (first, last) : nil
    }

    private func singer(_ node: XMLNode, voices: [String], fallback: Singer) -> Singer {
        let voice = node.attribute("voice")
        let agent = node.attribute("agent")?.split(whereSeparator: \.isWhitespace).first.map(String.init)
        let name = voice ?? agent.flatMap { agentNames[$0] }
        if let name, let index = voices.firstIndex(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            return Singer(index: index)
        }
        if let voice, let singer = Singer(rawValue: voice) { return singer }
        guard let agent else { return fallback }
        if let mapped = agents[agent] { return mapped }
        if agent.hasSuffix("000"), let group = voices.firstIndex(where: { $0.contains(" & ") }) {
            return Singer(index: group)
        }
        if agent != "v1", !agent.hasSuffix("000"), let singer = Singer(rawValue: agent) { return singer }
        return agent == "v1" || agent.hasSuffix("000") ? fallback : .duet
    }

    private func sectionVoices(_ value: String) -> [String] {
        LyricSectionVoices.voiceNames(in: value)
    }

    private func interval(_ node: XMLNode, inherited: Timing) -> Timing {
        let origin = absolute ? 0 : inherited.start
        let begin = timestamp(node.attribute("begin")).map { origin + $0 }
        let finish = timestamp(node.attribute("end")).map { origin + $0 }
        let duration = timestamp(node.attribute("dur"))
        let start = begin ?? inherited.start
        let end = finish ?? duration.map { start + $0 }
        return Timing(start: start, end: end.map { max(start, $0) }, explicit: begin != nil || finish != nil || duration != nil)
    }

    private func timestamp(_ raw: String?) -> TimeInterval? {
        guard let value = raw?.stripped, !value.isEmpty else { return nil }
        let clock = value.split(separator: ":", omittingEmptySubsequences: false)
        let seconds: Double?
        if clock.count > 1 {
            let numbers = clock.compactMap { Double($0) }
            guard numbers.count == clock.count, numbers.count <= 4,
                  numbers.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
            switch numbers.count {
            case 2: seconds = numbers[0] * 60 + numbers[1]
            case 3: seconds = numbers[0] * 3_600 + numbers[1] * 60 + numbers[2]
            case 4:
                let frame = clock[3].split(separator: ".", omittingEmptySubsequences: false)
                guard frame.count <= 2, let index = Double(frame[0]) else { return nil }
                let subFrame = frame.count == 2 ? Double(frame[1]) ?? 0 : 0
                seconds = numbers[0] * 3_600 + numbers[1] * 60 + numbers[2]
                    + (index + subFrame / subFramesPerFrame) / framesPerSecond
            default: seconds = nil
            }
        } else if value.hasSuffix("ms") {
            seconds = Double(value.dropLast(2)).map { $0 / 1_000 }
        } else if let unit = value.last, let scale = ["h": 3_600, "m": 60, "s": 1,
                                                       "f": 1 / framesPerSecond, "t": 1 / ticksPerSecond][String(unit)] {
            seconds = Double(value.dropLast()).map { $0 * scale }
        } else {
            seconds = Double(value)
        }
        guard let seconds, seconds.isFinite, (0...604_800).contains(seconds) else { return nil }
        return seconds
    }

    private static func positive(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite, value > 0 else { return fallback }
        return value
    }

    private func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return Array(values.lazy.filter { seen.insert($0).inserted }.prefix(100))
    }

    private func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
}

private final class XMLNode {
    enum Content {
        case text(String)
        case node(XMLNode)
    }

    let name: String
    let qualifiedName: String
    var attributes: [String: String]
    var contents = [Content]()

    init(_ name: String, attributes: [String: String]) {
        self.name = String(name.split(separator: ":").last ?? "")
        qualifiedName = name
        self.attributes = attributes
    }

    var serializedDocument: String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        serialize(into: &xml)
        return xml
    }

    private func serialize(into xml: inout String) {
        xml += "<\(qualifiedName)"
        for (key, value) in attributes.sorted(by: { $0.key < $1.key }) {
            xml += " \(key)=\"\(escaped(value, attribute: true))\""
        }
        if contents.isEmpty { xml += "/>"; return }
        xml += ">"
        for item in contents {
            switch item {
            case .text(let value): xml += escaped(value)
            case .node(let child): child.serialize(into: &xml)
            }
        }
        xml += "</\(qualifiedName)>"
    }

    private func escaped(_ value: String, attribute: Bool = false) -> String {
        var text = value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\r", with: "&#13;")
        if attribute {
            text = text.replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "\n", with: "&#10;")
                .replacingOccurrences(of: "\t", with: "&#9;")
        }
        return text
    }

    var children: [XMLNode] {
        contents.compactMap { if case .node(let node) = $0 { return node }; return nil }
    }

    var text: String { text(excludingBacking: false) }

    func text(excludingBacking: Bool) -> String {
        contents.map { item in
            switch item {
            case .text(let value): return value
            case .node(let node):
                if excludingBacking, node.isBacking { return "" }
                return node.name == "br" ? " " : node.text(excludingBacking: excludingBacking)
            }
        }.joined()
    }

    var isBacking: Bool { roles.contains("x-bg") || roles.contains("background") }
    var isRomanized: Bool { roles.contains("roman") || roles.contains("transliteration") }
    var isTranslation: Bool { roles.contains("translation") }
    private var roles: String { attribute("role")?.lowercased() ?? "" }

    var hasTimedDescendant: Bool {
        children.contains {
            !$0.isBacking && !$0.isRomanized && !$0.isTranslation &&
                ($0.attribute("begin") != nil || $0.attribute("end") != nil || $0.attribute("dur") != nil || $0.hasTimedDescendant)
        }
    }

    func attribute(_ name: String) -> String? {
        attributes[name] ?? attributes.first(where: { $0.key.hasSuffix(":" + name) })?.value
    }

    func descendants(named name: String) -> [XMLNode] {
        var found = [XMLNode]()
        func walk(_ node: XMLNode) {
            for child in node.children {
                if child.name == name { found.append(child) }
                walk(child)
            }
        }
        walk(self)
        return found
    }

    func lyricSpans() -> [XMLNode] {
        var found = [XMLNode]()
        func walk(_ node: XMLNode) {
            guard !node.isRomanized, !node.isTranslation, node.name != "metadata" else { return }
            let children = node.children
            if node.name == "span", children.isEmpty { found.append(node) }
            else { children.forEach(walk) }
        }
        walk(self)
        return found
    }
}

private final class TTMLTree: NSObject, XMLParserDelegate {
    private(set) var root: XMLNode?
    private var stack = [XMLNode]()
    private var count = 0

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        count += 1
        guard stack.count < 64, count <= 60_000 else { parser.abortParsing(); return }
        let node = XMLNode(elementName, attributes: attributeDict)
        if let parent = stack.last { parent.contents.append(.node(node)) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.contents.append(.text(string))
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) { stack.last?.contents.append(.text(text)) }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        parser.abortParsing()
    }
}

private extension String {
    var nonempty: String? {
        let value = stripped
        return value.isEmpty ? nil : value
    }
}
