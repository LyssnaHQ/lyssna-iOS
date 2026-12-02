import Foundation
import Observation

@MainActor @Observable final class LyssnaSession {
    enum LyricsState: Equatable {
        case noSong, loading, ready, unavailable
        case failed(String)
    }

    let playback: Playback
    let preferences: LyssnaPreferences
    let library: LyricLibrary
    let service: LyssnaService
    let preview: Bool
    private let remote = RemoteLyrics()
    private(set) var document: LyricDocument?
    private(set) var state: LyricsState = .noSong
    private(set) var motionCover: URL?
    private(set) var revision = 0

    @ObservationIgnored private var native = [String: LyricDocument]()
    @ObservationIgnored private var nativePayloads = [String: Int]()
    @ObservationIgnored private var fixtures = [String: LyricDocument]()
    @ObservationIgnored private var cache = [Lookup: Entry]()
    @ObservationIgnored private var displayedSong: String?
    @ObservationIgnored private var readings = [String: [String: String]]()

    private struct Lookup: Hashable {
        var uri: String
        var source: LyricSource
    }

    private struct Entry {
        var document: LyricDocument?
        var expires: Date
    }

    struct Request: Equatable {
        var song: Song?
        var order: [LyricSource]
        var disabled: Set<LyricSource>
        var preferred: LyricSource?
        var revision: Int
    }

    init(playback: Playback? = nil, preview: Bool = false) {
        self.playback = playback ?? Playback()
        self.preview = preview
        preferences = .shared
        library = .shared
        service = .shared
        self.playback.trackChanged = { [library] song in library.trackChanged(to: song) }
    }

    var request: Request {
        let settings = preferences.values
        let song = playback.song
        return Request(song: song, order: settings.sourceOrder, disabled: settings.disabledSources,
                       preferred: song.flatMap { settings.preferredSources[$0.uri] }, revision: revision)
    }

    var offset: TimeInterval {
        preferences.values.offset + (playback.song.flatMap { preferences.values.songOffsets[$0.uri] } ?? 0)
    }

