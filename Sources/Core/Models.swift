import Foundation

struct Song: Codable, Equatable, Identifiable, Sendable {
    let uri: String
    var title: String
    var artist: String
    var album = ""
    var duration: TimeInterval = 0
    var isrc: String?
    var upc: String?
    var artwork: URL?
    var localArtworkSource: String?
    var artistArtwork: URL?
    var canvas: URL?
    var motionCover: URL?
    var releaseYear: Int?
    var albumURI: String?
    var artistCredits: [SongArtist]?

    var id: String { uri }

    var spotifyID: String? {
        guard uri.hasPrefix("spotify:track:") else { return nil }
        let value = String(uri.dropFirst("spotify:track:".count))
        return value.isSpotifyTrackID ? value : nil
    }

    var link: URL? {
        spotifyID.flatMap { URL(string: "https://open.spotify.com/track/\($0)") }
    }

    var albumLink: URL? { albumURI?.spotifyCatalogLink(kind: "album") }

    var byline: String {
        let names = artistCredits?.map(\.name).joined(separator: ", ") ?? artist
        return [releaseYear.map(String.init), names.isEmpty ? nil : names].compactMap { $0 }.joined(separator: " · ")
    }

    var recordingCode: String? { isrc?.normalizedISRC }

    var displayName: String { artist.isEmpty ? title : "\(title) · \(artist)" }
}

struct SongArtist: Codable, Equatable, Sendable {
    var name: String
    var uri: String?

    var link: URL? { uri?.spotifyCatalogLink(kind: "artist") }
}

