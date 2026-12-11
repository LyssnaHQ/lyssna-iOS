import Foundation
import Observation
import OSLog

private extension LyricDocument {
    var lookupTimingRank: Int {
        if instrumental { return 0 }
        switch timing {
        case .text: return 1
        case .line: return estimated ? 1 : 2
        case .word:
            return !estimated && lines.contains(where: { $0.words.contains(where: \.hasTiming) }) ? 3 : 2
        }
    }
}

@MainActor @Observable final class LyssnaSession {
    enum LyricsState: Equatable {
        case noSong, loading, ready, unavailable
        case failed(String)
    }

    let playback: Playback
    let preferences: LyssnaPreferences
    let library: LyricLibrary
    let service: LyssnaService
    let diagnostics = LyricDiagnostics()
    let creatorCapture = CreatorCapture()
    let autoCapture = CreatorAutoCapture()
    let creatorRepeat = CreatorRepeat()
    @ObservationIgnored var creatorClipboard: (text: String, lines: [LyricLine])?
    let preview: Bool
    private let remote = RemoteLyrics()
    private static let sourceLog = Logger(subsystem: "org.lyssna.spotify", category: "lyrics")
    private(set) var document: LyricDocument? {
        didSet {
            preparedLyrics.removeAll()
            romanizationTasks.values.forEach { $0.cancel() }
            romanizationTasks.removeAll()
            romanizationInputs.removeAll()
            romanized.removeAll()
            onlineTranslationTask?.cancel()
            onlineTranslationTask = nil
            onlineReadings = nil
            estimateTasks.values.forEach { $0.cancel() }
            estimateTasks.removeAll()
            estimateRequests.removeAll()
            refinedTiming.removeAll()
            writerTask?.cancel()
            writerTask = nil
            writerRequest = nil
            supplementalWriters = nil
        }
    }
    private(set) var state: LyricsState = .noSong
    private(set) var motionCover: URL?
    private var canvasFrame: (track: String, url: URL, seconds: TimeInterval)?
    private var motionCoverRemote: URL?
    private(set) var winterSchedule: WinterSchedule?
    private(set) var syncVersions: LyricSyncVersions?
    private(set) var revision = 0
    private(set) var playbackGeneration = UUID()
    private(set) var stageDraft: StageDraft?
    @ObservationIgnored private var reportedPlay: UUID?

    @ObservationIgnored private var native = [String: LyricDocument]()
    @ObservationIgnored private var nativePayloads = [String: Int]()
    @ObservationIgnored private var fixtures = [String: LyricDocument]()
    @ObservationIgnored private var cache = [Lookup: Entry]()
    @ObservationIgnored private var localRecordingCache = [String: LocalRecordingEntry]()
    @ObservationIgnored private var displayedSong: String?
    @ObservationIgnored private var readings = [String: [String: String]]()
    @ObservationIgnored private var activeLoad: Load?
    // Space Gravity can estimate words while the Now Playing card uses line timing.
    @ObservationIgnored private var preparedLyrics = [Bool: (Presentation, DisplayedLyrics)]()
    @ObservationIgnored private var romanizationTasks = [Bool: Task<Void, Never>]()
    @ObservationIgnored private var romanizationInputs = [Bool: LyricRomanizer.Input]()
    private var romanized = [Bool: (input: LyricRomanizer.Input, readings: [LyricRomanizer.Reading?]?)]()
    @ObservationIgnored private var onlineTranslationTask: Task<Void, Never>?
    private var onlineReadings: (language: String, lines: [String: String])?
    @ObservationIgnored private var estimateTasks = [Bool: Task<Void, Never>]()
    @ObservationIgnored private var estimateRequests = [Bool: EstimateRequest]()
    private var refinedTiming = [Bool: (request: EstimateRequest, lines: [UUID: EstimatedLyricTiming.Adjustment])]()
    @ObservationIgnored private var writerTask: Task<Void, Never>?
    @ObservationIgnored private var writerRequest: WriterRequest?
    private var supplementalWriters: (request: WriterRequest, names: [String])?

    private struct WriterRequest: Equatable {
        let uri: String
        let songID: UUID?
        let appleEnabled: Bool
    }

    struct StageDraft {
        let songURI: String
        let document: LyricDocument
        var showingDraft = true
        var reviewer: Bool?
    }

    private struct EstimateRequest: Equatable {
        let uri: String
        let duration: TimeInterval
        let offset: TimeInterval
        let savedRevision: Int
        let estimateWords: Bool
    }

    private struct Presentation: Equatable {
        var duration: TimeInterval
        var lyricFont: StageFont
        var estimateLines: Bool
        var estimateWords: Bool
        var estimateRequest: EstimateRequest?
        var onlineLanguage: String?
        var repairApple: Bool
        var splitBrackets: Bool
        var writerRequest: WriterRequest?
        var wording: LyricWording
    }

    struct DisplayedLyrics {
        let document: LyricDocument
        let font: StageFont
    }

    private struct Lookup: Hashable {
        var uri: String
        var source: LyricSource
        var title: String
        var artist: String
        var album: String
        var isrc: String?
        var duration: TimeInterval
        var uncurated: Bool
        var modelTiming: Bool

        init(_ source: LyricSource, song: Song, request: Request) {
            uri = song.uri
            self.source = source
            title = song.title
            artist = song.artist
            album = song.album
            isrc = song.recordingCode
            duration = song.duration.isFinite ? max(0, song.duration) : 0
            uncurated = source == .lyssna && request.uncurated
            modelTiming = source == .lrcred && request.modelTiming
        }
    }

