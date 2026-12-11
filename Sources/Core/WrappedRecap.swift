import Foundation

struct WrappedRecap: Decodable, Equatable {
    var format: String
    var version: Int
    var stories: [Story]

    private(set) var campaign2026 = false

    enum CodingKeys: String, CodingKey { case format, version, stories }

    func soundtrack(at index: Int) -> Track? {
        guard stories.indices.contains(index) else { return nil }
        let story = stories[index]
        if let own = story.soundtrack { return own }
        guard let group = story.audioGroup, !group.isEmpty else { return nil }
        for previous in stories[..<index].reversed() {
            guard previous.audioGroup == group else { break }
            if let audio = previous.audio, audio.link != nil { return audio }
        }
        return nil
    }

    func campaignClip(at index: Int) -> URL? {
        guard stories.indices.contains(index) else { return nil }
        let story = stories[index]
        guard story.audio == nil else { return nil }
        if let explicit = Self.media(story.audioUrl) { return explicit }
        guard campaign2026, let group = story.audioGroup, let clip = Self.campaignAudio2026[group] else { return nil }
        return LyricsHTTP.url(host: "campaigns-service.spotifycdn.com", path: "/wrapped-2026/tracks/\(clip).mp3")
    }

    private static let campaignAudio2026 = [
        "listening-age": "listening-age-intro-109bd5af6cc38980e675a9a48fe3e43f",
        "relationship-status-intro": "relationship-status-intro-1419eef0051f5ccb5eea034ff2aadeae",
        "relationship-status-reveal": "relationship-status-reveal-sound-d48c8c6142a2d83806af048c6987765d",
        "wrapped-places": "listening-places-intro-track-393e279d34573d4648808c25b17522a4",
        "artist-cards": "artist-cards-intro-1b02c21611170620f0e5a410b59cb02c",
        "wrapped-twin-intro": "wrapped-twin-intro-4d117ca4020ee3368c53d37a28c1e50f",
        "time-machine": "time-machine-intro-eaa82da783a1c9d82cba5ac4aa15f96a",
    ]

    struct Story: Decodable, Equatable {
        var id: String
        var label: String?
        var summary: String?
        var background: String?
        var accent: String?
        var number: Int?
        var texture: String?
        var lines: [Line]?
        var facts: [Fact]?
        var songs: [Track]?
        var pictures: [Picture]?
        var tiers: [Line]?
        var quiz: Quiz?
        var pack: Pack?
        var audio: Track?
        var audioUrl: String?
        var audioGroup: String?
        var video: Video?
        var scene: Scene?
        var save: Playlist?
        var cards: [Pack.Card]?
        private(set) var timeMachine: TimeMachine?
        private(set) var genres: Genres?
        private(set) var ranking: Ranking?
        fileprivate(set) var summaryCards: [SummaryCard] = []

        enum CodingKeys: String, CodingKey {
            case id, label, summary, background, accent, number, texture, lines, facts, songs, pictures, tiers
            case quiz, pack, audio, video, scene, save, cards
            case audioUrl = "audio_url"
            case audioGroup = "audio_group"
        }