extension String {
    var stripped: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var normalizedISRC: String? {
        let value = stripped.replacingOccurrences(of: "-", with: "").uppercased()
        return value.wholeMatch(of: #/[A-Z]{2}[A-Z0-9]{3}[0-9]{7}/#) == nil ? nil : value
    }
    var isSpotifyTrackID: Bool {
        utf8.count == 22 && utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    func spotifyCatalogLink(kind: String) -> URL? {
        let prefix = "spotify:\(kind):"
        guard hasPrefix(prefix) else { return nil }
        let id = String(dropFirst(prefix.count))
        return id.isSpotifyTrackID ? URL(string: "https://open.spotify.com/\(kind)/\(id)") : nil
    }

    var spotifyTrackURI: String? {
        let value = stripped
        let prefix = "spotify:track:"
        let candidate: String
        if value.hasPrefix(prefix) {
            candidate = String(value.dropFirst(prefix.count))
        } else if let url = URL(string: value), url.host?.lowercased() == "open.spotify.com",
                  let index = url.pathComponents.firstIndex(of: "track"),
                  url.pathComponents.indices.contains(index + 1) {
            candidate = url.pathComponents[index + 1]
        } else {
            candidate = value
        }
        return candidate.isSpotifyTrackID ? prefix + candidate : nil
    }
}

enum LyricTiming: String, Codable, Sendable {
    case text, line, word

    var title: String {
        switch self {
        case .text: return "Plain text"
        case .line: return "Line sync"
        case .word: return "Word sync"
        }
    }
}

struct Singer: RawRepresentable, Codable, Identifiable, Hashable, Sendable {
    static let lead = Singer(index: 0)
    static let duet = Singer(index: 1)
    static let third = Singer(index: 2)
    static let defaults = [lead, duet, third]

    let index: Int
    var id: Self { self }

    init(index: Int) { self.index = index }

    init?(rawValue: String) {
        switch rawValue.lowercased() {
        case "lead", "first": self = .lead
        case "duet", "second": self = .duet
        case "third": self = .third
        case let value:
            let number: Substring
            if value.hasPrefix("v") && !value.hasPrefix("voice-") {
                number = value.dropFirst()
            } else if value.hasPrefix("voice-") {
                number = value.dropFirst(6)
            } else {
                return nil
            }
            guard !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let ordinal = Int(number), ordinal > 0 else { return nil }
            self.init(index: ordinal - 1)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let singer = Singer(rawValue: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid lyric voice")
        }
        self = singer
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var agentID: String { "v\(index + 1)" }

    var rawValue: String {
        switch index {
        case 0: return "lead"
        case 1: return "duet"
        case 2: return "third"
        default: return "voice-\(index + 1)"
        }
    }

    var title: String {
        switch index {
        case 0: return "Lead"
        case 1: return "Duet"
        case 2: return "Third voice"
        default: return "Voice \(index + 1)"
        }
    }
}

struct LyricWord: Codable, Equatable, Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
    var singer: Singer?

    var hasTiming: Bool { start.isFinite && end.isFinite && start >= 0 && end > start }
}

struct LyricLine: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var text: String
    var start: TimeInterval = 0
    var end: TimeInterval = 0
    var words = [LyricWord]()
    var translation = ""
    var romanization = ""
    var romanizedWords: [LyricWord]?
    var translationWords: [LyricWord]?
    var displayTranslationWords: [LyricWord]?
    var singer: Singer = .lead
    var backing = false
    var backingFor: UUID?
    var section: String?
    var blankLinesBefore: Int?

    func contains(_ time: TimeInterval) -> Bool { start <= time && time < end }

    var vocalEnd: TimeInterval { words.lazy.filter(\.hasTiming).map(\.end).max() ?? end }
}

struct LyricDocument: Codable, Equatable, Sendable {
    var lines = [LyricLine]()
    var timing: LyricTiming = .text
    var source: LyricSource = .local
    var upstreamSource: LyricSource?
    var instrumental = false
    var credit: String?
    var creditLinks: [LyricCreditLink]?
    var contributors = [String]()
    var attribution: LyssnaAttribution?
    var writers = [String]()
    var offset: TimeInterval = 0
    var providerLinkOffset: TimeInterval?
    var spotifyURI: String?
    var isrc: String?
    var title: String?
    var artist: String?
    var album: String?
    var ttmlMetadata: [TTMLMetadataField]?
    var includeSpotifyMetadata: Bool?
    var estimated = false
    var splitProviderWords: Bool?
    var appleOriginal: AppleOriginal?
    var appleTrackID: String?
    var winterSchedule: WinterSchedule?
    var timingByModel: Bool?

    var usable: Bool { instrumental || !lines.isEmpty }

    var timingTitle: String {
        guard estimated else { return timing.title }
        return timing == .word ? "Estimated word timing" : "Estimated line timing"
    }

    func prepared(for duration: TimeInterval) -> Self {
        var copy = self
        copy.lines = []
        var blankLines = 0
        for var line in lines {
            guard !line.text.stripped.isEmpty else {
                blankLines = min(3, blankLines + 1)
                continue
            }
            if timing == .text, blankLines > 0 {
                line.blankLinesBefore = max(blankLines, line.blankLinesBefore ?? 0)
            }
            blankLines = 0
            line.start = line.start.isFinite ? max(0, line.start) : 0
            line.end = line.end.isFinite ? max(0, line.end) : 0
            copy.lines.append(line)
            if copy.lines.count == 2_000 { break }
        }
        guard timing != .text else { return copy }
        let leads = Set(copy.lines.filter { !$0.backing }.map(\.id))
        let attached = Dictionary(grouping: copy.lines.filter { $0.backingFor.map(leads.contains) == true },
                                  by: \.backingFor)
        copy.lines = copy.lines.enumerated().filter { $0.element.backingFor.map(leads.contains) != true }.sorted {
            $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
        }.flatMap { [ $0.element ] + (attached[$0.element.id] ?? []) }
        for index in copy.lines.indices where copy.lines[index].end <= copy.lines[index].start {
            let start = copy.lines[index].start
            let next = copy.lines.lazy.map(\.start).filter { $0 > start }.min()
            let fallback = duration > start ? min(duration, start + 8) : start + 4
            copy.lines[index].end = next ?? fallback
        }
        return copy
    }

    func estimatingLines(duration: TimeInterval) -> Self {
        guard timing == .text, !instrumental, !lines.isEmpty, (1...3_600).contains(duration) else { return self }
        var copy = prepared(for: duration)
        guard !copy.lines.isEmpty else { return self }
        EstimatedLyricTiming.placePlainLines(&copy.lines, duration: duration)
        for index in copy.lines.indices {
            copy.lines[index].words = []
            copy.lines[index].romanizedWords = nil
        }
        copy.timing = .line
        copy.estimated = true
        return copy
    }

    func estimatingWords(duration: TimeInterval) -> Self {
        guard timing != .word, !instrumental else { return self }
        var copy = timing == .text ? estimatingLines(duration: duration) : prepared(for: duration)
        guard copy.timing == .line, !copy.lines.isEmpty else { return self }
        if !copy.estimated { EstimatedLyricTiming.trimImplicitLineEnds(&copy.lines) }
        for index in copy.lines.indices {
            copy.lines[index].words = EstimatedLyricTiming.words(for: copy.lines[index])
        }
        copy.timing = .word
        copy.estimated = true
        return copy
    }
}

struct LyssnaAttribution: Codable, Equatable, Sendable {
    var songID: UUID?
    var revisionID: UUID?
    var contributors: [LyricContributor]

    var songPage: URL? {
        songID.map { LyricsHTTP.url(host: "lyssna.org", path: "/song/\($0.uuidString.lowercased())") }
    }

    var hasUncreditedTiming: Bool {
        let shares = contributors.compactMap(\.timingShare)
        return shares.count == contributors.count && 100 - shares.reduce(0, +) > Double(shares.count) * 0.005 + 1e-8
    }
}

struct LyricContributor: Codable, Equatable, Sendable {
    var name: String?
    var avatarURL: URL?
    var share: Double?
    var textShare: Double?
    var timingShare: Double?

    var displayName: String { name ?? "Deleted user" }
    var profile: URL? {
        guard let name, !name.contains("/") && !name.contains("\\"), name != ".", name != ".." else { return nil }
        return LyricsHTTP.url(host: "lyssna.org", path: "/u/\(name)")
    }
}

enum LyricSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case local, lyssna, apple, spicy, spotify, lrcred, lrclib, netease, unison

    static let defaultOrder: [Self] = [.lyssna, .spicy, .apple, .unison, .local, .spotify, .lrcred, .lrclib, .netease]

    var id: Self { self }

    var title: String {
        switch self {
        case .local: return "Imported lyrics"
        case .lyssna: return "Lyssna Lyrics"
        case .apple: return "Apple Music"
        case .spicy: return "Spicy Lyrics"
        case .spotify: return "Spotify"
        case .lrcred: return "lrc.red"
        case .lrclib: return "LRCLIB"
        case .netease: return "Netease"
        case .unison: return "Unison"
        }
    }

    var detail: String {
        switch self {
        case .local: return "Files on this device"
        case .lyssna: return "Approved community syncs · sends Spotify ID or ISRC"
        case .apple: return "Apple Music syncs · sends ISRC or song metadata"
        case .spicy: return "Community syncs · sends Spotify ID"
        case .spotify: return "Lyrics Spotify loads in this session"
        case .lrcred: return "Word sync · sends ISRC"
        case .lrclib: return "Line sync · sends title, artist, album and duration"
        case .netease: return "Third-party proxy · sends title and artist"
        case .unison: return "Community syncs · sends track ID, ISRC and song details"
        }
    }
}

enum StageMode: String, CaseIterable, Codable, Identifiable {
    case stage, cinema, sidebar, floating