    private struct Entry {
        var document: LyricDocument?
        var expires: Date
    }

    private struct LocalRecordingEntry {
        let identity: LocalRecordingMatch.Identity
        let code: String?
        let expires: Date
    }

    private struct Load {
        var id: UUID
        var request: Request
        var task: Task<Void, Never>
    }

    struct Request: Equatable {
        var song: Song?
        var order: [LyricSource]
        var disabled: Set<LyricSource>
        var preferred: LyricSource?
        var uncurated: Bool
        var modelTiming: Bool
        var autoMatchLocalRecordings: Bool
        var syncPreference: LyricSyncPreference
        var revision: Int

        var sources: [LyricSource] {
            var excluded = disabled
            return ([preferred].compactMap { $0 } + order).filter { excluded.insert($0).inserted }
        }

        func rank(of document: LyricDocument, in sources: [LyricSource]) -> Int? {
            guard let index = sources.firstIndex(of: document.source) else { return nil }
            if document.source == .spicy, document.upstreamSource == .apple, preferred != .spicy,
               let appleIndex = sources.firstIndex(of: .apple) {
                return max(index, appleIndex)
            }
            return index
        }
    }

    init(playback: Playback? = nil, preview: Bool = false) {
        self.playback = playback ?? Playback()
        self.preview = preview
        preferences = .shared
        library = .shared
        service = .shared
        self.playback.trackChanged = { [weak self] song in self?.trackChanged(to: song) }
        self.playback.playbackRestarted = { [weak self] in self?.playbackGeneration = UUID() }
    }

    var identifiedSong: Song? {
        var song = playback.song
        if let raw = song, raw.recordingCode == nil, let code = LocalRecordingMatch.savedCode(for: raw) {
            song?.isrc = code
        }
        return song
    }

    var request: Request {
        let settings = preferences.values
        let song = identifiedSong
        return Request(song: song, order: settings.sourceOrder, disabled: settings.disabledSources,
                       preferred: song.flatMap { settings.preferredSources[$0.uri] },
                       uncurated: settings.displayUncuratedLyrics, modelTiming: settings.allowLrcRedModelTiming,
                       autoMatchLocalRecordings: settings.autoMatchLocalRecordings,
                       syncPreference: settings.syncPreference,
                       revision: revision)
    }

    var offset: TimeInterval {
        preferences.values.offset + (playback.song.flatMap { preferences.values.songOffsets[$0.uri] } ?? 0)
    }

    func reviewingLyrics(_ settings: LyssnaSettings) -> Bool {
        if let stageDraft, stageDraft.showingDraft {
            return stageDraft.reviewer ?? (settings.reviewer != .off)
        }
        return settings.reviewer == .always ||
            (settings.reviewer == .temporary && playback.song.map { library.isTemporary($0) } == true)
    }

    func lyricsForDisplay(_ settings: LyssnaSettings) -> LyricDocument? {
        displayedLyrics(settings)?.document
    }

    func displayedLyrics(_ settings: LyssnaSettings, useGravityTiming: Bool = false) -> DisplayedLyrics? {
        guard let source = document else { return nil }
        var document = source
        let reviewing = reviewingLyrics(settings)
        let translateOnline = settings.onlineLyricTranslations && settings.translationMode != .off && !reviewing
        let highlighterNeedsTiming = document.timing == .text && settings.effects.contains(.highlighter)
        let estimateWords = !reviewing && (settings.estimateWords || useGravityTiming || highlighterNeedsTiming)
        let estimateLines = !reviewing && settings.estimatePlainLines
        let repairApple = !reviewing && document.timing == .word &&
            (document.source == .apple || document.upstreamSource == .apple)
        let estimatesTiming = (estimateWords && document.timing != .word) || (estimateLines && document.timing == .text)
        let timingRequest = estimatesTiming && !preview && !document.instrumental
            ? playback.song.map { EstimateRequest(uri: $0.uri, duration: $0.duration, offset: offset + document.offset,
                                                  savedRevision: autoCapture.savedRevision, estimateWords: estimateWords) }
            : nil
        let writerLookup = missingWriterRequest(for: document, settings: settings)
        let presentation = Presentation(duration: playback.song?.duration ?? 0,
                                        lyricFont: settings.effectiveLyricFont,
                                        estimateLines: estimateLines,
                                        estimateWords: estimateWords, estimateRequest: timingRequest,
                                        onlineLanguage: translateOnline ? OnlineLyricTranslation.language : nil,
                                        repairApple: repairApple,
                                        splitBrackets: !reviewing && (repairApple || estimateWords || document.source == .lrcred),
                                        writerRequest: writerLookup,
                                        wording: LyricWording(filter: reviewing ? .original : settings.wordCase,
                                                              romanization: settings.romanizationMode,
                                                              translation: settings.translationMode,
                                                              romajiAsWritten: settings.romajiAsWritten))
        let cachedReadings = romanized[estimateWords]
        let translations = onlineTranslations(for: document, language: presentation.onlineLanguage)
        let refined = refinedTiming[estimateWords].flatMap { $0.request == timingRequest ? $0.lines : nil }
        let writers = displaySongwriters(writerLookup, isrc: document.isrc)
        if let (previous, prepared) = preparedLyrics[estimateWords], previous == presentation { return prepared }
        if !writers.isEmpty { document.writers = writers }
        if !translations.isEmpty {
            for index in document.lines.indices where document.lines[index].translation.stripped.isEmpty {
                let text = OnlineLyricTranslation.normalized(document.lines[index].text)
                if let translated = translations[text] { document.lines[index].translation = translated }
            }
        }
        if presentation.estimateWords {
            document = document.estimatingWords(duration: presentation.duration)
        } else if presentation.estimateLines {
            document = document.estimatingLines(duration: presentation.duration)
        }
        if document.estimated, let timingRequest, let song = playback.song, song.uri == timingRequest.uri {
            if let refined {
                for index in document.lines.indices {
                    let id = document.lines[index].id
                    refined[id]?.apply(to: &document.lines[index])
                }
            } else if estimateRequests[estimateWords] != timingRequest {
                refineEstimatedTiming(document.lines, source: source, song: song, request: timingRequest)
            }
        }
        let generatedWords = document.estimated && presentation.estimateWords
        if presentation.splitBrackets, document.timing == .word {
            if generatedWords { document.splitGeneratedVocals() }
            else if repairApple || document.source == .lrcred {
                document.lines = BracketVocals.split(document.lines, preserveStandalone: document.source == .lrcred)
            }
        }
        if repairApple, AppleWordTiming.split(&document.lines) { document.splitProviderWords = true }

        var readingsByID = [UUID: LyricRomanizer.Reading?]()
        if settings.romanizationMode != .off, !document.instrumental {
            let input = LyricRomanizer.Input(document.lines, asWritten: settings.romajiAsWritten)
            if let cachedReadings, cachedReadings.input == input {
                for (line, reading) in zip(document.lines, cachedReadings.readings ?? []) {
                    readingsByID.updateValue(reading, forKey: line.id)
                }
            } else if romanizationInputs[estimateWords] != input {
                generateDisplayReadings(input, estimateWords: estimateWords)
            }
        }
        presentation.wording.apply(to: &document, engineReadings: readingsByID)
        let font = StageTypography.lyricFont(presentation.lyricFont, for: document.lines)
        let displayed = DisplayedLyrics(document: document, font: font)
        preparedLyrics[estimateWords] = (presentation, displayed)
        return displayed
    }