    func load(_ request: Request) async {
        guard let song = request.song else {
            document = nil
            motionCover = nil
            displayedSong = nil
            state = .noSong
            return
        }
        if displayedSong != song.uri {
            motionCover = song.motionCover
            document = nil
        }
        displayedSong = song.uri
        if let local = library.document(for: song), !request.disabled.contains(.local), request.preferred == nil || request.preferred == .local {
            install(local, song: song)
            return
        }
        if preview, let fixture = fixtures[song.uri] {
            install(fixture, song: song)
            return
        }
        state = .loading
        let sources = ([request.preferred].compactMap { $0 } + request.order)
            .reduce(into: [LyricSource]()) { order, source in
                if !order.contains(source), !request.disabled.contains(source) { order.append(source) }
            }
        var reachedSource = false
        var failure: String?
        for source in sources {
            guard !Task.isCancelled, playback.song?.uri == song.uri else { return }
            do {
                let result = try await lyrics(from: source, for: song)
                guard !Task.isCancelled, playback.song?.uri == song.uri else { return }
                reachedSource = true
                if let result, result.usable {
                    let resolved = await preferWordSync(over: result, song: song, request: request, sources: sources)
                    guard !Task.isCancelled, playback.song?.uri == song.uri else { return }
                    install(resolved, song: song)
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                failure = error.localizedDescription
            }
        }
        guard !Task.isCancelled, playback.song?.uri == song.uri else { return }
        document = nil
        if let failure, !reachedSource { state = .failed(failure) }
        else { state = .unavailable }
    }

    func reload(clearSavedLookups: Bool = false) {
        if clearSavedLookups {
            cache.removeAll()
        } else if let song = playback.song {
            library.reload(song)
            cache = cache.filter { $0.key.uri != song.uri }
        }
        revision += 1
    }

    func localLyricsChanged() { revision += 1 }

    func acceptPreviewLyrics(_ document: LyricDocument, for song: Song) {
        fixtures[song.uri] = document
    }

    func applyTranslations(_ translations: [UUID: String], to source: LyricDocument, songURI: String) {
        guard playback.song?.uri == songURI, displayedSong == songURI,
              let document, document.lines.map(\.id) == source.lines.map(\.id) else { return }
        if readings.count >= 24, readings[songURI] == nil, let oldest = readings.keys.first {
            readings.removeValue(forKey: oldest)
        }
        var supplied = readings[songURI] ?? [:]
        for line in source.lines {
            if let translation = translations[line.id], !translation.isEmpty { supplied[line.text] = translation }
        }
        readings[songURI] = supplied
        self.document = withTranslations(document, for: songURI)
    }

    func acceptNativeLyrics(_ data: Data, for uri: String) {
        guard let uri = uri.spotifyTrackURI, nativePayloads[uri] != data.hashValue,
              let document = Self.decodeSpotify(data), document.usable else { return }
        if native.count >= 48 && native[uri] == nil, let oldest = native.keys.first {
            native.removeValue(forKey: oldest)
            nativePayloads.removeValue(forKey: oldest)
        }
        nativePayloads[uri] = data.hashValue
        native[uri] = document
        let currentOrder = [request.preferred].compactMap { $0 } + request.order
        let nativeRank = currentOrder.firstIndex(of: .spotify) ?? Int.max
        let shownRank = self.document.flatMap { currentOrder.firstIndex(of: $0.source) } ?? Int.max
        if playback.song?.uri == uri, !request.disabled.contains(.spotify), nativeRank <= shownRank {
            revision += 1
        }
    }

    func loadMotionCover(for song: Song) async {
        guard !preview, song.motionCover == nil,
              let url = try? await remote.motionCover(for: song),
              !Task.isCancelled, playback.song?.uri == song.uri else { return }
        motionCover = url
    }

    private func lyrics(from source: LyricSource, for song: Song) async throws -> LyricDocument? {
        switch source {
        case .local: return library.document(for: song)
        case .spotify: return native[song.uri]
        default:
            guard !preview else { return nil }
            let key = Lookup(uri: song.uri, source: source)
            if let hit = cache[key], hit.expires > Date() { return hit.document }
            let result = try await remote.fetch(source, for: song)
            if !Task.isCancelled {
                if cache.count >= 128, let oldest = cache.min(by: { $0.value.expires < $1.value.expires })?.key {
                    cache.removeValue(forKey: oldest)
                }
                cache[key] = Entry(document: result, expires: Date().addingTimeInterval(result == nil ? 40 : 240))
            }
            return result
        }
    }

    private func install(_ result: LyricDocument, song: Song) {
        document = withTranslations(result.prepared(for: song.duration), for: song.uri)
        state = .ready
    }

    private func preferWordSync(over result: LyricDocument, song: Song, request: Request, sources: [LyricSource]) async -> LyricDocument {
        guard result.source == .apple, result.timing != .word, !result.instrumental,
              request.preferred != .apple, let index = sources.firstIndex(of: .apple) else { return result }
        for candidate in sources.dropFirst(index + 1) where candidate == .spicy || candidate == .lrcred {
            guard !Task.isCancelled else { break }
            if let alternate = try? await lyrics(from: candidate, for: song), alternate.timing == .word {
                return alternate
            }
        }
        return result
    }

    private func withTranslations(_ source: LyricDocument, for uri: String) -> LyricDocument {
        guard let supplied = readings[uri] else { return source }
        var result = source
        for index in result.lines.indices where result.lines[index].translation.isEmpty {
            result.lines[index].translation = supplied[result.lines[index].text] ?? ""
        }
        return result
    }

    private static func decodeSpotify(_ data: Data) -> LyricDocument? {
        struct Payload: Decodable {
            struct Line: Decodable {
                var startTimeMs: String
                var endTimeMs: String?
                var words: String
            }
            var syncType: String
            var lines: [Line]
            var providerDisplayName: String?
            var isInstrumental: Bool?
        }
        struct Envelope: Decodable { var lyrics: Payload }
        guard data.count <= 4_194_304 else { return nil }
        let decoder = JSONDecoder()
        guard let lyrics = (try? decoder.decode(Envelope.self, from: data))?.lyrics
            ?? (try? decoder.decode(Payload.self, from: data)) else { return nil }
        let lines = lyrics.lines.map {
            LyricLine(text: $0.words, start: (Double($0.startTimeMs) ?? 0) / 1_000,
                      end: (Double($0.endTimeMs ?? "") ?? 0) / 1_000)
        }
        return LyricDocument(lines: lines, timing: lyrics.syncType == "LINE_SYNCED" ? .line : .text,
                             source: .spotify, instrumental: lyrics.isInstrumental == true,
                             credit: lyrics.providerDisplayName)
    }
}