        var preview: URL? {
            [audioUrl, audio?.preview, songs?.first(where: { $0.preview != nil })?.preview]
                .compactMap(WrappedRecap.media).first
        }
        var soundtrack: Track? {
            if let audio, audio.link != nil { return audio }
            let tracks = songs ?? []
            return scene?.tracks?.first { $0.link != nil }
                ?? tracks.first { $0.startMs != nil && $0.link != nil }
                ?? tracks.first { $0.preview != nil && $0.link != nil }
                ?? tracks.first { $0.link != nil }
        }
        var artwork: URL? { pictures?.first.flatMap { WrappedRecap.media($0.url) } ?? WrappedRecap.media(texture) }
        var videoURL: URL? { WrappedRecap.media(scene?.video?.url ?? video?.url) }
        var listeningPlace: Bool {
            id == "wrapped-places-2" || (id.hasPrefix("wrapped-places-") && listeningPlaceHeading != nil)
        }
        private var listeningPlaceHeading: Int? {
            lines?.firstIndex { $0.text.stripped.lowercased() == "your listening place" }
        }
        var listeningPlacePanorama: URL? {
            guard listeningPlace else { return nil }
            if let thumbnail = WrappedRecap.media(scene?.thumbnail ?? scene?.video?.thumbnail ?? video?.thumbnail) {
                return thumbnail
            }
            guard let lines, let heading = listeningPlaceHeading, lines.indices.contains(heading + 1),
                  lines[heading + 1].text.firstMatch(of: #/\bboat\b/#.ignoresCase()) != nil else { return nil }
            return LyssnaResources.url("wrapped-boat", extension: "webp")
        }
        var hasListeningPlaceScene: Bool { listeningPlace && (listeningPlacePanorama != nil || videoURL != nil) }
        var listeningPlaceTracks: [Track] {
            let entries = [scene?.tracks, songs, audio.map { [$0] }].compactMap { $0 }.flatMap { $0 }
            var seen = Set<String>()
            return Array(entries.filter {
                ($0.link != nil || WrappedRecap.media($0.preview) != nil) && seen.insert($0.uri).inserted
            }.prefix(2))
        }
        var artistCards: [Pack.Card] { cards ?? pack?.cards ?? [] }
        var duration: TimeInterval {
            if let milliseconds = scene?.video?.ms ?? video?.ms, (1_000...120_000).contains(milliseconds) {
                return milliseconds / 1_000
            }
            let words = ((lines ?? []) + (quiz?.reveal ?? [])).reduce(0) { count, line in
                count + line.text.split(whereSeparator: \.isWhitespace).count
            }
            return min(13, max(5.2, 3.8 + Double(words) * 0.16))
        }

        mutating func normalize() {
            if id.lowercased().hasPrefix("listening-age"), quiz == nil { restoreListeningAgeQuiz() }
            if id.lowercased().hasPrefix("minutes-listened"), number != nil { restoreListeningTiers() }
            if let lines {
                timeMachine = TimeMachine(lines: lines, pictures: pictures ?? [], songs: songs ?? [])
                if timeMachine == nil, quiz == nil, pack == nil, !listeningPlace, videoURL == nil,
                   !id.hasPrefix("summary"), !Ranking.isPlaylist(storyID: id, lines: lines) {
                    genres = Genres(lines: lines, songs: songs ?? [])
                }
                if timeMachine == nil, genres == nil, quiz == nil, !id.hasPrefix("summary") {
                    ranking = Ranking(storyID: id, lines: lines, pictures: pictures ?? [], songs: songs ?? [])
                }
            }
        }

        private mutating func restoreListeningAgeQuiz() {
            guard let lines, let first = lines.firstIndex(where: { $0.text.stripped.lowercased() == "younger" }),
                  first >= 2, first + 2 < lines.count, lines[first + 1].text.stripped.lowercased() == "the same",
                  lines[first + 2].text.stripped.lowercased() == "older" else { return }
            let after = factAge(["listeningAge"]) ?? summary.flatMap { text in
                text.firstMatch(of: #/^Your listening age is (\d+)\b/#).flatMap { Int($0.1) }
            }
            guard let after, after > 0 else { return }
            let reveal = Array(lines.dropFirst(first + 3))
            let verdict = reveal.first?.text.lowercased() ?? ""
            let same = verdict.firstMatch(of: #/\b(stayed the same|unchanged|same age)\b/#) != nil
            let before = factAge(["lastYearListeningAge", "previousListeningAge", "listeningAgeLastYear"]) ?? (same ? after : nil)
            let answer: Int?
            if let before { answer = after < before ? 0 : after > before ? 2 : 1 }
            else if verdict.firstMatch(of: #/\byounger\b/#) != nil { answer = 0 }
            else if verdict.firstMatch(of: #/\bolder\b/#) != nil { answer = 2 }
            else { answer = nil }
            let choices = lines[first...(first + 2)].map { Quiz.Choice(text: $0.text) }
            quiz = Quiz(choices: choices, answer: answer, right: [lines[first - 2]], wrong: [lines[first - 1]],
                        reveal: reveal, before: before, after: after)
            self.lines = lines.prefix(first - 2).filter { before != nil || !$0.text.lowercased().contains("listening age last year") }
        }

        private func factAge(_ names: Set<String>) -> Int? {
            guard let value = facts?.first(where: { names.contains($0.name) })?.value,
                  (1...1_000).contains(value) else { return nil }
            return Int(exactly: value)
        }

        private mutating func restoreListeningTiers() {
            guard let lines else { return }
            if let tiers, !tiers.isEmpty {
                let names = Set(tiers.map(\.text))
                self.lines = lines.filter { !names.contains($0.text) }
                return
            }
            guard let header = lines.firstIndex(where: { $0.text.stripped.lowercased() == "minutes listened" }),
                  let boxed = lines[header].boxed else { return }
            let tags = lines.dropFirst(header + 1).prefix { line in
                line.boxed == boxed && line.size == lines[header].size &&
                    !line.text.contains(where: \.isNumber) && line.text.split(whereSeparator: \.isWhitespace).count <= 5
            }
            guard tags.count >= 2 else { return }
            tiers = Array(tags)
            self.lines = Array(lines.prefix(header + 1)) + lines.dropFirst(header + 1 + tags.count)
        }
    }

    struct SummaryCard: Equatable {
        struct Section: Equatable {
            let label: String
            var values: [String] = []
        }

        let title: String
        var sections: [Section] = []
        var artwork: [URL] = []

        static func read(_ story: Story, age: Int?, rankedArtists: [String], artwork: [String: String]) -> [Self] {
            guard story.id.hasPrefix("summary") else { return [] }
            var cards: [Self] = []
            for line in (story.lines ?? []).prefix(80) {
                let text = line.text.stripped
                guard !text.isEmpty else { continue }
                if text.hasPrefix("Your ") || cards.isEmpty {
                    cards.append(Self(title: text))
                    continue
                }
                let card = cards.count - 1
                if line.size == 6, text.split(whereSeparator: \.isWhitespace).allSatisfy({ $0.first?.isLowercase != true }) {
                    cards[card].sections.append(Section(label: text))
                } else if let section = cards[card].sections.indices.last {
                    cards[card].sections[section].values.append(text)
                }
            }
            let lists = cards.flatMap(\.sections).filter { $0.values.count > 2 }
            return cards.filter { !$0.sections.isEmpty }.enumerated().compactMap { index, original in
                var card = original
                for sectionIndex in card.sections.indices {
                    var section = card.sections[sectionIndex]
                    if section.label.caseInsensitiveCompare("Top Artists") == .orderedSame, !rankedArtists.isEmpty,
                       rankedArtists.count == 5 || section.values.allSatisfy(rankedArtists.contains) {
                        section.values = rankedArtists
                    }
                    if section.values.count <= 2,
                       let first = lists.first(where: { $0.label == section.label + "s" })?.values.first,
                       !section.values.contains(first) {
                        section.values.insert(first, at: 0)
                    }
                    if section.values.isEmpty, section.label.localizedCaseInsensitiveContains("age"), let age {
                        section.values = [String(age)]
                    }
                    card.sections[sectionIndex] = section
                }
                card.sections.removeAll { $0.values.isEmpty }
                guard !card.sections.isEmpty else { return nil }
                let named = card.sections.compactMap { section -> URL? in
                    guard section.values.count <= 2, let value = section.values.first else { return nil }
                    return WrappedRecap.media(artwork[value])
                }
                var seen = Set<URL>()
                let unique = named.filter { seen.insert($0).inserted }
                if unique.count >= 2 {
                    card.artwork = Array(unique.prefix(3))
                } else if let pictures = story.pictures, pictures.indices.contains(index),
                          let url = WrappedRecap.media(pictures[index].url) {
                    card.artwork = [url]
                }
                return card
            }
        }
    }

    struct Genres: Equatable {
        struct Pick: Equatable {
            let label: String
            let songs: [Track]
        }

        let heading: Line
        let picks: [Pick]

        init?(lines: [Line], songs: [Track]) {
            let labels = lines.dropFirst()
            guard let heading = lines.first, let size = labels.first?.size, (3...30).contains(labels.count),
                  [1, 2, 3, 4, 5, 7, 10, 17].contains(size), songs.count >= labels.count,
                  songs.count.isMultiple(of: labels.count),
                  labels.allSatisfy({ $0.size == size && !$0.text.stripped.isEmpty &&
                      $0.text.split(whereSeparator: \.isWhitespace).count <= 4 }) else { return nil }
            let count = songs.count / labels.count
            self.heading = heading
            picks = labels.enumerated().map { index, line in
                Pick(label: line.text, songs: Array(songs[(index * count)..<((index + 1) * count)]))
            }
        }
    }

    struct Ranking: Equatable {
        struct Entry: Equatable {
            let rank: Int
            let title: String
            let artwork: String?
            let song: Track?
            var subtitle: String?
            var note: String?
        }

        let introduction: [Line]
        let entries: [Entry]

        private static let playlistHeading = #/(?:your\s+)?top playlists/#.ignoresCase()

        static func isPlaylist(storyID: String, lines: [Line]) -> Bool {
            storyID.firstMatch(of: #/^top-playlists?(?:-|$)/#.ignoresCase()) != nil ||
                lines.contains { $0.text.stripped.wholeMatch(of: playlistHeading) != nil }
        }

        init?(storyID: String, lines: [Line], pictures: [Picture], songs: [Track]) {
            let isPlaylists = Self.isPlaylist(storyID: storyID, lines: lines)
            var content: [Line] = []
            var ranks: [Int: Int] = [:]
            let source = Array(lines.prefix(80))
            for (index, line) in source.enumerated() {
                if let rank = line.text.stripped.wholeMatch(of: #/#?([1-9][0-9]?)/#), let number = Int(rank.1),
                   source.indices.contains(index + 1), source[index + 1].size == 17 {
                    ranks[content.count] = number
                } else {
                    content.append(line)
                }
            }
            let starts = content.indices.filter { index in
                let line = content[index]
                return line.size == 17 && !line.text.stripped.isEmpty &&
                    !(isPlaylists && line.text.stripped.wholeMatch(of: Self.playlistHeading) != nil)
            }
            guard starts.count >= (isPlaylists ? 1 : 3), let first = starts.first else { return nil }
            introduction = Array(content[..<first])
            var entries: [Entry] = []
            let tracks = Dictionary(grouping: songs, by: { $0.title.stripped })
            for (index, start) in starts.enumerated() {
                let title = content[start].text.stripped
                let matches = tracks[title] ?? []
                let song = Set(matches.map(\.uri)).count == 1 ? matches.first : nil
                let namedImage = pictures.first { $0.alt?.stripped == title }?.url
                let artwork = song?.image ?? namedImage ?? (pictures.count == starts.count ? pictures[index].url : nil)
                var entry = Entry(rank: ranks[start] ?? index + 1, title: title, artwork: artwork, song: song)
                let end = starts.indices.contains(index + 1) ? starts[index + 1] : content.count
                var notes: [String] = []
                for line in content[(start + 1)..<end] {
                    let text = line.text.stripped
                    guard !text.isEmpty else { continue }
                    if entry.subtitle == nil && (text == song?.artists || text.split(whereSeparator: \.isWhitespace).count <= 6) {
                        entry.subtitle = text
                    } else {
                        notes.append(text)
                    }
                }
                entry.subtitle = entry.subtitle ?? song?.artists
                entry.note = notes.isEmpty ? nil : notes.joined(separator: " ")
                entries.append(entry)
            }
            self.entries = entries.sorted { $0.rank < $1.rank }
        }
    }

    struct TimeMachine: Equatable {
        struct Entry: Equatable {
            let year: String
            var text: String = ""
            var image: String?
            var song: Track?
        }

        let introduction: [Line]
        let entries: [Entry]

        init?(lines: [Line], pictures: [Picture], songs: [Track]) {
            let year = #/(?:19|20)[0-9]{2}/#
            guard let start = lines.firstIndex(where: { $0.text.stripped.wholeMatch(of: year) != nil }) else { return nil }
            var entries: [Entry] = []
            for line in lines[start...] {
                let text = line.text.stripped
                if text.wholeMatch(of: year) != nil {
                    entries.append(Entry(year: text))
                } else if let index = entries.indices.last, !text.isEmpty {
                    entries[index].text += entries[index].text.isEmpty ? text : " " + text
                }
            }
            guard entries.count >= 3 else { return nil }
            for index in entries.indices {
                if pictures.isEmpty {
                    if songs.indices.contains(index) { entries[index].image = songs[index].image }
                } else if pictures.indices.contains(index) {
                    entries[index].image = pictures[index].url
                }
                if songs.count >= entries.count { entries[index].song = songs[index] }
            }
            introduction = Array(lines[..<start])
            self.entries = entries
        }

        func introduction(for index: Int) -> [Line] {
            let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
            let ordinal: String
            if ordinals.indices.contains(index) {
                ordinal = ordinals[index]
            } else {
                let number = index + 1
                let suffix = (11...13).contains(number % 100) ? "th" : ([1: "st", 2: "nd", 3: "rd"][number % 10] ?? "th")
                ordinal = "\(number)\(suffix)"
            }
            return introduction.map { source in
                var line = source
                line.text = line.text.replacing(#/\bfirst(?=\s+year\b)/#.ignoresCase(), with: { word in
                    word.output.first?.isUppercase == true ? ordinal.capitalized : ordinal
                })
                return line
            }
        }
    }

    struct Line: Decodable, Equatable {
        var text: String
        var size: Double?
        var boxed: String?
        var colour: String?
    }

    struct Fact: Decodable, Equatable {
        var name: String
        var value: Double
    }

    struct Picture: Decodable, Equatable {
        var url: String
        var alt: String?
    }

    struct Track: Decodable, Equatable, Identifiable {
        var uri: String
        var title: String
        var artists: String?
        var image: String?
        var preview: String?
        var startMs: Double?

        enum CodingKeys: String, CodingKey {
            case uri, title, artists, image, preview
            case startMs = "start_ms"
        }

        var id: String { uri }
        var link: URL? { uri.spotifyCatalogLink(kind: "track") }
    }

    struct Video: Decodable, Equatable {
        var url: String?
        var ms: Double?
        var thumbnail: String?
    }
    struct Scene: Decodable, Equatable {
        var video: Video?
        var thumbnail: String?
        var tracks: [Track]?
    }
    struct Playlist: Decodable, Equatable {
        var uri: String
        var label: String?
        var name: String?
    }

    struct Quiz: Decodable, Equatable {
        struct Choice: Decodable, Equatable {
            var text: String
            var detail: String?
            var image: String?
        }
        var choices: [Choice]
        var answer: Int?
        var right: [Line]?
        var wrong: [Line]?
        var reveal: [Line]?
        var revealSong: Track?
        var revealAudioURL: String?
        var before: Int?
        var after: Int?

        enum CodingKeys: String, CodingKey {
            case choices, answer, right, wrong, reveal, before, after
            case revealSong = "reveal_song"
            case revealAudioURL = "reveal_audio_url"
        }
    }

    struct Pack: Decodable, Equatable {
        struct Artwork: Decodable, Equatable {
            var url: String?

            init(from decoder: any Decoder) throws {
                if let value = try? decoder.singleValueContainer().decode(String.self) { url = value }
                else { url = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .url) }
            }

            enum CodingKeys: String, CodingKey { case url }
        }

        struct Card: Decodable, Equatable {
            struct Stat: Decodable, Equatable {
                var label: String
                var value: String
                var slot: String?
                var secondary: String?
            }
            struct TopSong: Decodable, Equatable {
                var name: String?
                var label: String?
                var art: Artwork?
            }
            var name: String
            var rank: Int
            var image: Artwork?
            var sticker: Artwork?
            var colour: String?
            var textColour: String?
            var colours: [String]?
            var backColours: [String]?
            var foil: Artwork?
            var stats: [Stat]?
            var topSong: TopSong?

            enum CodingKeys: String, CodingKey {
                case name, rank, image, sticker, colour, colours, stats
                case textColour = "text_colour"
                case backColours = "back_colours"
                case foil = "text_foil"
                case topSong = "top_song"
            }
        }
        var variant: String?
        var cards: [Card]?
        var wrapper: Artwork?
        var title: Artwork?
        var light: Artwork?
        var border: Artwork?
        var logo: Artwork?

        enum CodingKeys: String, CodingKey {
            case variant, cards, logo
            case wrapper = "wrapper_image"
            case title = "title_image"
            case light = "opening_light"
            case border = "artist_border"
        }
    }

    static let byteLimit = 1_048_576
    private static var cacheURL: URL {
        URL.applicationSupportDirectory.appending(path: "Lyssna/Wrapped", directoryHint: .isDirectory)
            .appending(path: "recap.json")
    }

    static func restore() throws -> Self? {
        guard FileManager.default.fileExists(atPath: cacheURL.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: cacheURL)
        defer { try? handle.close() }
        return try parse(handle.read(upToCount: byteLimit + 1) ?? Data())
    }

    static func save(_ data: Data) throws -> Self {
        let recap = try parse(data)
        let folder = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return recap
    }

    static func removeSaved() throws {
        if FileManager.default.fileExists(atPath: cacheURL.path) { try FileManager.default.removeItem(at: cacheURL) }
    }

    static func parse(_ data: Data) throws -> WrappedRecap {
        guard data.count <= byteLimit,
              var recap = try? JSONDecoder().decode(Self.self, from: data),
              recap.format == "lyssna-wrapped", recap.version == 1 else {
            throw LyricsServiceError.unavailable("Choose a valid Lyssna Wrapped recap.")
        }
        recap.stories = Array(recap.stories.prefix(100).filter { !$0.id.stripped.isEmpty })
        guard !recap.stories.isEmpty else { throw LyricsServiceError.unavailable("This recap has no stories.") }
        for index in recap.stories.indices { recap.stories[index].normalize() }
        recap.prepareSummaryCards()
        recap.campaign2026 = recap.stories.contains {
            guard let texture = media($0.texture) else { return false }
            return texture.host == "campaigns-service.spotifycdn.com" && texture.path.hasPrefix("/wrapped-2026/")
        }
        return recap
    }

    private mutating func prepareSummaryCards() {
        guard stories.contains(where: { $0.id.hasPrefix("summary") }) else { return }
        var artwork: [String: String] = [:]
        var artists: [String] = []
        for story in stories {
            let cards = story.artistCards
            let ranked = (1...5).compactMap { rank in cards.first { $0.rank == rank } }
                .enumerated().prefix { $0.element.rank == $0.offset + 1 }.map { $0.element.name }
            if ranked.count > artists.count { artists = ranked }
            for picture in story.pictures ?? [] {
                if let title = picture.alt, artwork[title] == nil { artwork[title] = picture.url }
            }
            for song in [story.audio].compactMap({ $0 }) + (story.songs ?? []) {
                if artwork[song.title] == nil { artwork[song.title] = song.image }
            }
        }
        let age = stories.lazy.compactMap { $0.quiz?.after }.first
        for index in stories.indices where stories[index].id.hasPrefix("summary") {
            stories[index].summaryCards = SummaryCard.read(stories[index], age: age, rankedArtists: artists, artwork: artwork)
        }
    }

    static func media(_ value: String?) -> URL? {
        guard let value, value.utf8.count <= 500 else { return nil }
        if value.hasPrefix("spotify:image:") {
            let image = value.dropFirst("spotify:image:".count)
            guard image.wholeMatch(of: #/[A-Fa-f0-9]+/#) != nil else { return nil }
            return LyricsHTTP.url(host: "i.scdn.co", path: "/image/\(image)")
        }
        if value.hasPrefix("spotify:mosaic:") {
            let image = value.dropFirst("spotify:mosaic:".count).replacingOccurrences(of: ":", with: "")
            guard image.wholeMatch(of: #/[A-Fa-f0-9]{160}/#) != nil else { return nil }
            return LyricsHTTP.url(host: "mosaic.scdn.co", path: "/640/\(image)")
        }
        guard let url = URL(string: value), url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        if host == "scdn.co" || host.hasSuffix(".scdn.co") ||
            host == "spotifycdn.com" || host.hasSuffix(".spotifycdn.com") ||
            host == "spotify.com" || host.hasSuffix(".spotify.com") { return url }
        return nil
    }
}