    private func missingWriterRequest(for document: LyricDocument, settings: LyssnaSettings) -> WriterRequest? {
        guard !preview, document.writers.isEmpty, !document.instrumental, !document.lines.isEmpty,
              let song = playback.song, displayedSong == song.uri else { return nil }
        let appleEnabled = !settings.disabledSources.contains(.apple) && document.source != .apple && document.upstreamSource != .apple
        let songID = document.attribution?.songID
        guard appleEnabled || songID != nil else { return nil }
        return WriterRequest(uri: song.uri, songID: songID, appleEnabled: appleEnabled)
    }

    private func displaySongwriters(_ lookup: WriterRequest?, isrc: String?) -> [String] {
        let cached = supplementalWriters
        if writerRequest == lookup { return cached?.request == lookup ? cached?.names ?? [] : [] }
        writerTask?.cancel()
        writerTask = nil
        writerRequest = lookup
        guard let lookup, var song = identifiedSong, song.uri == lookup.uri else { return [] }
        if song.recordingCode == nil { song.isrc = isrc }
        writerTask = Task {
            var names = [String]()
            if let songID = lookup.songID { names = await service.songwriterCredits(for: songID) }
            if names.isEmpty, lookup.appleEnabled, !Task.isCancelled, playback.song?.uri == lookup.uri {
                names = (try? await lyrics(from: .apple, for: song, request: request))?.writers ?? []
            }
            guard !Task.isCancelled, writerRequest == lookup else { return }
            writerTask = nil
            preparedLyrics.removeAll()
            supplementalWriters = (lookup, names)
        }
        return []
    }

    private func refineEstimatedTiming(_ lines: [LyricLine], source: LyricDocument, song: Song, request: EstimateRequest) {
        let estimateWords = request.estimateWords
        estimateTasks[estimateWords]?.cancel()
        estimateRequests[estimateWords] = request
        estimateTasks[estimateWords] = Task {
            let worker = Task.detached(priority: .utility) {
                EstimatedLyricTiming.refine(lines, source: source, for: song, offset: request.offset)
            }
            let adjustments = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            estimateTasks[estimateWords] = nil
            preparedLyrics[estimateWords] = nil
            refinedTiming[estimateWords] = (request, adjustments)
        }
    }

    private func onlineTranslations(for document: LyricDocument, language: String?) -> [String: String] {
        guard let language, !preview, document.source != .local, !document.instrumental else {
            onlineTranslationTask?.cancel()
            onlineTranslationTask = nil
            return [:]
        }
        if let onlineReadings, onlineReadings.language == language { return onlineReadings.lines }
        if onlineTranslationTask == nil {
            let lines = document.lines
            onlineTranslationTask = Task {
                let result = await OnlineLyricTranslation.shared.translate(lines, to: language)
                guard !Task.isCancelled else { return }
                onlineTranslationTask = nil
                preparedLyrics.removeAll()
                onlineReadings = (language, result)
            }
        }
        return [:]
    }

    private func generateDisplayReadings(_ input: LyricRomanizer.Input, estimateWords: Bool) {
        romanizationTasks[estimateWords]?.cancel()
        romanizationInputs[estimateWords] = input
        romanizationTasks[estimateWords] = Task {
            let worker = Task.detached(priority: .userInitiated) { LyricRomanizer.read(input) }
            let readings = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            romanizationTasks[estimateWords] = nil
            preparedLyrics[estimateWords] = nil
            romanized[estimateWords] = (input, readings)
        }
    }