    var id: Self { self }
    var isFullscreen: Bool { self == .stage || self == .cinema }

    var title: String {
        switch self {
        case .stage: return "Fullscreen"
        case .cinema: return "Cinema"
        case .sidebar: return "Now Playing sidebar"
        case .floating: return "Floating lyrics"
        }
    }

    var icon: String {
        switch self {
        case .stage: return "arrow.up.left.and.arrow.down.right"
        case .cinema: return "rectangle.inset.filled"
        case .sidebar: return "sidebar.right"
        case .floating: return "pip"
        }
    }
}

enum StageBackground: String, CaseIterable, Codable, Identifiable {
    case animated = "Animated artwork"
    case staticArt = "Soft artwork"
    case cover = "Cover artwork"
    case artist = "Artist artwork"
    case color = "Color wash"
    case canvas = "Spotify Canvas"
    case motionCover = "Motion cover"
    case none = "Black"

    var id: Self { self }
}

enum StageFont: Hashable, Codable, Identifiable {
    case inter, metropolis, system, rounded, serif, mono
    case imported(String)

    static let builtIn: [Self] = [.inter, .metropolis, .system, .rounded, .serif, .mono]
    private static let importedPrefix = "imported:"
    var id: Self { self }

    var title: String {
        switch self {
        case .inter: return "Inter"
        case .metropolis: return "Metropolis"
        case .system: return "System"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .mono: return "Monospaced"
        case .imported(let name): return name
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        if let builtIn = Self.builtIn.first(where: { $0.title == name }) {
            self = builtIn
        } else if name.hasPrefix(Self.importedPrefix) {
            self = .imported(String(name.dropFirst(Self.importedPrefix.count)))
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown Lyssna font.")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        let value: String
        if case .imported(let name) = self { value = Self.importedPrefix + name }
        else { value = title }
        try container.encode(value)
    }
}

enum LyricAlignment: String, CaseIterable, Codable, Identifiable {
    case natural = "By singer"
    case leading = "Leading"
    case trailing = "Trailing"

    var id: Self { self }
}

enum LyricWordCase: String, CaseIterable, Codable, Identifiable {
    case original = "Original"
    case lower = "lowercase"
    case upper = "UPPERCASE"
    case gibberish = "Gibberish"

    var id: Self { self }

    func apply(_ text: String) -> String {
        switch self {
        case .original: return text
        case .lower: return text.lowercased()
        case .upper: return text.uppercased()
        case .gibberish: return LyricGibberish.line(text)
        }
    }
}

enum LyricEffect: String, CaseIterable, Codable, Identifiable {
    case highlighter = "Highlighter"
    case gravity = "Space Gravity"
    case pulse = "Lyric pulse"
    case translations = "Translations"
    case romanization = "Romanization"
    case rainbow = "Rainbow lyrics"

    var id: Self { self }

    var icon: String {
        switch self {
        case .highlighter: return "highlighter"
        case .gravity: return "sparkles"
        case .pulse: return "waveform.path"
        case .translations: return "character.bubble"
        case .romanization: return "textformat.abc"
        case .rainbow: return "rainbow"
        }
    }
}

enum DeclutterItem: String, CaseIterable, Codable, Identifiable {
    case homePromos, homePreviews, homePills, homeEpisodeShelves, searchPreviews
    case playerExtras, playerAssistant, playerArtistInfo, playerPromotions, playerStockLyrics, canvas

    var id: Self { self }

    var title: String {
        switch self {
        case .homePromos: return "Home promos"
        case .homePreviews: return "Home previews"
        case .homePills: return "Home filter pills"
        case .homeEpisodeShelves: return "Episode shelves"
        case .playerExtras: return "Recommendations"
        case .playerAssistant: return "Assistant"
        case .playerArtistInfo: return "Artist biographies"
        case .playerPromotions: return "Videos, live events and merch"
        case .playerStockLyrics: return "Now Playing lyrics card"
        case .canvas: return "Canvas"
        case .searchPreviews: return "Search previews"
        }
    }
}

func clockText(_ value: TimeInterval) -> String {
    guard value.isFinite else { return "0:00" }
    let seconds = Int(min(max(value, 0), 360_000))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}