    func timedLyrics(for songURI: String) -> LyricDocument? {
        guard displayedSong == songURI, playback.song?.uri == songURI,
              let document, document.timing != .text, !document.instrumental else { return nil }
        return document
    }

    func currentCreatorLyrics(for song: Song, estimateWords: Bool) -> LyricDocument? {
        guard displayedSong == song.uri, playback.song?.uri == song.uri, let source = document,
              var seed = source.creatorSeed else { return nil }
        guard estimateWords else { return seed }
        seed = seed.estimatingWords(duration: song.duration)
        guard seed.estimated, seed.timing == .word else { return seed }
        let request = EstimateRequest(uri: song.uri, duration: song.duration, offset: offset + source.offset,
                                      savedRevision: autoCapture.savedRevision, estimateWords: true)
        if let refinement = refinedTiming[true], refinement.request == request {
            for index in seed.lines.indices {
                let id = seed.lines[index].id
                refinement.lines[id]?.apply(to: &seed.lines[index])
            }
        }
        seed.splitGeneratedVocals()
        return seed
    }

    func creatorSourceLyrics(for song: Song) async throws -> LyricDocument {
        let settings = preferences.values
        var lookup = request
        lookup.preferred = settings.preferredSources[song.uri]
        let eligible: Set<LyricSource> = [.spotify, .lyssna, .apple, .lrcred, .lrclib]
        var sources = lookup.sources.filter(eligible.contains)
        if lookup.preferred == nil, settings.syncPreference == .apple,
           let community = sources.firstIndex(of: .lyssna), let apple = sources.firstIndex(of: .apple), apple > community {
            sources.swapAt(community, apple)
        }
        var firstError: (any Error)?
        for source in sources {
            try Task.checkCancellation()
            let candidate: LyricDocument?
            if source == .spotify { candidate = native[song.uri] }
            else {
                guard !preview else { continue }
                do {
                    candidate = try await remote.fetch(source, for: song, uncurated: lookup.uncurated, modelTiming: lookup.modelTiming)
                } catch {
                    try Task.checkCancellation()
                    if firstError == nil { firstError = error }
                    continue
                }
            }
            if let seed = candidate?.creatorSeed {
                return seed.prepared(for: song.duration)
            }
        }
        if let firstError { throw firstError }
        throw LyricsServiceError.unavailable("No editable source lyrics were found for this track.")
    }

    func creatorSongwriters(for song: Song) async throws -> [String] {
        if displayedSong == song.uri, let document, document.source == .apple, !document.writers.isEmpty {
            return document.writers
        }
        guard !preview else { return [] }
        return try await remote.fetch(.apple, for: song)?.writers ?? []
    }

    func creatorSpotifyFields(for song: Song) async throws -> [TTMLMetadataField] {
        guard !preview, let id = song.spotifyID,
              let reply = try await service.lookup("/v1/tracks/spotify/\(id)"),
              let fields = try JSONSerialization.jsonObject(with: reply.data) as? [String: Any] else {
            return TTMLMetadataField.spotifyFields(for: song)
        }
        return TTMLMetadataField.spotifyFields(for: song, track: fields)
    }

    func lyricImportTrack(for code: String) async -> Song? {
        let rows = await playback.searchLyricTracks("isrc:\(code)")
        if let exact = rows.first(where: { $0.recordingCode == code }) { return exact }
        for var song in rows.prefix(4) where song.recordingCode == nil {
            guard !Task.isCancelled else { return nil }
            if (try? await remote.recordingCodes(for: song))?.contains(code) == true {
                song.isrc = code
                return song
            }
        }
        return nil
    }

    func beatSaberLyrics(for recording: BeatSaberRecording) async throws -> Data {
        struct Catalogue: Decodable { let tracks: [LocalRecordingMatch.Candidate]? }
        guard var song = recording.song else {
            throw LyricsServiceError.unavailable("Enter a Spotify track link or an ISRC.")
        }
        let settings = preferences.values
        let offset = settings.offset + (settings.songOffsets[song.uri] ?? 0)
        if song.spotifyID != nil, let current = identifiedSong, current.uri == song.uri,
           song.recordingCode == nil || song.recordingCode == current.recordingCode {
            song = current
            if let timed = timedLyrics(for: song.uri),
               let packet = LyricFiles.beatSaber(timed, song: song, playbackOffset: offset) { return packet }
        }
        var lookup = request
        lookup.preferred = song.spotifyID == nil ? nil : settings.preferredSources[song.uri]
        let sources = song.spotifyID == nil ? lookup.sources.filter { [.lyssna, .apple, .lrcred].contains($0) } : lookup.sources
        var firstError: (any Error)?
        var metadataChecked = false
        for source in sources {
            try Task.checkCancellation()
            let document: LyricDocument?
            switch source {
            case .local: document = library.document(for: song)
            case .spotify: document = native[song.uri]
            default:
                guard !preview else { continue }
                if !metadataChecked {
                    metadataChecked = true
                    if let id = song.spotifyID, song.title.isEmpty || song.recordingCode == nil,
                       let response = try? await service.lookup("/v1/tracks/resolve", query: [.init(name: "q", value: id)]),
                       let matches = try? response.decode(Catalogue.self).tracks {
                        let match = song.recordingCode.flatMap { code in
                            matches.first { ($0.isrcs ?? []).contains { $0.normalizedISRC == code } }
                        } ?? (song.recordingCode == nil && matches.count == 1 ? matches.first : nil)
                        if let match {
                            song.title = match.title ?? song.title
                            song.artist = match.artists?.joined(separator: ", ") ?? song.artist
                            song.album = match.album ?? song.album
                            if let length = match.durationMS, (1...604_800_000).contains(length) {
                                song.duration = length / 1_000
                            }
                            if song.recordingCode == nil {
                                let codes = Set((match.isrcs ?? []).compactMap(\.normalizedISRC))
                                if codes.count == 1 { song.isrc = codes.first }
                            }
                        }
                    }
                    try Task.checkCancellation()
                }
                do { document = try await remote.fetch(source, for: song, uncurated: lookup.uncurated, modelTiming: lookup.modelTiming) }
                catch {
                    try Task.checkCancellation()
                    if firstError == nil { firstError = error }
                    continue
                }
            }
            if let document, let packet = LyricFiles.beatSaber(document, song: song, playbackOffset: offset) { return packet }
        }
        if let firstError { throw firstError }
        throw LyricsServiceError.unavailable("No timed lyrics were found for this recording.")
    }

    func load(_ request: Request) async {
        guard isCurrent(request) else { return }
        if let activeLoad, activeLoad.request == request {
            await activeLoad.task.value
            return
        }
        cancelLoad()
        let id = UUID()
        // The stage and floating captions may await the same lookup. Closing
        // one view must not cancel the other view's lyrics.
        let task = Task { [weak self] in
            guard let self else { return }
            await self.resolve(request)
            if self.activeLoad?.id == id { self.activeLoad = nil }
        }
        activeLoad = Load(id: id, request: request, task: task)
        await task.value
    }

    private func resolve(_ request: Request) async {
        guard isCurrent(request) else { return }
        syncVersions = nil
        guard var song = request.song else {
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
        if let stageDraft, stageDraft.songURI == song.uri, stageDraft.showingDraft {
            install(stageDraft.document, song: song)
            return
        }
        if let temporary = library.temporaryDocument(for: song) {
            install(temporary, song: song)
            return
        }
        if request.preferred == nil, request.order == LyricSource.defaultOrder,
           !request.disabled.contains(.local), let saved = library.document(for: song) {
            install(saved, song: song)
            return
        }
        if document == nil { state = .loading }
        let sources = request.sources
        var reachedSource = false
        var failure: String?
        var relayedApple: LyricDocument?
        var fallback: LyricDocument?
        var fallbackRank = -1
        var provisional: Task<Void, Never>?
        defer { provisional?.cancel() }

        func showWhileLoading(_ candidate: LyricDocument, for song: Song) {
            guard document == nil, provisional == nil else { return }
            provisional = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(750))
                guard let self, self.isCurrent(request), self.document == nil else { return }
                self.install(candidate, song: song)
            }
        }

        var tryLocalMatch = !preview && request.autoMatchLocalRecordings &&
            song.recordingCode == nil && song.uri.hasPrefix("spotify:local:")
        for (index, source) in sources.enumerated() {
            guard isCurrent(request) else { return }
            if tryLocalMatch, [.lyssna, .spicy, .apple, .unison, .lrcred].contains(source) {
                tryLocalMatch = false
                song.isrc = await automaticLocalRecordingCode(for: song, request: request)
                guard isCurrent(request) else { return }
            }
            var candidate: LyricDocument?
            do {
                candidate = try await lyrics(from: source, for: song, request: request)
                guard isCurrent(request) else { return }
                reachedSource = true
            } catch {
                guard isCurrent(request) else { return }
                Self.sourceLog.notice("Provider \(source.rawValue, privacy: .public) failed. \(error.localizedDescription, privacy: .private)")
                failure = error.localizedDescription
            }
            if source == .apple, let relayedApple,
               candidate.map({ !$0.usable || $0.lookupTimingRank < relayedApple.lookupTimingRank }) ?? true {
                candidate = relayedApple
            }
            guard let result = candidate, result.usable else { continue }
            if source == .spicy, let rank = request.rank(of: result, in: sources), rank > index {
                relayedApple = result
                continue
            }
            let rank = result.lookupTimingRank
            if source == request.preferred || (source == .lyssna && result.instrumental) || rank == 3 {
                fallback = result
                break
            }
            guard rank > fallbackRank else { continue }
            fallback = result
            fallbackRank = rank
            if rank == 2 { showWhileLoading(result, for: song) }
        }
        guard isCurrent(request) else { return }
        if var selected = fallback {
            showWhileLoading(selected, for: song)
            // Prefer direct Apple word timing to Spicy's own word timing when
            // Apple is enabled and the user has not explicitly picked Spicy.
            if selected.source == .spicy, selected.upstreamSource == nil, selected.lookupTimingRank == 3,
               request.preferred != .spicy, let index = sources.firstIndex(of: .spicy),
               sources.dropFirst(index + 1).contains(.apple),
               let apple = try? await lyrics(from: .apple, for: song, request: request), apple.lookupTimingRank == 3 {
                selected = apple
            }
            let (result, versions) = await compareSyncVersions(for: selected, song: song, request: request)
            guard isCurrent(request) else { return }
            install(result, song: song)
            syncVersions = versions
            return
        }
        if preview, let fixture = fixtures[song.uri] {
            install(fixture, song: song)
            return
        }
        document = nil
        if let failure, !reachedSource { state = .failed(failure) }
        else { state = .unavailable }
    }

    func reload(clearSavedLookups: Bool = false) {
        if clearSavedLookups {
            cache.removeAll()
            localRecordingCache.removeAll()
        } else if let song = playback.song {
            library.reload(song)
            stageDraft = nil
            cache = cache.filter { $0.key.uri != song.uri }
            localRecordingCache.removeValue(forKey: song.uri)
        }
        invalidateLoad()
    }

    func localLyricsChanged() {
        stageDraft = nil
        invalidateLoad()
    }

    func previewDraft(_ document: LyricDocument, for song: Song) throws {
        guard document.usable else { throw LyricFileError.noLyrics }
        stageDraft = StageDraft(songURI: song.uri, document: document)
        refreshDraftPreview()
    }

    func showStageDraft(_ showingDraft: Bool) {
        guard let stageDraft, stageDraft.showingDraft != showingDraft else { return }
        self.stageDraft?.showingDraft = showingDraft
        refreshDraftPreview()
    }

    func dismissStageDraft() {
        guard let stageDraft else { return }
        self.stageDraft = nil
        if stageDraft.showingDraft { refreshDraftPreview() }
    }

    func toggleStageDraftReviewer() {
        guard stageDraft?.showingDraft == true else { return }
        stageDraft?.reviewer = !reviewingLyrics(preferences.values)
        preparedLyrics.removeAll()
    }

    private func refreshDraftPreview() {
        syncVersions = nil
        if let stageDraft, stageDraft.showingDraft, let song = playback.song, stageDraft.songURI == song.uri {
            install(stageDraft.document, song: song)
        } else {
            document = nil
            state = playback.song == nil ? .noSong : .loading
        }
        invalidateLoad()
    }

    func resetLyricSession() {
        cancelLoad()
        cache.removeAll()
        localRecordingCache.removeAll()
        native.removeAll()
        nativePayloads.removeAll()
        readings.removeAll()
        diagnostics.clear()
        stageDraft = nil
        document = nil
        winterSchedule = nil
        syncVersions = nil
        revision &+= 1
    }

    func recordVisiblePlay(generation: UUID) async {
        guard !preview, generation == playbackGeneration, reportedPlay != generation,
              preferences.values.reportLyssnaActivity, playback.playing, let document,
              let song = playback.song, displayedSong == song.uri else { return }
        let songID = document.attribution?.songID
        let appleID = document.appleTrackID
        guard songID != nil || appleID != nil else { return }
        reportedPlay = generation
        await service.recordPlay(songID: songID, appleID: appleID)
    }

    func performCacheAction(_ action: LyricCacheAction) {
        switch action {
        case .song:
            reload()
        case .reload:
            if let song = playback.song { library.reload(song) }
            invalidateLoad()
        case .all:
            reload(clearSavedLookups: true)
        }
    }

    func refreshCommunityLyrics(for song: Song) {
        cache = cache.filter { $0.key.uri != song.uri || $0.key.source != .lyssna }
        if playback.song?.uri == song.uri { invalidateLoad() }
    }

    func markInstrumental(_ song: Song) async throws -> LyssnaSubmission {
        guard !preview, song.spotifyID != nil, try await service.profile()?.canMarkInstrumental == true else {
            throw LyricsServiceError.unavailable("This account can’t mark Spotify tracks as instrumental.")
        }
        var identified = song
        if identified.recordingCode == nil { identified.isrc = try await remote.recordingCodes(for: song).first }
        let result = try await service.submit(LyricDocument(instrumental: true), for: identified)
        if result.approved { refreshCommunityLyrics(for: song) }
        return result
    }

    var alternateSync: LyricSource? {
        guard let syncVersions, syncVersions.songURI == playback.song?.uri, let document else { return nil }
        return syncVersions.alternate(to: document.source)?.source
    }

    func switchSyncVersion() {
        guard let song = playback.song, let syncVersions, syncVersions.songURI == song.uri,
              let document, let alternate = syncVersions.alternate(to: document.source) else { return }
        install(alternate, song: song)
    }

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
        let current = request
        let currentOrder = current.sources
        guard let song = current.song, song.uri == uri, !library.isTemporary(song),
              let nativeRank = currentOrder.firstIndex(of: .spotify) else { return }
        let shownRank = self.document.flatMap { current.rank(of: $0, in: currentOrder) } ?? Int.max
        let shownTiming = self.document?.lookupTimingRank ?? -1
        if activeLoad?.request == current || nativeRank <= shownRank || document.lookupTimingRank > shownTiming {
            invalidateLoad()
        }
    }

    func invalidateNativeLyrics(for uri: String) {
        guard let uri = uri.spotifyTrackURI else { return }
        let removed = native.removeValue(forKey: uri)
        nativePayloads.removeValue(forKey: uri)
        let current = request
        guard current.song?.uri == uri else { return }
        let visible = displayedSong == uri && document?.source == .spotify
        if visible {
            document = nil
            state = .loading
        }
        if visible || (removed != nil && current.sources.contains(.spotify) && activeLoad?.request == current) {
            invalidateLoad()
        }
    }

    func loadMotionCover(for song: Song) async {
        guard !preview, song.motionCover == nil, await service.configuration().allowAppleArtwork else { return }
        let storage = MotionArtworkCache.shared
        if let hit = await storage.cached(for: song) {
            guard !Task.isCancelled, playback.song == song, await service.configuration().allowAppleArtwork else { return }
            motionCover = hit
            return
        }
        guard let url = try? await remote.motionCover(for: song),
              !Task.isCancelled, playback.song == song else { return }
        let local = await storage.save(url, for: song)
        guard !Task.isCancelled, playback.song == song, await service.configuration().allowAppleArtwork else { return }
        motionCoverRemote = url
        motionCover = local ?? url
    }

    func prepareNextMotionCover(for song: Song) async {
        guard !preview, song.motionCover == nil, await service.configuration().allowAppleArtwork else { return }
        guard await MotionArtworkCache.shared.cached(for: song, touch: false) == nil else { return }
        _ = try? await remote.motionCover(for: song)
    }

    func deleteMotionArtwork(_ entry: MotionArtworkCache.Entry? = nil) async throws {
        if let entry { try await MotionArtworkCache.shared.remove(entry.id) }
        else { try await MotionArtworkCache.shared.clear() }
        if let motionCover, motionCover.isFileURL,
           entry == nil || motionCover.deletingPathExtension().lastPathComponent == entry?.id {
            self.motionCover = motionCoverRemote
        }
    }

    func loadWinterSchedule(for song: Song) async {
        guard !preview, let winter = try? await remote.winterSchedule(for: song), !Task.isCancelled,
              playback.song?.uri == song.uri else { return }
        winterSchedule = winter
    }

    func winterClassificationChanged(for song: Song) async {
        await remote.invalidateWinterSchedules()
        guard playback.song?.uri == song.uri else { return }
        winterSchedule = nil
        document?.winterSchedule = nil
        reload()
        if preferences.values.snowfall { await loadWinterSchedule(for: song) }
    }

    private func trackChanged(to song: Song?) {
        cancelLoad()
        playbackGeneration = UUID()
        stageDraft = nil
        library.trackChanged(to: song)
        displayedSong = song?.uri
        document = nil
        motionCover = song?.motionCover
        canvasFrame = nil
        motionCoverRemote = nil
        winterSchedule = nil
        state = song == nil ? .noSong : .loading
    }

    func heldCanvasFrame(for song: Song?) -> TimeInterval? {
        guard let song, let canvasFrame, canvasFrame.track == song.uri, canvasFrame.url == song.canvas else { return nil }
        return canvasFrame.seconds
    }

    func holdCanvasFrame(_ seconds: TimeInterval?, for song: Song) {
        guard let url = song.canvas, playback.song?.uri == song.uri, playback.song?.canvas == url else { return }
        canvasFrame = seconds.flatMap { $0.isFinite && $0 >= 0 ? (song.uri, url, $0) : nil }
    }

    private func isCurrent(_ request: Request) -> Bool {
        !Task.isCancelled && request == self.request
    }

    private func cancelLoad() {
        activeLoad?.task.cancel()
        activeLoad = nil
    }

    private func automaticLocalRecordingCode(for song: Song, request: Request) async -> String? {
        guard let identity = LocalRecordingMatch.Identity(song) else { return nil }
        if let entry = localRecordingCache[song.uri], entry.expires > Date(), entry.identity.matches(identity) {
            return entry.code
        }
        guard isCurrent(request) else { return nil }
        let match = try? await LocalRecordingMatch.find(song, input: "", service: service, playback: playback)
        guard isCurrent(request) else { return nil }
        if localRecordingCache[song.uri] == nil, localRecordingCache.count >= 96,
           let oldest = localRecordingCache.min(by: { $0.value.expires < $1.value.expires })?.key {
            localRecordingCache.removeValue(forKey: oldest)
        }
        let code = match?.code
        localRecordingCache[song.uri] = LocalRecordingEntry(identity: identity, code: code,
                                                            expires: Date().addingTimeInterval(code == nil ? 60 : 1_800))
        return code
    }

    private func invalidateLoad() {
        cancelLoad()
        revision &+= 1
    }

    private func lyrics(from source: LyricSource, for song: Song, request: Request) async throws -> LyricDocument? {
        switch source {
        case .local: return library.document(for: song)
        case .spotify: return native[song.uri]
        default:
            guard !preview else { return nil }
            let key = Lookup(source, song: song, request: request)
            let started = Date()
            if let hit = cache[key], hit.expires > Date() {
                recordLookup(source, status: hit.document == nil ? "Cached miss" : "Cache hit", started: started)
                return hit.document
            }
            let result: LyricDocument?
            do {
                result = try await remote.fetch(source, for: song, uncurated: key.uncurated, modelTiming: key.modelTiming)
            } catch {
                if isCurrent(request) { recordLookup(source, status: "Request failed", started: started) }
                throw error
            }
            guard isCurrent(request) else { return nil }
            recordLookup(source, status: result?.timingTitle ?? "No sync found", started: started)
            if cache[key] == nil, cache.count >= 128,
               let oldest = cache.min(by: { $0.value.expires < $1.value.expires })?.key {
                cache.removeValue(forKey: oldest)
            }
            cache[key] = Entry(document: result, expires: Date().addingTimeInterval(result == nil ? 40 : 240))
            return result
        }
    }

    func recordDiagnostic(_ category: String, _ status: String, started: Date = Date(), details: [String: String] = [:]) {
        guard preferences.values.collectLyricDiagnostics else { return }
        diagnostics.record(category: category, status: status, started: started, details: details)
    }

    private func recordLookup(_ source: LyricSource, status: String, started: Date) {
        if preferences.values.collectLyricDiagnostics {
            diagnostics.record(provider: source, status: status, started: started)
        }
    }

    private func install(_ result: LyricDocument, song: Song) {
        let prepared = withTranslations(result.prepared(for: song.duration), for: song.uri)
        if document != prepared { document = prepared }
        state = .ready
    }

    private func compareSyncVersions(for result: LyricDocument, song: Song,
                                     request: Request) async -> (LyricDocument, LyricSyncVersions?) {
        guard request.syncPreference != .off, !result.instrumental,
              request.sources.contains(.lyssna), request.sources.contains(.apple) else { return (result, nil) }
        let community: LyricDocument
        let apple: LyricDocument
        switch result.source {
        case .lyssna:
            guard result.attribution?.revisionID != nil,
                  let alternate = try? await lyrics(from: .apple, for: song, request: request) else { return (result, nil) }
            community = result
            apple = alternate
        case .apple:
            guard result.lookupTimingRank == 3,
                  let alternate = try? await lyrics(from: .lyssna, for: song, request: request) else { return (result, nil) }
            community = alternate
            apple = result
        default:
            return (result, nil)
        }
        guard isCurrent(request),
              community.attribution?.revisionID != nil, !community.instrumental,
              apple.lookupTimingRank == 3 else { return (result, nil) }
        let preferred = request.syncPreference == .apple ? apple : community
        let selected = request.preferred == nil && preferred.lookupTimingRank >= 2 ? preferred : result
        let versions = community.lookupTimingRank >= 2
            ? LyricSyncVersions(songURI: song.uri, community: community, apple: apple) : nil
        return (selected, versions)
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
                var start: TimeInterval?
                var end: TimeInterval?
                var words: String
                var translation: String?

                private enum CodingKeys: String, CodingKey { case startTimeMs, endTimeMs, words, translation }

                init(from decoder: any Decoder) throws {
                    guard let fields = try? decoder.container(keyedBy: CodingKeys.self) else {
                        words = ""
                        return
                    }
                    func timestamp(_ key: CodingKeys) -> TimeInterval? {
                        let milliseconds = (try? fields.decode(Double.self, forKey: key))
                            ?? (try? fields.decode(String.self, forKey: key)).flatMap(Double.init)
                        guard let milliseconds, milliseconds.isFinite, milliseconds >= 0 else { return nil }
                        return milliseconds / 1_000
                    }
                    start = timestamp(.startTimeMs)
                    end = timestamp(.endTimeMs)
                    words = (try? fields.decode(String.self, forKey: .words)) ?? ""
                    translation = try? fields.decode(String.self, forKey: .translation)
                }
            }

            struct Alternative: Decodable {
                var language: String?
                var lines: [String]

                private enum CodingKeys: String, CodingKey { case language, lines }

                init(from decoder: any Decoder) throws {
                    let fields = try? decoder.container(keyedBy: CodingKeys.self)
                    language = try? fields?.decode(String.self, forKey: .language)
                    lines = (try? fields?.decode([String].self, forKey: .lines)) ?? []
                }
            }

            var syncType: String?
            var lines: [Line]?
            var providerDisplayName: String?
            var isInstrumental: Bool?
            var alternatives: [Alternative]?

            private enum CodingKeys: String, CodingKey { case syncType, lines, providerDisplayName, isInstrumental, alternatives }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                syncType = try? fields.decode(String.self, forKey: .syncType)
                lines = try? fields.decode([Line].self, forKey: .lines)
                providerDisplayName = try? fields.decode(String.self, forKey: .providerDisplayName)
                isInstrumental = try? fields.decode(Bool.self, forKey: .isInstrumental)
                alternatives = try? fields.decode([Alternative].self, forKey: .alternatives)
            }
        }
        struct Envelope: Decodable { var lyrics: Payload }
        guard data.count <= 4_194_304 else { return nil }
        let decoder = JSONDecoder()
        guard let lyrics = (try? decoder.decode(Envelope.self, from: data))?.lyrics
            ?? (try? decoder.decode(Payload.self, from: data)) else { return nil }
        let original = lyrics.lines ?? []
        let aligned = (lyrics.alternatives ?? []).filter { $0.lines.count == original.count }
        func languageCode(_ identifier: String?) -> String? {
            identifier?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
        }
        let preferred = Locale.preferredLanguages.lazy.compactMap { language in
            aligned.first { languageCode($0.language) == languageCode(language) }
        }.first ?? aligned.first
        let timed = lyrics.syncType == "LINE_SYNCED"
        let lines = original.prefix(2_000).enumerated().compactMap { index, entry -> LyricLine? in
            let words = entry.words.stripped
            if words.isEmpty, !timed { return LyricLine(text: "") }
            guard words.contains(where: { !$0.isWhitespace && !"♪♫♬".contains($0) }),
                  !timed || entry.start != nil else { return nil }
            let translated = entry.translation?.stripped ?? ""
            return LyricLine(text: words, start: timed ? entry.start ?? 0 : 0,
                             end: timed ? entry.end ?? 0 : 0,
                             translation: translated.isEmpty ? preferred?.lines[index].stripped ?? "" : translated)
        }
        let document = LyricDocument(lines: lines, timing: timed ? .line : .text,
                                     source: .spotify, instrumental: lyrics.isInstrumental == true,
                                     credit: lyrics.providerDisplayName)
        return timed ? document : document.prepared(for: 0)
    }
}

extension LyricDocument {
    fileprivate mutating func splitGeneratedVocals() {
        lines = BracketVocals.split(lines, preserveStandalone: false, joinsAcrossLines: true)
        lines = BracketVocals.placeLinkedVocals(lines)
    }

    var creatorSeed: Self? {
        guard [.local, .spotify, .lyssna, .apple, .lrcred, .lrclib].contains(source), usable else { return nil }
        var seed = self
        if let offset = seed.providerLinkOffset {
            seed.offset -= offset
            seed.providerLinkOffset = nil
        }
        return seed
    }
}
