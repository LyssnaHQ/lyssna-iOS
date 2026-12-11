import SwiftUI
import UniformTypeIdentifiers

struct CreatorScreen: View {
    let session: LyssnaSession
    var review: ReviewEdit? = nil

    struct ReviewEdit {
        let song: Song
        let document: LyricDocument
        let submitted: LyricDocument
        let save: (LyricDocument) -> Void
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var audio = EditorAudio()
    @AppStorage("Lyssna.creator.repeatSong") private var repeatSong = true
    @State private var repeatEditorVisible = false
    private var capture: CreatorCapture { session.creatorCapture }
    @State private var takes = [CreatorTake]()
    @State private var recordingCoverage: CreatorRecordingCoverage?
    @State private var replayTask: Task<Void, Never>?
    @State private var activeTake: CreatorTake?
    @State private var removingTake: CreatorTake?
    @State private var loadingAudio = false
    @State private var document = LyricDocument()
    @State private var timingLanes = CreatorTimingLanes()
    @State private var song: Song?
    @State private var selected: UUID?
    @State private var selectingLines = false
    @State private var pickedLines: Set<UUID> = []
    @State private var batchTiming: BatchTiming?
    @State private var showLineMove = false
    @State private var sectionEditorLine: LyricLine?
    @State private var moveSectionHeading: UUID?
    @State private var moveEntireSection: UUID?
    @State private var shiftMilliseconds = 0
    @State private var selectedWord: Int?
    @State private var wordText = ""
    @AppStorage("Lyssna.creator.romanizationMode") private var romanizationMode = LyricLanguageMode.off
    @State private var visibleReadings = [UUID: CreatorRomanization]()
    @State private var writingReadings: Task<Void, Never>?
    @State private var resettingSource: Task<Void, Never>?
    @AppStorage("Lyssna.creator.rememberedSplits") private var rememberedSplits = Data()
    @State private var suggestingSplits = false
    @State private var resetWordsLine: UUID?
    @State private var editingPiece: CreatorPieceEditor.Target?
    @State private var editingReading: CreatorPieceEditor.Target?
    @State private var movingWord: CreatorWordMove.Request?
    @State private var selectingPieces = false
    @State private var pickedPieces = Set<CreatorTimingLanes.Selection>()
    @State private var useLocalAudio = false
    @AppStorage("Lyssna.creator.savedAudioGain") private var savedAudioGain = 0.0
    @State private var audioSeekRevision = 0
    @State private var spectrogram = false
    @State private var showSpectrumSettings = false
    private var spectrumPreferences = CreatorSpectrumPreferences()
    @AppStorage("Lyssna.creator.autoDetectBPM") private var autoDetectBPM = true
    @State private var savedEditorBeat: CreatorBeat?
    @State private var detectedEditorBeat: CreatorBeat?
    @State private var beatEdited = false
    @State private var beatDivision = 1
    @State private var timingMode = CreatorTimingMode.off
    @State private var timingAssistance = CreatorTimingAssistance()
    @AppStorage("Lyssna.creator.predictAfterPause") private var predictAfterPause = false
    @AppStorage("Lyssna.creator.replayOnDoubleTap") private var replayOnDoubleTap = true
    @State private var manualTimingPiece: CreatorTimingLanes.Selection?
    @State private var metronomeEnabled = false
    @State private var metronome = CreatorMetronome()
    @AppStorage("Lyssna.creator.tapOffsetMs") private var tapOffset = 0
    @AppStorage("Lyssna.creator.shortcuts") private var shortcutData = Data()
    @State private var calibratingTapOffset = false
    @State private var showShortcuts = false
    @FocusState private var keyboardTiming: Bool
    @State private var keyboardClockOwner = UUID()
    @State private var heldTimingKeys = Set<CreatorShortcut>()
    @State private var warnedMissingTimingPress = false
    @State private var scrub: Double?
    @State private var showTextEditor = false
    @State private var pastedLyrics = ""
    @State private var showActions = false
    @AppStorage("Lyssna.creator.tourSeen") private var tourSeen = false
    @State private var showTour = false
    @State private var tourAction: CreatorTour.Action?
    @State private var showPreview = false
    @State private var previewOriginal: LyricDocument?
    @State private var showingPreviewOriginal = false
    @State private var showSaves = false
    @State private var reviewer = false
    @State private var showImport = false
    @State private var importAudio = false
    @State private var showExport = false
    @State private var export: LyssnaFile?
    @State private var exportFormat: TimedLyricFormat?
    @State private var showingExportFormats = false
    @State private var showingMetadata = false
    @State private var songwriterDefaults = [String]()
    @State private var spotifyMetadata = [TTMLMetadataField]()
    @State private var allowsCatalogWriters = true
    @State private var showingDraftSplits = false
    @AppStorage("Lyssna.creator.showIngSplitFixes") private var showIngSplitFixes = false
    @State private var showingGenius = false
    @State private var geniusTask: Task<Void, Never>?
    @State private var geniusSource: GeniusSource?
    @State private var geniusProposal: GeniusProposal?
    @State private var selectedGeniusRows = Set<Int>()
    @State private var selectedGeniusAdditions = Set<UUID>()
    @State private var geniusImport: [LyricLine]?
    @State private var spectrogramExport: CreatorSpectrogramExport.Request?
    @State private var recordingExport: CreatorRecordingExport.Request?
    @State private var notice: String?
    @State private var uploadNotice: SubmissionNotice?
    @State private var showSubmit = false
    @State private var submissionDelegation: LyssnaDelegation?
    @State private var submitting = false
    @StateObject private var firstUpload = FirstUploadNotice()
    @State private var dirty = false
    @State private var undoEdits = [EditSnapshot]()
    @State private var redoEdits = [EditSnapshot]()
    @State private var typing: TypingEdit?
    @FocusState private var focusedTime: TimeField?

    private static let minimumSpan: TimeInterval = 0.001
    private static let historyLimit = 24

    private struct ReadingRequest: Equatable, Sendable {
        let lines: [LyricLine]
        let asWritten: Bool
    }

    private var readingRequest: ReadingRequest {
        ReadingRequest(lines: romanizationMode == .off ? [] : document.lines,
                       asWritten: session.preferences.values.romajiAsWritten)
    }

    private func updateReadings(_ request: ReadingRequest) async {
        guard !request.lines.isEmpty else { visibleReadings = [:]; return }
        let worker = Task.detached(priority: .userInitiated) {
            let engine = LyricRomanizer.read(request.lines, asWritten: request.asWritten)
            var cache = [String: String]()
            var readings = [UUID: CreatorRomanization]()
            for (index, line) in request.lines.enumerated() {
                if Task.isCancelled { break }
                readings[line.id] = CreatorRomanization.read(.init(line), engineReading: engine?[index], cached: &cache)
            }
            return readings
        }
        let readings = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled { visibleReadings = readings }
    }

    private struct GeniusSource {
        let song: Song
        let text: String
    }

    private struct GeniusProposal: Identifiable {
        let id = UUID()
        let songURI: String
        let mode: CreatorGenius
        let original: [LyricLine]
        let updated: [LyricLine]
        let missing: [CreatorGenius.MissingLine]
        let backingLines: [Int: [LyricLine]]
    }

    private struct EditSnapshot {
        let document: LyricDocument
        let line: UUID?
        let word: Int?
    }

    private struct CoverageRequest: Equatable {
        let takes: [CreatorTake]
        let duration: TimeInterval
    }

    private var coverageRequest: CoverageRequest {
        CoverageRequest(takes: takes, duration: song?.duration ?? 0)
    }

    private var documentWithSongwriters: LyricDocument {
        guard allowsCatalogWriters, document.writers.isEmpty, !songwriterDefaults.isEmpty else { return document }
        var result = document
        result.writers = songwriterDefaults
        return result
    }

    private func loadSongwriters(for song: Song) async {
        guard review == nil else { return }
        let names = (try? await session.creatorSongwriters(for: song)) ?? []
        guard !Task.isCancelled, self.song?.uri == song.uri else { return }
        var seen = Set<String>()
        let unique = names.map(\.stripped).filter { !$0.isEmpty && seen.insert($0).inserted }
        songwriterDefaults = Array(unique.prefix(128))
    }

    private func loadSpotifyMetadata(for song: Song) async {
        guard review == nil, song.spotifyID != nil else { return }
        guard let fields = try? await session.creatorSpotifyFields(for: song),
              !Task.isCancelled, self.song?.uri == song.uri else { return }
        spotifyMetadata = fields
    }

    private struct TempoSource: Equatable, Sendable {
        let url: URL
        let offset: TimeInterval
    }

    private struct TempoRequest: Equatable {
        let songURI: String
        let sources: [TempoSource]
    }

    private var editorBeat: CreatorBeat? {
        savedEditorBeat ?? (autoDetectBPM && !beatEdited ? detectedEditorBeat : nil)
    }

    private var tempoRequest: TempoRequest? {
        guard let song, autoDetectBPM, !beatEdited, savedEditorBeat == nil, !loadingAudio,
              scenePhase == .active else { return nil }
        var sources = [TempoSource]()
        if let url = audio.sourceURL, audio.duration >= CreatorTempoAnalysis.minimumDuration {
            sources.append(TempoSource(url: url, offset: activeTake?.offset ?? 0))
        }
        let recordings = recordingCoverage?.sections ?? []
        let longest = recordings.filter {
            takes.contains($0.take) && $0.take != activeTake &&
                $0.range.upperBound - $0.range.lowerBound >= CreatorTempoAnalysis.minimumDuration
        }.sorted {
            $0.range.upperBound - $0.range.lowerBound > $1.range.upperBound - $1.range.lowerBound
        }
        sources += longest.prefix(3).map { TempoSource(url: $0.take.url, offset: $0.take.offset) }
        return sources.isEmpty ? nil : TempoRequest(songURI: song.uri, sources: sources)
    }

    private func detectTempo(_ request: TempoRequest) async {
        let worker = Task.detached(priority: .utility) { () -> CreatorBeat? in
            for source in request.sources {
                guard !Task.isCancelled else { return nil }
                if var beat = (try? CreatorTempoAnalysis.read(source.url))?.first?.beat {
                    beat.anchor += source.offset
                    return beat
                }
            }
            return nil
        }
        let beat = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, tempoRequest == request else { return }
        detectedEditorBeat = beat
    }

    private func setEditorBeat(_ beat: CreatorBeat?) {
        guard let song else { return }
        beatEdited = beat == nil
        savedEditorBeat = beat
        detectedEditorBeat = nil
        do { try session.library.saveCreatorBeat(beat, for: song) }
        catch { notice = error.localizedDescription }
    }

    private struct TypingEdit {
        let line: UUID
        let field: AnyKeyPath
        let time: TimeInterval
    }

    private enum TimeField: Hashable {
        case lineStart, lineEnd, wordStart, wordEnd, readingStart(Int), readingEnd(Int)
    }

    private enum Boundary: Equatable {
        case start, end
    }

    private enum BatchTiming: String, Identifiable {
        case shift, clear, delete
        var id: Self { self }
    }

    private var matchesHost: Bool { song?.uri == session.playback.song?.uri && song != nil }
    private var repeatTarget: String? {
        repeatEditorVisible && repeatSong && !useLocalAudio && !capture.isActive && !session.preview ? song?.uri : nil
    }
    private var live: Bool { useLocalAudio ? audio.playing : matchesHost && session.playback.playing }
    private var audioOffset: TimeInterval { useLocalAudio ? activeTake?.offset ?? 0 : 0 }
    private var transportDuration: TimeInterval { useLocalAudio ? audio.duration : duration }
    private var duration: Double {
        if useLocalAudio, activeTake == nil { return max(0, audio.duration) }
        return max(audioOffset + (useLocalAudio ? audio.duration : 0), song?.duration ?? 0)
    }
    private var elapsed: Double {
        if useLocalAudio {
            _ = audioSeekRevision
            return audioOffset + audio.elapsed
        }
        return matchesHost ? session.playback.elapsed : 0
    }
    private var canControl: Bool { !capture.isActive && (useLocalAudio ? audio.loaded : matchesHost) }
    private var canMark: Bool {
        canControl || (capture.phase == .recording && matchesHost && session.playback.playing)
    }
    private var canSeek: Bool { !capture.isActive && (useLocalAudio ? audio.loaded : matchesHost && session.playback.seekAction != nil) }
    private var hasLiveRecording: Bool {
        guard matchesHost, !useLocalAudio else { return false }
        return capture.phase == .recording || (session.autoCapture.phase == .listening
            && session.autoCapture.recordingSong?.uri == song?.uri)
    }

    private func liveRecordingFrames() -> [CreatorLiveSpectrum.Frame] {
        if capture.phase == .recording { return capture.liveFrames() }
        return song.map { session.autoCapture.liveFrames(for: $0.uri) } ?? []
    }

    private struct TimingInput {
        let source: String
        let uptime: TimeInterval
        let handlerDelay: TimeInterval
        let playhead: TimeInterval
        let position: TimeInterval
    }

    private var timingPlaybackRate: Double {
        live ? (useLocalAudio ? Double(audio.playbackRate) : session.playback.rate) : 0
    }

    private func correctedTimingPosition(_ position: TimeInterval, rate: Double) -> TimeInterval {
        let correction = Double(min(2_000, max(-2_000, tapOffset))) / 1_000
        return max(0, position + correction * rate)
    }

    private func timingInput(source: String, at uptime: TimeInterval? = nil) -> TimingInput {
        let now = ProcessInfo.processInfo.systemUptime
        let sample: (time: TimeInterval, rate: Double)
        if let uptime, useLocalAudio {
            let local = audio.timingPosition(at: uptime)
            sample = (audioOffset + local.time, local.rate)
        } else if let uptime, matchesHost {
            sample = (session.playback.timingPosition(at: uptime), session.playback.rate)
        } else {
            sample = (elapsed, timingPlaybackRate)
        }
        return TimingInput(source: source, uptime: uptime ?? now, handlerDelay: uptime.map { max(0, now - $0) } ?? 0,
                           playhead: sample.time, position: correctedTimingPosition(sample.time, rate: sample.rate))
    }

    private func markedLyricTime(_ boundary: Boundary, assisted: Bool = true, position input: TimeInterval? = nil) -> TimeInterval {
        let position = input ?? timingInput(source: "touch").position
        guard assisted else { return max(0, position - document.offset) }
        switch timingMode {
        case .beat:
            let limit = duration > 0 ? duration : 604_800
            let snapped = editorBeat?.snapped(position, dividing: beatDivision, duration: limit) ?? position
            return max(0, snapped - document.offset)
        case .spectrum where useLocalAudio:
            let corrected = audio.assistedTime(position - audioOffset, ending: boundary == .end, settings: timingAssistance)
            return max(0, (corrected.map { $0 + audioOffset } ?? position) - document.offset)
        case .spectrum where hasLiveRecording:
            let corrected = CreatorCapture.assistedTime(position, ending: boundary == .end, settings: timingAssistance,
                                                       frames: liveRecordingFrames())
            return max(0, (corrected ?? position) - document.offset)
        default:
            return max(0, position - document.offset)
        }
    }
    private var timingLimit: TimeInterval { duration > 0 ? min(604_800, max(0, duration - document.offset)) : 604_800 }
    private var selectedIndex: Int? { document.lines.firstIndex { $0.id == selected } }

    private var editorContent: some View {
        NavigationStack {
            GeometryReader { bounds in
                if let song {
                    if bounds.size.width >= 720 && !typeSize.isAccessibilitySize {
                        wideWorkspace(song, width: bounds.size.width)
                    } else {
                        compactWorkspace(song)
                    }
                } else {
                    LyssnaMessage("Play a song", icon: "music.note", detail: "Creator uses the current track to start a lyric draft.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .lyssnaPage(review == nil ? "TTML Creator" : "Edit Submission", close: {
                if saveDraft(checkpoint: true) { dismiss() }
            }) {
                if let review {
                    Button("Save edit") {
                        guard let output = outputDocument() else { return }
                        review.save(output)
                        dismiss()
                    }
                    .disabled(!document.usable || document.timing == .text)
                }
                LyricControl(icon: "ellipsis", label: "Creator actions") { showActions = true }
            }
            .accessibilityHidden(showActions)
            .overlay(alignment: .topTrailing) {
                if showActions {
                    LyssnaPanelBackdrop { showActions = false }
                    GeometryReader { geometry in
                        actions(maxHeight: max(74, geometry.size.height - 127))
                            .frame(width: min(310, geometry.size.width - 36))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 18)
                            .padding(.top, 53)
                    }
                }
            }
            .background {
                Group {
                    Button("Undo edit") { undoEdit() }
                        .disabled(undoEdits.isEmpty)
                        .keyboardShortcut("z", modifiers: .command)
                    Button("Redo edit") { redoEdit() }
                        .disabled(redoEdits.isEmpty)
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                    Button("Save draft version") {
                        dirty = true
                        saveDraft(checkpoint: true)
                    }
                        .disabled(song == nil || document.lines.isEmpty)
                        .keyboardShortcut("s", modifiers: .command)
                }
                .opacity(0)
                .accessibilityHidden(true)
            }
            .modifier(CreatorEmDashShortcut())
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedTime != nil {
                        Spacer()
                        Button("Done") { focusedTime = nil }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { repeatEditorVisible = true }
        .modifier(CreatorRepeatRequest(session: session, song: repeatTarget))
        .onChange(of: repeatSong, initial: true) { _, enabled in audio.repeats = enabled }
        .onAppear {
            session.autoCapture.setEditorActive(true)
            if useLocalAudio { session.autoCapture.setEditorLocalAudio(true) }
        }
        .onChange(of: useLocalAudio) { _, local in session.autoCapture.setEditorLocalAudio(local) }
        .onChange(of: session.autoCapture.savedRevision) { _, _ in
            if let song { takes = CreatorTake.takes(for: song) }
        }
        .task(id: session.playback.song?.uri) { start() }
        .onChange(of: session.document) { refreshCreatorSource() }
        .task(id: song?.uri) {
            if let song { await loadSongwriters(for: song) }
        }
        .task(id: song?.uri) {
            if let song { await loadSpotifyMetadata(for: song) }
        }
        .task(id: coverageRequest) { [request = coverageRequest] in
            recordingCoverage = nil
            guard !request.takes.isEmpty else { return }
            let scan = Task.detached(priority: .utility) {
                CreatorRecordingCoverage(takes: request.takes, duration: request.duration)
            }
            let result = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            if !Task.isCancelled { recordingCoverage = result }
        }
        .task(id: document.lines) {
            let lines = document.lines
            let work = Task.detached(priority: .userInitiated) { CreatorTimingLanes(lines: lines) }
            let lanes = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            if !Task.isCancelled { timingLanes = lanes }
        }
    }

    var body: some View {
        editorContent
        .onChange(of: useLocalAudio) { _, enabled in
            if !enabled { audio.pause() }
        }
        .onChange(of: savedAudioGain, initial: true) { _, gain in audio.savedGain = gain }
        .task(id: tempoRequest) { [request = tempoRequest] in
            if let request { await detectTempo(request) }
        }
        .task(id: MetronomePlan(beat: editorBeat, enabled: metronomeEnabled && live && !capture.isActive && scenePhase == .active,
                                source: audio.sourceVersion &+ audioSeekRevision)) {
            guard let editorBeat, metronomeEnabled, live, !capture.isActive else { return }
            metronome.stop()
            defer { metronome.stop() }
            while !Task.isCancelled && scenePhase == .active {
                let delay = metronome.update(position: elapsed, beat: editorBeat,
                                             rate: useLocalAudio ? Double(audio.playbackRate) : session.playback.rate)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
        .onChange(of: capture.failure) { _, failure in
            if let failure { finishCapture(play: false); notice = failure }
        }
        .onChange(of: matchesHost) { _, matches in
            if !matches { finishCapture(play: false) }
        }
        .onChange(of: session.playback.playing) { _, playing in
            if !playing { finishCapture(play: false) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { finishCapture(play: false) }
        }
        .task(id: capture.phase) {
            while capture.phase == .recording, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled, !capture.follows(session.playback.elapsed) {
                    finishCapture(play: false)
                    break
                }
            }
        }
        .onDisappear {
            repeatEditorVisible = false
            saveDraft(checkpoint: true)
            replayTask?.cancel()
            geniusTask?.cancel()
            writingReadings?.cancel()
            resettingSource?.cancel()
            audio.close()
            if useLocalAudio { session.autoCapture.setEditorLocalAudio(false) }
            session.autoCapture.setEditorActive(false)
            if capture.isActive { Task { await capture.cancel() } }
        }
        .task(id: document) {
            guard dirty else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { saveDraft() }
        }
        .task(id: readingRequest) { [rows = readingRequest] in await updateReadings(rows) }
        .fileImporter(isPresented: $showImport, allowedContentTypes: importAudio ? [.audio] : lyricTypes) { result in
            Task { await readFile(result) }
        }
        .fileExporter(isPresented: $showExport, document: export, contentType: exportFormat?.contentType ?? .xml,
                      defaultFilename: exportFilename) { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .confirmationDialog("Export timed lyrics", isPresented: $showingExportFormats, titleVisibility: .visible) {
            Button("TTML") { exportLyrics() }
            if document.timing != .text, !document.instrumental {
                Button("LRC") { exportLyrics(as: .lrc) }
                if document.lines.contains(where: { $0.words.contains(where: \.hasTiming) }) {
                    ForEach(TimedLyricFormat.allCases.filter { $0 != .lrc }) { format in
                        Button(format.title) { exportLyrics(as: format) }
                    }
                }
            }
        }
        .confirmationDialog("Split draft lyrics", isPresented: $showingDraftSplits, titleVisibility: .visible) {
            Button("Split all English syllables") { splitDraft() }
            Button("Split Japanese by symbol") { splitDraft(japanese: true) }
            if showIngSplitFixes {
                Button("Fix “ing” splits") { fixIngSplits() }
            }
        }
        .modifier(CreatorSpectrogramExport(request: $spectrogramExport))
        .modifier(CreatorRecordingExport(session: session, request: $recordingExport))
        .confirmationDialog("Genius", isPresented: $showingGenius, titleVisibility: .visible) {
            ForEach(CreatorGenius.allCases) { mode in
                if mode == .lyrics || !document.lines.isEmpty {
                    Button(mode.title) { loadGenius(mode) }
                }
            }
            if let song {
                Button("Open Genius in browser") { openURL(CreatorGenius.url(for: song, open: true)) }
            }
        }
        .sheet(isPresented: $showTextEditor, onDismiss: { geniusImport = nil }) { pasteSheet }
        .sheet(item: $geniusProposal) { proposal in geniusReview(proposal) }
        .sheet(isPresented: $showPreview) { previewSheet }
        .sheet(isPresented: $showingMetadata) {
            CreatorMetadataEditor(baseline: documentWithSongwriters, song: song, spotifyFields: spotifyMetadata,
                                  canIncludeSpotifyFields: review == nil && song?.spotifyID != nil) { metadata, writersEdited in
                if writersEdited { allowsCatalogWriters = !metadata.writers.isEmpty }
                var updated = document
                updated.title = metadata.title
                updated.artist = metadata.artist
                updated.album = metadata.album
                updated.writers = metadata.writers
                updated.contributors = metadata.contributors
                updated.ttmlMetadata = metadata.ttmlMetadata
                updated.includeSpotifyMetadata = metadata.includeSpotifyMetadata
                replace(with: updated)
            }
        }
        .sheet(isPresented: $showSaves) { savesSheet }
        .sheet(item: $batchTiming) { operation in batchTimingSheet(operation) }
        .sheet(isPresented: $showLineMove) {
            lineMoveSheet
        }
        .sheet(item: $sectionEditorLine) { line in
            CreatorSectionEditor(initialLabel: line.section) { label in
                guard let index = document.lines.firstIndex(where: { $0.id == line.id }) else { return }
                var lines = document.lines
                if label == nil, CreatorLineMove.isHeadingOnly(lines[index]) { lines.remove(at: index) }
                else { lines[index].section = label }
                applyLineEdits(lines)
            }
        }
        .sheet(isPresented: $showShortcuts) { CreatorShortcutSettings(stored: $shortcutData) }
        .sheet(isPresented: $showTour, onDismiss: finishTourAction) {
            CreatorTour(keyBindings: shortcutData) { action in
                tourAction = action
                showTour = false
            }
        }
        .sheet(isPresented: $showSpectrumSettings) { CreatorSpectrumSettings() }
        .sheet(item: $editingPiece) { target in
            CreatorPieceEditor(target: target) { replacePiece(target, with: $0, allMatches: $1) }
        }
        .sheet(item: $editingReading) { target in
            CreatorPieceEditor(target: target, reading: true) { splitReading(target, pieces: $0, allMatches: $1) }
        }
        .sheet(item: $movingWord) { request in
            CreatorWordMoveScreen(lines: document.lines, request: request) { target, before in
                moveTimedPieces(request, to: target, before: before)
            }
        }
        .sheet(isPresented: $calibratingTapOffset) {
            CreatorTapCalibration(offset: $tapOffset, trace: calibrationTrace) {
                metronome.stop()
                if useLocalAudio { audio.pause(); return true }
                if matchesHost, session.playback.playing { return session.playback.command(.toggle) }
                return true
            }
        }
        .lyssnaPrompt(prompt, dismiss: dismissPrompt)
        .modifier(SubmissionNoticeModifier(notice: $uploadNotice))
        .firstUploadNotice(firstUpload, presented: $firstUpload.presented)
        .environment(\.lyssnaInterfaceFont, session.preferences.values.effectiveInterfaceFont)
    }

    private var prompt: LyssnaPrompt? {
        if let removingTake {
            return LyssnaPrompt(title: "Delete saved recording?", message: "Recording from \(clockText(removingTake.offset)).",
                                button: "Delete", cancel: "Cancel", destructive: true) { removeTake(removingTake) }
        }
        if let id = resetWordsLine, let line = document.lines.first(where: { $0.id == id }) {
            let message = line.text.stripped.isEmpty ? nil : line.text
            return LyssnaPrompt(title: "Reset every piece in this line?", message: message, button: "Reset word timing",
                                cancel: "Cancel", destructive: true) { clearWordTimes(id) }
        }
        if showSubmit {
            let delegation = submissionDelegation
            let cover = LocalArtwork.shared.image(for: song).map { _ in
                LyssnaPrompt.Alternative(title: "Submit with cover") { send(as: delegation, includeCover: true) }
            }
            let title = delegation.map { "Submit lyrics as \($0.account.username)?" } ?? "Submit lyrics to Lyssna?"
            return LyssnaPrompt(title: title,
                                message: "This uploads the timed lyrics and Spotify song metadata to Lyssna for publication or review.",
                                button: "Submit to Lyssna", cancel: "Cancel", alternative: cover) { send(as: delegation) }
        }
        return notice.map { LyssnaPrompt(title: "TTML Creator", message: $0) }
    }

    private func dismissPrompt() {
        if removingTake != nil { removingTake = nil }
        else if resetWordsLine != nil { resetWordsLine = nil }
        else if showSubmit { showSubmit = false; submissionDelegation = nil }
        else { notice = nil }
    }

    private func trackHeader(_ song: Song) -> some View {
        let font = session.preferences.values.effectiveInterfaceFont
        return HStack(spacing: 12) {
            CoverArt(song: song, radius: 5).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).font(font.styled(.headline, size: 18, weight: .bold)).lineLimit(2)
                if !song.byline.isEmpty {
                    Text(song.byline).font(font.styled(.caption, size: 13))
                        .foregroundStyle(LyssnaSurface.muted).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func compactWorkspace(_ song: Song) -> some View {
        LyssnaList {
            LyssnaSection {
                trackHeader(song)
                playbackSourceNotice
                audioOptions
                tempoControls
                keyboardControls
                playbackTimeline
            }
            LyssnaSection("Start from") { inputActions }
            lineList
            selectedLineEditor(wide: false)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func wideWorkspace(_ song: Song, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    trackHeader(song)
                    playbackTimeline
                }
                .padding(16)

                LyssnaList {
                    LyssnaSection {
                        playbackSourceNotice
                        DisclosureGroup {
                            audioOptions
                        } label: { Label("Audio source", systemImage: "waveform") }
                        tempoControls
                        keyboardControls
                        DisclosureGroup { inputActions } label: { Label("Start from", systemImage: "doc.badge.plus") }
                    }
                    lineList
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .frame(width: min(390, max(265, width * 0.36)))
            .background(LyssnaColor.panel)

            Rectangle().fill(LyssnaSurface.rule).frame(width: 1).accessibilityHidden(true)

            if selectedIndex != nil {
                LyssnaList { selectedLineEditor(wide: true) }
                    .scrollDismissesKeyboard(.interactively)
            } else {
                LyssnaMessage("Select a line", icon: "text.alignleft",
                              detail: "Start from current lyrics, import a file, paste text, or add a line.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LyssnaColor.panel)
            }
        }
    }

    @ViewBuilder private func selectedLineEditor(wide: Bool) -> some View {
        if let index = selectedIndex {
            let line = document.lines[index]
            lineTiming(line, index: index, showDetails: !wide)
            wordTiming(line)
            if wide {
                LyssnaSection("Vocal details") { lineDetails(line) }
            }
            reading(line)
        }
    }

    @ViewBuilder private var playbackSourceNotice: some View {
        if !matchesHost && !useLocalAudio {
            Text("Return to this song or open a local audio file to keep timing.").foregroundStyle(.secondary)
            if let song, song.link != nil {
                Button("Play in Spotify", systemImage: "play") {
                    if session.playback.playTrack?(song.uri) != true { notice = "Spotify couldn’t play \(song.title)." }
                }
                .disabled(session.playback.playTrack == nil || capture.isActive)
            }
        }
    }

    @ViewBuilder private var inputActions: some View {
        if !tourSeen {
            Button("Take the Creator tour", systemImage: "questionmark.circle") { openTour() }
        }
        Button("Current lyrics", systemImage: "text.quote") {
            if let song, let current = session.currentCreatorLyrics(for: song, estimateWords: session.preferences.values.estimateWords) {
                replace(with: current)
            }
        }
        .disabled(review != nil || !matchesHost || session.document?.creatorSeed == nil)
        Button(review == nil ? "Reset to source lyrics" : "Reset to submitted lyrics", systemImage: "arrow.counterclockwise") {
            resetToSource()
        }
        .disabled(resettingSource != nil || capture.isActive || submitting)
        if resettingSource != nil { ProgressView("Finding source lyrics") }
        Button("Import lyrics", systemImage: "doc.badge.plus") { importAudio = false; showImport = true }
        Button("Paste text", systemImage: "clipboard") {
            pastedLyrics = CreatorLyricText.format(document.lines)
            showTextEditor = true
        }
    }

    private var lineList: some View {
        LyssnaSection("Lines · \(document.lines.count)") {
            HStack {
                Button(selectingLines ? "Done selecting" : "Select lines", systemImage: "checkmark.circle") {
                    selectingLines.toggle()
                    pickedLines.removeAll()
                }
                .disabled(document.lines.isEmpty)
                Spacer()
                PasteButton(payloadType: String.self) { values in
                    if let text = values.first { pasteLines(text) }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Paste lyric lines")
                Menu("Line actions", systemImage: "ellipsis.circle") {
                    Button("Copy lines", systemImage: "doc.on.doc", action: copyLines)
                        .disabled(selected == nil && pickedLines.isEmpty)
                    if session.creatorClipboard != nil {
                        Button("Paste copied lyrics", systemImage: "clipboard") {
                            if let clipboard = session.creatorClipboard { pasteLines(clipboard.text) }
                        }
                    }
                    if selectingLines {
                        Button("Select all lines") { pickedLines = Set(document.lines.map(\.id)) }
                    }
                    if !lineActionIDs.isEmpty {
                        Section("Selected lines") {
                            Button("Move lines", systemImage: "arrow.up.arrow.down") { openLineMove() }
                                .disabled(lineActionIDs.count >= document.lines.count)
                            Button("Shift timing", systemImage: "clock.arrow.circlepath") {
                                shiftMilliseconds = 0
                                batchTiming = .shift
                            }
                            Button("Clear timing", systemImage: "eraser") { batchTiming = .clear }
                            Menu("Voice", systemImage: "person.wave.2") {
                                ForEach(availableVoices) { singer in
                                    Button(singer.title) { assignVoice(singer) }
                                }
                                Button("Make backing vocals") { assignBacking(true) }
                                Button("Make main vocals") { assignBacking(false) }
                            }
                            Button("Delete selected lines", systemImage: "trash", role: .destructive) { batchTiming = .delete }
                        }
                    }
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                let current = selectingLines ? pickedLines.contains(line.id) : line.id == selected
                Button {
                    if selectingLines {
                        if !pickedLines.insert(line.id).inserted { pickedLines.remove(line.id) }
                    } else { select(line) }
                } label: {
                    HStack(spacing: 9) {
                        Group {
                            if selectingLines { Image(systemName: current ? "checkmark.circle.fill" : "circle") }
                            else { Text("\(index + 1)").font(.caption.monospacedDigit()) }
                        }
                        .frame(minWidth: 25)
                        .foregroundStyle(LyssnaSurface.muted)
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            if let section = line.section, !section.isEmpty {
                                Text(LyricSectionHeading.styledTitle(section, names: timingLanes.voices.rows[line.id]?.heading))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LyssnaColor.accent)
                            }
                            let reading = visibleReadings[line.id]?.line
                            if !CreatorLineMove.isHeadingOnly(line) {
                                creatorLineLabel(line, replacement: romanizationMode == .replace ? reading : nil)
                                    .lineLimit(2)
                            }
                            if romanizationMode == .inline, let reading {
                                Text(reading).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                            }
                            if line.backing {
                                Text("Backing vocal").font(.caption2).foregroundStyle(LyssnaSurface.muted)
                            }
                        }
                        Spacer(minLength: 0)
                        if line.end > line.start {
                            Text(String(format: "%.2f", line.start))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(LyssnaSurface.muted)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(minHeight: 44)
                    .background(alignment: .leading) {
                        Rectangle().fill(current ? LyssnaColor.accent : LyssnaSurface.rule).frame(width: 3)
                    }
                    .background(.white.opacity(current ? 0.075 : 0.032))
                    .clipShape(.rect(cornerRadius: LyssnaSurface.corner))
                    .overlay { RoundedRectangle(cornerRadius: LyssnaSurface.corner).strokeBorder(LyssnaSurface.rule) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current ? [.isSelected] : [])
                .listRowSeparator(.hidden)
                .contextMenu {
                    Button("Copy line", systemImage: "doc.on.doc") { copyLines([line]) }
                    if line.section != nil {
                        Button("Move section heading…", systemImage: "text.alignleft") { openLineMove(heading: line.id) }
                        Button("Move entire section…", systemImage: "arrow.up.arrow.down") { openLineMove(section: line.id) }
                        Button("Select section", systemImage: "list.bullet.indent") {
                            selectingLines = true
                            pickedLines = sectionLineIDs(startingAt: line.id)
                        }
                    }
                }
            }
            .onDelete { offsets in
                let ids = Set(offsets.compactMap { document.lines.indices.contains($0) ? document.lines[$0].id : nil })
                applyLineEdits(CreatorLineMove.removing(document.lines, ids: ids))
            }
            Button("Add line", systemImage: "plus") {
                let line = LyricLine(text: "")
                recordEdit()
                document.lines.append(line)
                select(line)
                changed()
            }
        }
    }

    private var lineActionIDs: Set<UUID> {
        if selectingLines { return pickedLines.intersection(document.lines.map(\.id)) }
        return selected.map { [$0] } ?? []
    }

    private func sectionLineIDs(startingAt id: UUID) -> Set<UUID> {
        guard let index = document.lines.firstIndex(where: { $0.id == id }) else { return [] }
        let rest = document.lines.dropFirst(index + 1).prefix { $0.section == nil }
        return Set([id] + rest.map(\.id))
    }

    private func openLineMove(heading: UUID? = nil, section: UUID? = nil) {
        moveSectionHeading = heading
        moveEntireSection = section
        showLineMove = true
    }

    private var lineMoveSheet: some View {
        let ids: Set<UUID>
        if let moveSectionHeading { ids = [moveSectionHeading] }
        else if let moveEntireSection { ids = sectionLineIDs(startingAt: moveEntireSection) }
        else { ids = lineActionIDs }
        return CreatorLineMoveScreen(lines: document.lines, ids: ids, headingOnly: moveSectionHeading != nil,
                                     movingSection: moveEntireSection != nil) { destination, carryHeadings, joinSection in
            if let moveSectionHeading {
                applyLineEdits(CreatorLineMove.moveHeading(document.lines, from: moveSectionHeading, before: destination))
            } else {
                applyLineEdits(CreatorLineMove.move(document.lines, ids: ids, before: destination,
                                                    carryHeadings: carryHeadings, joinSection: joinSection))
            }
        }
    }

    private func batchTimingSheet(_ operation: BatchTiming) -> some View {
        let count = lineActionIDs.count
        let title = operation == .shift ? "Shift Timing" : operation == .clear ? "Clear Timing" : "Delete Lines"
        return NavigationStack {
            LyssnaList {
                LyssnaSection {
                    LabeledContent("Selected lines", value: count.formatted())
                    if operation == .shift {
                        TextField("Shift in milliseconds", value: $shiftMilliseconds, format: .number.grouping(.never))
                            .keyboardType(.numbersAndPunctuation)
                        Text("Negative values move lyrics earlier. The shift stops at the track boundaries.")
                            .foregroundStyle(.secondary)
                    } else if operation == .clear {
                        Text("Clear line, word, and reading timestamps from the selection.")
                    } else {
                        Text("Remove the selected lines from this draft.")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { batchTiming = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(operation == .delete ? "Delete" : "Apply", role: operation == .delete ? .destructive : nil) {
                        batchTiming = nil
                        applyBatchTiming(operation)
                    }
                    .disabled(count == 0 || (operation == .shift && shiftMilliseconds == 0))
                }
            }
        }
    }

    private func applyBatchTiming(_ operation: BatchTiming) {
        let ids = lineActionIDs
        switch operation {
        case .delete:
            let remaining = CreatorLineMove.removing(document.lines, ids: ids)
            applyLineEdits(remaining)
            pickedLines.removeAll()
            selectingLines = false
        case .clear:
            updateSelectedLines { line in
                line.start = 0
                line.end = 0
                for index in line.words.indices { line.words[index].start = 0; line.words[index].end = 0 }
                line.romanizedWords = nil
                line.translationWords = nil
                line.displayTranslationWords = nil
            }
        case .shift:
            let bounds = document.lines.lazy.filter { ids.contains($0.id) }.compactMap { line -> ClosedRange<Double>? in
                var times = line.end > line.start || line.start > 0 ? [line.start, line.end].filter { $0 >= line.start } : []
                let pieces = line.words + (line.romanizedWords ?? []) + (line.translationWords ?? [])
                for piece in pieces where piece.hasOnset {
                    times.append(piece.start)
                    if piece.hasTiming { times.append(piece.end) }
                }
                guard let low = times.min(), let high = times.max(), low.isFinite, high.isFinite else { return nil }
                return low...high
            }
            guard let first = bounds.map(\.lowerBound).min(), let last = bounds.map(\.upperBound).max() else { return }
            let requested = Double(shiftMilliseconds) / 1_000
            let shift = requested < 0 ? max(-first, requested) : min(max(0, timingLimit - last), requested)
            guard shift != 0 else { notice = "The selection is already at the track boundary."; return }
            func moved(_ piece: LyricWord) -> LyricWord {
                var changed = piece
                if piece.hasOnset { changed.start = max(0, piece.start + shift) }
                if piece.hasTiming { changed.end += shift }
                else if piece.hasOnset { changed.end = -1 }
                return changed
            }
            updateSelectedLines { line in
                if line.end > line.start { line.start = max(0, line.start + shift); line.end += shift }
                else if line.start > 0 { line.start = max(0, line.start + shift) }
                line.words = line.words.map(moved)
                line.romanizedWords = line.romanizedWords?.map(moved)
                line.translationWords = line.translationWords?.map(moved)
                line.displayTranslationWords = line.displayTranslationWords?.map(moved)
            }
        }
    }

    private func assignVoice(_ singer: Singer) {
        updateSelectedLines { line in
            line.singer = singer
            for index in line.words.indices { line.words[index].singer = nil }
        }
    }

    private var availableVoices: [Singer] {
        var choices = Set(Singer.defaults)
        for line in document.lines {
            choices.insert(line.singer)
            choices.formUnion(line.words.compactMap(\.singer))
            if let section = line.section {
                let names = LyricSectionVoices.voiceNames(in: CreatorLyricText.sectionFields(section).singers)
                choices.formUnion(names.indices.map { Singer(index: $0) })
            }
        }
        var next = Singer.defaults.count
        while choices.contains(Singer(index: next)) { next += 1 }
        choices.insert(Singer(index: next))
        return choices.sorted { $0.index < $1.index }
    }

    private func assignBacking(_ backing: Bool) {
        let ids = lineActionIDs
        var lines = document.lines
        for index in lines.indices {
            if ids.contains(lines[index].id), lines[index].backing != backing {
                lines[index].backing = backing
                lines[index].backingFor = nil
            }
            if backing, let lead = lines[index].backingFor, ids.contains(lead) { lines[index].backingFor = nil }
        }
        applyLineEdits(lines)
    }

    private func updateSelectedLines(_ edit: (inout LyricLine) -> Void) {
        let ids = lineActionIDs
        var lines = document.lines
        for index in lines.indices where ids.contains(lines[index].id) { edit(&lines[index]) }
        applyLineEdits(lines)
    }

    private func applyLineEdits(_ lines: [LyricLine]) {
        guard lines != document.lines else { return }
        recordEdit()
        document.lines = lines
        if selectedIndex == nil { select(lines.first) }
        changed()
    }

    private func copyLines() {
        let lines = document.lines.filter { selectingLines ? pickedLines.contains($0.id) : $0.id == selected }
        copyLines(lines)
    }

    private func copyLines(_ lines: [LyricLine]) {
        let text = lines.map(\.text).joined(separator: "\n")
        guard !text.stripped.isEmpty else { return }
        session.creatorClipboard = (text, lines)
        UIPasteboard.general.string = text
    }

    private func pasteLines(_ rawText: String) {
        let remaining = 2_000 - document.lines.count
        guard remaining > 0, rawText.utf8.count <= 1_000_000 else {
            notice = "This paste exceeds Creator’s lyric size limit."
            return
        }
        let text = rawText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let clipboard = session.creatorClipboard
        let copies = clipboard?.text == text ? clipboard?.lines ?? [] : CreatorLyricText.parse(text)
        guard !copies.isEmpty else { return }
        guard copies.count <= remaining else {
            notice = "Creator can hold up to 2,000 lines."
            return
        }
        let ids = Dictionary(copies.map { ($0.id, UUID()) }, uniquingKeysWith: { first, _ in first })
        let inserted = copies.map { source in
            var line = source
            line.id = ids[source.id] ?? UUID()
            line.backingFor = source.backingFor.flatMap { ids[$0] }
            return line
        }
        let lastPicked = document.lines.lastIndex { pickedLines.contains($0.id) }
        let index = (lastPicked ?? selectedIndex).map { $0 + 1 } ?? document.lines.count
        recordEdit()
        document.lines.insert(contentsOf: inserted, at: index)
        pickedLines.removeAll()
        selectingLines = false
        select(inserted.first)
        changed()
    }

    private func lineTiming(_ line: LyricLine, index: Int, showDetails: Bool) -> some View {
        LyssnaSection("Selected line") {
            TextField("Lyric text", text: lineField(line, \.text), axis: .vertical)
            if showDetails { lineDetails(line) }
            HStack {
                Button("Mark start", systemImage: "flag") { markStart() }
                    .disabled(!canMark)
                Spacer()
                Button("Mark end", systemImage: "flag.checkered") { markEnd() }
                    .disabled(!canMark)
            }
            .buttonStyle(.borderless)
            timestamp("Start", field: .lineStart, value: lineTime(line, .start))
            timestamp("End", field: .lineEnd, value: lineTime(line, .end))
            if useLocalAudio, line.end > line.start {
                Button("Preview line", systemImage: "headphones") {
                    playTimingSegment(.init(line: line.id, word: nil))
                }.disabled(!canSeek)
            }
            HStack {
                Button("Previous line", systemImage: "chevron.up") { select(document.lines[index - 1]) }
                    .disabled(index == 0)
                Spacer()
                Button("Next line", systemImage: "chevron.down") { select(document.lines[index + 1]) }
                    .disabled(index + 1 >= document.lines.count)
            }
            .buttonStyle(.borderless)
        }
    }

    private func creatorVoiceColor(_ line: LyricLine, singer: Singer? = nil) -> Color? {
        if let rgb = timingLanes.voices.rows[line.id]?.color(for: singer) { return LyssnaColor.rgb(rgb) }
        let voice = singer ?? line.singer
        return singer != nil || voice != .lead ? LyssnaColor.singer(voice) : nil
    }

    private func creatorLineLabel(_ line: LyricLine, replacement: String?) -> Text {
        let text = replacement ?? (line.text.isEmpty ? "Untitled line" : line.text)
        guard replacement == nil, !line.words.isEmpty,
              line.words.map(\.text).joined().stripped == line.text.stripped else {
            return Text(text).foregroundColor(creatorVoiceColor(line))
        }
        var styled = AttributedString()
        for piece in line.words {
            var text = AttributedString(piece.text)
            text.foregroundColor = creatorVoiceColor(line, singer: piece.singer)
            styled += text
        }
        return Text(styled)
    }

    private func creatorVoiceLabel(_ singer: Singer, line: LyricLine) -> String {
        timingLanes.voices.rows[line.id]?.name(for: singer) ?? singer.title
    }

    @ViewBuilder private func lineDetails(_ line: LyricLine) -> some View {
        Picker("Voice", selection: lineField(line, \.singer)) {
            ForEach(availableVoices) { Text(creatorVoiceLabel($0, line: line)).tag($0) }
        }
        Toggle("Backing vocal", isOn: lineField(line, \.backing))
        Button {
            sectionEditorLine = line
        } label: {
            Label(line.section ?? "Start section here", systemImage: "list.bullet.indent")
        }
    }

    private func wordTiming(_ line: LyricLine) -> some View {
        LyssnaSection {
            TextField("Words or syllables", text: $wordText, axis: .vertical)
            Menu("Suggest split", systemImage: "textformat.characters") {
                Button("English syllables") { suggestWordSplits(line, byCharacter: false) }
                Button("Character groups") { suggestWordSplits(line, byCharacter: true) }
            }
            .disabled(suggestingSplits || wordText.stripped.isEmpty)
            Button(line.words.isEmpty ? "Split for timing" : "Apply word split", systemImage: "scissors") { prepareWords() }
                .disabled(wordText.stripped.isEmpty)
            if selectingPieces || !line.words.isEmpty { pieceSelectionControls }
            if !line.words.isEmpty {
                wordStrip(line)
                if !selectingPieces {
                    if let selectedWord, line.words.indices.contains(selectedWord) {
                        wordEditor(line, word: selectedWord)
                    }
                    wordCapture(line)
                }
            }
        } header: {
            Text("Words and syllables")
        } footer: {
            Text("Split syllables with |. Select a piece to edit its times. Mark each onset while listening, then mark the last end.")
            if hasUnfinishedTiming(line) {
                Text("Unfinished pieces stay plain in preview. Finish their timing or reset this line before saving or exporting.")
            }
        }
    }

    private var selectedPieceRange: (line: UUID, range: Range<Int>)? {
        guard pickedPieces.count > 1, let line = pickedPieces.first?.line,
              pickedPieces.allSatisfy({ $0.line == line }) else { return nil }
        let words = pickedPieces.compactMap(\.word)
        guard let first = words.min(), let last = words.max(), last - first + 1 == pickedPieces.count else { return nil }
        return (line, first..<(last + 1))
    }

    private var selectedGaps: [UUID: [Int]] {
        var gaps = [UUID: [Int]]()
        for line in document.lines {
            for index in line.words.indices.dropFirst()
                where pickedPieces.contains(.init(line: line.id, word: index)) &&
                    pickedPieces.contains(.init(line: line.id, word: index - 1)) {
                if pieceSpacing(in: line.words, before: index) == true { gaps[line.id, default: []].append(index) }
            }
        }
        return gaps
    }

    private var pieceSelectionControls: some View {
        HStack {
            if selectingPieces {
                Text("\(pickedPieces.count) selected").font(.caption).foregroundStyle(.secondary)
                Spacer()
                let gaps = selectedGaps
                Menu("Edit selected pieces", systemImage: "ellipsis.circle") {
                    if !gaps.isEmpty {
                        Button("Remove spaces", systemImage: "space") { removeSelectedSpaces(gaps) }
                    }
                    if let range = selectedPieceRange {
                        Button("Merge pieces", systemImage: "arrow.triangle.merge") { mergePieces(range) }
                    }
                    if pickedPieces.count > 1 {
                        Button("Move pieces…", systemImage: "arrow.turn.down.right", action: moveSelectedPieces)
                    }
                }
                .labelStyle(.iconOnly)
                .disabled(pickedPieces.count < 2)
                Button("Done") { clearPieceSelection() }
            } else {
                Button("Select pieces", systemImage: "checkmark.circle") {
                    selectingPieces = true
                    if let selected, let selectedWord {
                        pickedPieces.insert(.init(line: selected, word: selectedWord))
                    }
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private func clearPieceSelection() {
        if selectingPieces { selectingPieces = false }
        if !pickedPieces.isEmpty { pickedPieces.removeAll() }
    }

    private func pickTimingSegment(_ target: CreatorTimingLanes.Selection) {
        if selectingPieces, target.word != nil, !pickedPieces.insert(target).inserted {
            pickedPieces.remove(target)
        }
        selectTimingSegment(target)
    }

    private func selectPieces(through target: CreatorTimingLanes.Selection) {
        guard let last = target.word, let targetRow = document.lines.firstIndex(where: { $0.id == target.line }) else { return }
        let row = selectingPieces ? (selectedIndex ?? targetRow) : targetRow
        let word = selectingPieces ? (selectedWord ?? (row == targetRow ? last : 0)) : last
        let anchor = (row: row, word: word)
        let end = (row: targetRow, word: last)
        let (first, final) = anchor <= end ? (anchor, end) : (end, anchor)
        selectingPieces = true
        for row in first.row...final.row {
            let line = document.lines[row]
            let start = row == first.row ? first.word : 0
            let end = row == final.row ? final.word + 1 : line.words.count
            for index in start..<max(start, min(line.words.count, end)) {
                pickedPieces.insert(.init(line: line.id, word: index))
            }
        }
        selectTimingSegment(target)
    }

    private func moveSelectedPieces() {
        let byLine = Dictionary(grouping: pickedPieces, by: \.line)
        let sources = document.lines.compactMap { line -> CreatorWordMove.Request.Source? in
            let indices = IndexSet(byLine[line.id]?.compactMap(\.word) ?? [])
            guard !indices.isEmpty else { return nil }
            return .init(line: line, indices: indices)
        }
        if !sources.isEmpty { movingWord = .init(sources: sources) }
    }

    private func removeSelectedSpaces(_ gaps: [UUID: [Int]]) {
        var lines = document.lines
        for row in lines.indices {
            guard let indices = gaps[lines[row].id] else { continue }
            var words = lines[row].words
            for index in indices where pieceSpacing(in: words, before: index) == true {
                updatePieceSpacing(in: &words, before: index, spaced: false)
            }
            lines[row].words = words
            lines[row].text = words.map(\.text).joined()
            lines[row].displayTranslationWords = nil
        }
        applyLineEdits(lines)
        if let selectedIndex { wordText = splitFieldText(document.lines[selectedIndex]) }
    }

    private func wordStrip(_ line: LyricLine) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !live)) { _ in
            let time = correctedTimingPosition(elapsed, rate: timingPlaybackRate) - document.offset
            let playingWord = live && !selectingPieces
                ? line.words.lastIndex { $0.hasTiming && $0.start <= time && time < $0.end }
                : nil
            wordStrip(line, playingWord: playingWord)
        }
    }

    private func wordStrip(_ line: LyricLine, playingWord: Int?) -> some View {
        let readings = visibleReadings[line.id]?.pieces ?? []
        return ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { index, word in
                        let reading = readings.indices.contains(index) ? readings[index] : nil
                        let title = (romanizationMode == .replace ? reading : nil) ?? word.text.stripped
                        let target = CreatorTimingLanes.Selection(line: line.id, word: index)
                        let active = selectingPieces ? pickedPieces.contains(target) : selectedWord == index
                        let playing = playingWord == index
                        Button { pickTimingSegment(target) } label: {
                            CreatorTimingPieceLabel(title: title, reading: romanizationMode == .inline ? reading : nil,
                                                    timing: word.timingDescription, selected: active, playing: playing,
                                                    voiceColor: creatorVoiceColor(line, singer: word.singer))
                        }
                        .buttonStyle(.plain)
                        .highPriorityGesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { tap in
                            switch tap {
                            case .first:
                                if selectingPieces {
                                    if pickedPieces.contains(target), let range = selectedPieceRange { mergePieces(range) }
                                    else { pickTimingSegment(target) }
                                } else { activatePiece(line, index: index) }
                            case .second: pickTimingSegment(target)
                            }
                        })
                        .contextMenu {
                            Button(selectingPieces ? "Select through here" : "Select pieces", systemImage: "checkmark.circle") {
                                selectPieces(through: target)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(romanizationMode == .inline && reading != nil ? [title, reading ?? ""].joined(separator: ", ") : title)
                        .accessibilityValue(word.timingDescription)
                        .accessibilityAddTraits(active ? [.isSelected] : [])
                        .accessibilityActions {
                            if selectingPieces {
                                Button("Select through here") { selectPieces(through: target) }
                            } else if live && replayOnDoubleTap {
                                if canSeek, word.hasOnset {
                                    Button("Replay from one second before") { activatePiece(line, index: index) }
                                }
                            } else {
                                Button("Replace or split") { activatePiece(line, index: index) }
                            }
                        }
                        .id(index)
                    }
                }
                .padding(.vertical, 3)
            }
            .scrollIndicators(.hidden)
            .onChange(of: selectedWord, initial: true) { _, next in
                if let next { reader.scrollTo(next, anchor: .center) }
            }
            .onChange(of: playingWord) { _, word in
                if let word, manualTimingPiece == nil, focusedTime == nil {
                    reader.scrollTo(word, anchor: .center)
                }
            }
        }
    }

    private func activatePiece(_ line: LyricLine, index: Int) {
        guard let current = document.lines.first(where: { $0.id == line.id }),
              current.words.indices.contains(index) else { return }
        let piece = current.words[index]
        selectTimingSegment(.init(line: line.id, word: index))
        if live && replayOnDoubleTap {
            if canSeek, piece.hasOnset { seek(max(0, piece.start + document.offset - 1)) }
        } else {
            editingPiece = .init(line: line.id, index: index, original: piece.text)
        }
    }

    @ViewBuilder private func wordEditor(_ line: LyricLine, word index: Int) -> some View {
        let word = line.words[index]
        timestamp("Piece start", field: .wordStart, value: wordTime(line, index: index, boundary: .start))
        timestamp("Piece end", field: .wordEnd, value: wordTime(line, index: index, boundary: .end))
        VStack(alignment: .leading, spacing: 4) {
            Button("Seek to start", systemImage: "play") { seek(word.start + document.offset) }
                .disabled(!canSeek || !word.hasOnset)
            if useLocalAudio, word.hasTiming {
                Button("Preview piece", systemImage: "headphones") {
                    playTimingSegment(.init(line: line.id, word: index))
                }.disabled(!canSeek)
            }
            Menu("Edit piece", systemImage: "ellipsis.circle") {
                Picker("Piece voice", selection: pieceVoice(line.id, index: index)) {
                    Text("Same as line").tag(nil as Singer?)
                    ForEach(availableVoices) { Text(creatorVoiceLabel($0, line: line)).tag(Optional($0)) }
                }
                Button("Replace or split", systemImage: "scissors") {
                    editingPiece = .init(line: line.id, index: index, original: word.text)
                }
                if let spaced = pieceSpacing(in: line.words, before: index) {
                    Button(spaced ? "Remove space before" : "Add space before", systemImage: "space") {
                        setPieceSpacing(line.id, before: index, spaced: !spaced)
                    }
                }
                if pieceSpacing(in: line.words, before: index + 1) == true {
                    Button(index + 1 == line.words.count ? "Remove trailing space" : "Remove space after",
                           systemImage: "space") {
                        setPieceSpacing(line.id, before: index + 1, spaced: false)
                    }
                }
                if index > 0 {
                    Button("Merge with previous", systemImage: "arrow.left") {
                        mergePieces((line: line.id, range: (index - 1)..<(index + 1)))
                    }
                }
                if index + 1 < line.words.count {
                    Button("Merge with next", systemImage: "arrow.right") {
                        mergePieces((line: line.id, range: index..<(index + 2)))
                    }
                }
                if line.words.count > 1 {
                    Button("Move this piece to a new line", systemImage: "text.append") {
                        splitTimedLine(line.id, at: index, onlyPiece: true)
                    }
                    if index > 0, index + 1 < line.words.count {
                        Button("Move this and following pieces to a new line", systemImage: "text.insert") {
                            splitTimedLine(line.id, at: index, onlyPiece: false)
                        }
                    }
                }
                if document.lines.count > 1 || wordRange(at: index, in: line.words).count < line.words.count {
                    Button("Move word…", systemImage: "arrow.turn.down.right") {
                        movingWord = .init(sources: [.init(line: line, indices: IndexSet(wordRange(at: index, in: line.words)))])
                    }
                }
            }
            DisclosureGroup {
                Button("Start at playhead", systemImage: "flag") {
                    guard let row = document.lines.firstIndex(where: { $0.id == line.id }),
                          document.lines[row].words.indices.contains(index) else { return }
                    let time = markedPieceTime(.start, row: row, word: index)
                    editWordTime(line.id, index: index, boundary: .start, value: time, exact: true)
                }
                .disabled(!canMark)
                Button("End at playhead", systemImage: "flag.checkered") {
                    editWordTime(line.id, index: index, boundary: .end, value: markedLyricTime(.end), exact: true)
                }
                .disabled(!canMark)
                Button("Clear piece timing", systemImage: "eraser", role: .destructive) {
                    clearWordTimes(line.id, index: index)
                }
                .disabled(!word.hasOnset)
            } label: { Label("Set time", systemImage: "clock") }
        }
        .buttonStyle(.borderless)
    }

    private func pieceVoice(_ id: UUID, index: Int) -> Binding<Singer?> {
        Binding {
            guard let line = document.lines.first(where: { $0.id == id }), line.words.indices.contains(index) else { return nil }
            return line.words[index].singer
        } set: { singer in
            guard let row = document.lines.firstIndex(where: { $0.id == id }),
                  document.lines[row].words.indices.contains(index),
                  document.lines[row].words[index].singer != singer else { return }
            recordEdit()
            document.lines[row].words[index].singer = singer
            changed()
        }
    }

    private func wordCapture(_ line: LyricLine) -> some View {
        HStack {
            if let index = nextCapture(in: line.words) {
                let word = line.words[index]
                VStack(alignment: .leading, spacing: 3) {
                    Text(word.awaitsEnd ? "End \(word.text.stripped)" : "Start \(word.text.stripped)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if word.awaitsEnd, line.words.indices.contains(index + 1), !line.words[index + 1].hasOnset {
                        Text("Then start \(line.words[index + 1].text.stripped)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 10)
                Button("Mark", systemImage: "metronome") { markWord(line.id) }
                    .buttonStyle(LyssnaButtonStyle(primary: true))
                    .disabled(!canMark)
            } else {
                Label("All pieces timed", systemImage: "checkmark.circle")
                    .font(.subheadline)
                Spacer()
            }
            if line.words.contains(where: \.hasOnset) {
                Button {
                    focusedTime = nil
                    resetWordsLine = line.id
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Reset word timing")
            }
        }
    }

    private func reading(_ line: LyricLine) -> some View {
        LyssnaSection("Reading") {
            TextField("Translation", text: lineField(line, \.translation), axis: .vertical)
            TextField("Romanization", text: lineField(line, \.romanization), axis: .vertical)
            if line.romanization.stripped.isEmpty {
                Button("Generate romanization", systemImage: "character") { syncRomanization(line.id, generate: true) }
                    .disabled(line.text.stripped.isEmpty)
            } else if line.words.contains(where: \.hasTiming) {
                Button("Time romanization to lyrics", systemImage: "clock") { syncRomanization(line.id, generate: false) }
            }
            if let readings = line.romanizedWords, !readings.isEmpty {
                DisclosureGroup("Timed reading") {
                    ForEach(Array(readings.enumerated()), id: \.offset) { index, reading in
                        DisclosureGroup(reading.text.stripped.isEmpty ? "Reading \(index + 1)" : reading.text.stripped) {
                            TextField("Reading", text: readingPiece(line.id, index: index))
                            timestamp("Reading start", field: .readingStart(index), value: readingTime(line, index, .start))
                            timestamp("Reading end", field: .readingEnd(index), value: readingTime(line, index, .end))
                            Menu("Reading actions", systemImage: "ellipsis.circle") {
                                Button("Split reading", systemImage: "scissors") {
                                    editingReading = .init(line: line.id, index: index, original: reading.text)
                                }
                                Button("Start at playhead", systemImage: "flag") {
                                    setReadingTime(line.id, index, .start, markedLyricTime(.start))
                                }.disabled(!canMark)
                                Button("End at playhead", systemImage: "flag.checkered") {
                                    setReadingTime(line.id, index, .end, markedLyricTime(.end))
                                }.disabled(!canMark)
                            }
                        }
                    }
                }
            }
        }
    }

    private func syncRomanization(_ id: UUID, generate: Bool) {
        if generate {
            writeDraftReadings(generate: true, only: id)
            return
        }
        guard let index = document.lines.firstIndex(where: { $0.id == id }) else { return }
        let original = document.lines[index]
        let line = CreatorRomanization.writtenReading(in: original, generate: generate)
        guard line != original else {
            if generate { notice = "No romanization was found for this line." }
            return
        }
        recordEdit()
        document.lines[index] = line
        changed()
    }

    private func writeDraftReadings(generate: Bool, only: UUID? = nil) {
        guard writingReadings == nil else { return }
        let original = document.lines
        let track = song?.uri
        let asWritten = session.preferences.values.romajiAsWritten
        writingReadings = Task {
            defer { writingReadings = nil }
            let worker = Task.detached(priority: .userInitiated) {
                let readings = generate ? LyricRomanizer.read(original, asWritten: asWritten) : nil
                return original.enumerated().map { index, line in
                    guard !Task.isCancelled, only == nil || only == line.id,
                          line.romanizedWords?.isEmpty != false else { return line }
                    return CreatorRomanization.writtenReading(in: line, generate: generate, reading: readings?[index])
                }
            }
            let updated = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            guard song?.uri == track, document.lines == original else {
                notice = "The draft changed while preparing romanization."
                return
            }
            let count = zip(original, updated).filter { $0.0 != $0.1 }.count
            guard count > 0 else {
                notice = generate ? "No missing romanization was found." : "No additional readings could be timed."
                return
            }
            applyLineEdits(updated)
            notice = count == 1 ? "Updated the reading for 1 line." : "Updated readings for \(count) lines."
        }
    }

    private func readingPiece(_ id: UUID, index: Int) -> Binding<String> {
        Binding {
            let words = document.lines.first { $0.id == id }?.romanizedWords ?? []
            return words.indices.contains(index) ? words[index].text : ""
        } set: { value in
            guard let row = document.lines.firstIndex(where: { $0.id == id }),
                  var words = document.lines[row].romanizedWords,
                  words.indices.contains(index), value != words[index].text else { return }
            recordEdit(typingIn: id, field: \LyricLine.romanizedWords)
            words[index].text = value
            document.lines[row].romanizedWords = words
            document.lines[row].romanization = words.map(\.text).joined().stripped
            changed()
        }
    }

    private func readingTime(_ line: LyricLine, _ index: Int, _ edge: Boundary) -> Binding<Double> {
        Binding {
            let current = document.lines.first { $0.id == line.id }?.romanizedWords ?? []
            guard current.indices.contains(index) else { return 0 }
            return edge == .start ? current[index].start : current[index].end
        } set: { setReadingTime(line.id, index, edge, $0) }
    }

    private func setReadingTime(_ id: UUID, _ index: Int, _ edge: Boundary, _ value: TimeInterval) {
        guard value.isFinite, let row = document.lines.firstIndex(where: { $0.id == id }),
              var pieces = document.lines[row].romanizedWords, pieces.indices.contains(index),
              pieces[index].hasTiming else { return }
        let piece = pieces[index]
        let line = document.lines[row]
        let vocal = line.words.first { $0.hasTiming && $0.start <= piece.start + 0.000_001 && $0.end >= piece.end - 0.000_001 }
        let floor = max(0, vocal?.start ?? line.start)
        let ceiling = min(timingLimit, vocal?.end ?? line.end)
        let minSpan = Self.minimumSpan
        switch edge {
        case .start:
            let prior = index > 0 ? pieces[index - 1] : nil
            let linked = prior.map { $0.hasTiming && $0.start >= floor && abs($0.end - piece.start) < 0.000_001 } == true
            let lower = max(floor, prior.map { linked ? $0.start + minSpan : $0.end } ?? floor)
            let upper = piece.end - minSpan
            guard lower <= upper else { return }
            pieces[index].start = min(upper, max(lower, value))
            if linked { pieces[index - 1].end = pieces[index].start }
        case .end:
            let next = pieces.indices.contains(index + 1) ? pieces[index + 1] : nil
            let linked = next.map { $0.hasTiming && $0.end <= ceiling && abs($0.start - piece.end) < 0.000_001 } == true
            let lower = piece.start + minSpan
            let upper = min(ceiling, next.map { linked ? $0.end - minSpan : $0.start } ?? ceiling)
            guard lower <= upper else { return }
            pieces[index].end = min(upper, max(lower, value))
            if linked { pieces[index + 1].start = pieces[index].end }
        }
        guard pieces != line.romanizedWords else { return }
        recordEdit()
        document.lines[row].romanizedWords = pieces
        changed()
    }

    private func splitReading(_ target: CreatorPieceEditor.Target, pieces: [String], allMatches: Bool) -> String? {
        guard let row = document.lines.firstIndex(where: { $0.id == target.line }),
              let current = document.lines[row].romanizedWords, current.indices.contains(target.index),
              current[target.index].text == target.original else { return "This reading changed. Select it again." }
        guard splitPiece(current[target.index], into: pieces) != nil else { return "The selected timing is too short for this split." }
        let rows = allMatches ? document.lines.indices : row..<(row + 1)
        var edits: [(Int, [LyricWord])] = []
        for candidate in rows {
            guard let words = document.lines[candidate].romanizedWords else { continue }
            let next = words.enumerated().flatMap { index, word in
                if (candidate == row && index == target.index) ||
                    (allMatches && word.text.stripped == target.original.stripped) {
                    return splitPiece(word, into: pieces) ?? [word]
                }
                return [word]
            }
            if next != words { edits.append((candidate, next)) }
        }
        guard !edits.isEmpty else { return nil }
        recordEdit()
        for (row, words) in edits {
            document.lines[row].romanizedWords = words
            document.lines[row].romanization = words.map(\.text).joined().stripped
        }
        changed()
        return nil
    }

    @ViewBuilder private var audioOptions: some View {
        Toggle("Repeat while editing", isOn: $repeatSong)
        if repeatTarget != nil, session.creatorRepeat.unavailable {
            Text("Spotify repeat is unavailable for this playback context.").foregroundStyle(.secondary)
        }
        Button("Open local audio", systemImage: "waveform.badge.plus") { importAudio = true; showImport = true }
            .disabled(capture.isActive || loadingAudio)
        if !session.preview {
            switch capture.phase {
            case .starting:
                ProgressView("Waiting for audio capture")
            case .recording:
                Button("Finish recording", systemImage: "stop.circle") { finishCapture(play: true) }
            case .stopping:
                ProgressView("Saving recording")
            case .idle:
                switch session.autoCapture.phase {
                case .starting:
                    ProgressView("Waiting for Auto Record")
                    Button("Cancel Auto Record", role: .cancel) { Task { await session.autoCapture.stop() } }
                case .listening:
                    Button("Stop Auto Record", systemImage: "stop.circle") { Task { await session.autoCapture.stop() } }
                case .stopping:
                    ProgressView("Ending Auto Record")
                case .idle:
                    Button("Record Spotify audio", systemImage: "record.circle") { startCapture() }
                        .disabled(!matchesHost || !session.playback.playing || !capture.available || loadingAudio)
                    Button("Start Auto Record", systemImage: "record.circle") {
                        audio.pause()
                        useLocalAudio = false
                        Task { await session.autoCapture.start(playback: session.playback, unless: capture) }
                    }
                    .disabled(session.autoCapture.refreshPlayback == nil || !capture.available || loadingAudio)
                }
                if let notice = session.autoCapture.notice { Text(notice).foregroundStyle(.secondary) }
            }
        }
        if !takes.isEmpty {
            DisclosureGroup("Saved recordings") {
                if let recordingCoverage {
                    CreatorRecordingMeter(coverage: recordingCoverage)
                    Button("Replay recorded section", systemImage: "play.circle") { replayRecording(recordingCoverage) }
                        .disabled(recordingCoverage.sections.isEmpty || capture.isActive || loadingAudio)
                    CreatorSectionExportMenu(coverage: recordingCoverage, song: song, writers: documentWithSongwriters.writers,
                                             position: { useLocalAudio && activeTake != nil || matchesHost ? elapsed : 0 },
                                             request: $recordingExport)
                    if recordingCoverage.nextMissing(after: 0) != nil {
                        Button("Skip to unrecorded audio", systemImage: "forward.end") { skipRecordingGap(recordingCoverage) }
                            .disabled(!matchesHost || session.playback.seekAction == nil || session.playback.narrating ||
                                      capture.isActive || loadingAudio)
                    }
                } else {
                    ProgressView("Reading saved recordings")
                }
                ForEach(takes) { take in
                    HStack {
                        Button("Recording from \(clockText(take.offset))") { openTake(take) }
                            .buttonStyle(.borderless)
                        Spacer()
                        if recordingExport?.isExporting(take) == true {
                            ProgressView().accessibilityLabel("Exporting audio")
                        } else {
                            CreatorRecordingExportMenu(take: take, song: song, writers: documentWithSongwriters.writers,
                                                       request: $recordingExport)
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                        Button("Delete recording", systemImage: "trash", role: .destructive) { removingTake = take }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    .disabled(capture.isActive || loadingAudio)
                }
            }
        }
        localAudioOptions
    }

    @ViewBuilder private var localAudioOptions: some View {
        if audio.loaded {
            Toggle("Use \(audio.name ?? "local audio")", isOn: $useLocalAudio)
            if useLocalAudio {
                Picker("Playback speed", selection: $audio.rate) {
                    ForEach(Set([Float(0.5), 0.65, 0.8, 1, 1.2, audio.rate]).sorted(), id: \.self) { rate in
                        Text("\(rate, specifier: "%.2f")×").tag(rate)
                    }
                }
                if audio.recorded {
                    LyssnaRange(title: "Saved audio gain", value: $savedAudioGain, range: 0...24, step: 0.5,
                                unit: "dB", resetValue: 0) {
                        "\($0.formatted(.number.precision(.fractionLength(0...1)))) dB"
                    }
                }
                Toggle("Spectrogram", isOn: $spectrogram)
                if spectrogram, let source = audio.sourceURL {
                    Button("Spectrogram colors", systemImage: "paintpalette") { showSpectrumSettings = true }
                    if spectrogramExport != nil {
                        ProgressView("Rendering spectrogram")
                    } else {
                        Button("Export spectrogram", systemImage: "photo") {
                            spectrogramExport = .init(audio: source, name: audio.name ?? "Creator Audio")
                        }
                    }
                }
            }
        }
    }

    private var playbackTimeline: some View {
        let style = (spectrogram && useLocalAudio) || hasLiveRecording ? spectrumPreferences.style : nil
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !live)) { _ in
            let time = scrub ?? elapsed
            let display = scrub ?? correctedTimingPosition(time, rate: timingPlaybackRate)
            let timingPosition = min(duration, max(audioOffset, display))
            VStack(spacing: 4) {
                if hasLiveRecording, let style {
                    CreatorLiveSpectrumView(liveFrames: liveRecordingFrames, position: timingPosition, style: style, beat: editorBeat,
                                            subdivision: beatDivision, lanes: timingLanes,
                                            selection: selected.map { .init(line: $0, word: selectedWord) },
                                            group: selectingPieces ? pickedPieces : nil,
                                            lyricOffset: document.offset, selectSegment: pickTimingSegment)
                        .onAppear { session.autoCapture.setSpectrumVisible(true) }
                        .onDisappear { session.autoCapture.setSpectrumVisible(false) }
                } else if useLocalAudio, audio.loaded {
                    CreatorAudioTimeline(trackURI: song?.uri, audio: audio, position: time - audioOffset, offset: audioOffset,
                                         timingPosition: min(audio.duration, timingPosition - audioOffset),
                                         spectrumStyle: style, beat: editorBeat, subdivision: beatDivision,
                                         seek: canSeek ? { seek($0) } : nil, lanes: timingLanes,
                                         selection: selected.map { .init(line: $0, word: selectedWord) },
                                         group: selectingPieces ? pickedPieces : nil,
                                         lyricOffset: document.offset, selectSegment: pickTimingSegment,
                                         previewSegment: playTimingSegment, previewFrom: playTimingAudio(from:),
                                         editSegment: editTimingSegment)
                        .id(song?.uri)
                }
                if transportDuration > 0 {
                    StageSeekBar(value: min(max(time - audioOffset, 0), transportDuration), duration: transportDuration, enabled: canSeek,
                                 label: "Editor playback position", valueDescription: clockText(time)) {
                        scrub = $0 + audioOffset
                    } commit: { position in
                        seek(position + audioOffset)
                        scrub = nil
                    } cancel: {
                        scrub = nil
                    }
                }
                HStack(spacing: 14) {
                    Button { seek(max(0, elapsed - 3)) } label: {
                        Image(systemName: "gobackward.5").frame(minWidth: 36, minHeight: 35)
                    }.accessibilityLabel("Back three seconds")
                    Button { togglePlayback() } label: {
                        Image(systemName: live ? "pause.fill" : "play.fill").frame(minWidth: 36, minHeight: 35)
                    }.accessibilityLabel(audio.previewing ? "Stop preview" : live ? "Pause" : "Play")
                    Button { seek(min(duration, elapsed + 3)) } label: {
                        Image(systemName: "goforward.5").frame(minWidth: 36, minHeight: 35)
                    }.accessibilityLabel("Forward three seconds")
                    Spacer()
                    Text(String(format: "%.2f / %.2f s", time, duration))
                        .font(.footnote.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .buttonStyle(.borderless)
                .disabled(!canControl)
            }
        }
    }

    @ViewBuilder private var tempoControls: some View {
        CreatorTempoControls(audio: audio, elapsed: { elapsed }, playing: live, audioOffset: activeTake?.offset ?? 0,
                             sourceVersion: audio.sourceVersion &+ audioSeekRevision,
                             beat: Binding(get: { editorBeat }, set: setEditorBeat), automatic: $autoDetectBPM,
                             subdivision: $beatDivision, click: $metronomeEnabled)
        CreatorTimingControls(localAudio: useLocalAudio || hasLiveRecording, hasBeat: editorBeat != nil,
                              mode: $timingMode, settings: $timingAssistance, predictAfterPause: $predictAfterPause,
                              replayOnDoubleTap: $replayOnDoubleTap)
        DisclosureGroup("Experimental") {
            Toggle("Show Fix “ing” splits", isOn: $showIngSplitFixes)
        }
        CreatorTapOffsetField(offset: $tapOffset)
        Button("Calibrate tap offset", systemImage: "timer") { calibratingTapOffset = true }
            .disabled(capture.isActive)
    }

    private var keyboardControls: some View {
        HStack {
            Label(keyboardTiming ? "Keyboard timing active" : "Focus keyboard timing", systemImage: "keyboard")
                .foregroundStyle(keyboardTiming ? LyssnaColor.accent : .primary)
                .frame(minHeight: 44)
                .contentShape(.rect)
                .focusable()
                .focused($keyboardTiming)
                .onTapGesture { keyboardTiming = true }
                .onKeyPress(phases: [.down, .repeat, .up], action: handleShortcut)
                .onChange(of: keyboardTiming, initial: true) { _, focused in
                    heldTimingKeys.removeAll()
                    CreatorKeyClock.setFocused(focused, owner: keyboardClockOwner)
                }
                .onDisappear { CreatorKeyClock.setFocused(false, owner: keyboardClockOwner) }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { keyboardTiming = true }
            Spacer()
            Button("Configure shortcuts", systemImage: "slider.horizontal.3") { showShortcuts = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
    }

    private func handleShortcut(_ press: KeyPress) -> KeyPress.Result {
        guard keyboardTiming, !showActions else { return .ignored }
        let native = CreatorKeyClock.take(press, owner: keyboardClockOwner)
        let action = CreatorShortcut.action(for: press, key: native?.key, bindings: CreatorShortcut.bindings(shortcutData))
        if let action, action.marksTiming {
            handleTimingShortcut(action, press: press, uptime: native?.uptime)
            return .handled
        }
        guard press.phase != .up else { return .ignored }
        if press.phase == .down, press.modifiers == .command {
            switch press.key.character.lowercased() {
            case "c": copyLines(); return .handled
            case "v":
                if let text = UIPasteboard.general.string { pasteLines(text) }
                return .handled
            case "a":
                selectingLines = true
                pickedLines = Set(document.lines.map(\.id))
                return .handled
            default: break
            }
        }
        if press.key == .space, press.modifiers.isEmpty {
            if press.phase == .down, canControl { togglePlayback() }
            return .handled
        }
        guard let action else { return .ignored }
        switch action {
        case .lineUp, .lineDown:
            guard !document.lines.isEmpty else { break }
            let row = (selectedIndex ?? (action == .lineDown ? -1 : 1)) + (action == .lineDown ? 1 : -1)
            if document.lines.indices.contains(row) { select(document.lines[row]) }
        case .slower, .faster, .normalSpeed:
            if useLocalAudio, canControl {
                let step: Float = action == .faster ? 0.05 : -0.05
                audio.rate = action == .normalSpeed ? 1 : min(2, max(0.25, ((audio.rate + step) * 100).rounded() / 100))
            }
        default:
            guard let row = selectedIndex else { break }
            handleLineShortcut(action, row: row, press: press)
        }
        return .handled
    }

    private func handleLineShortcut(_ action: CreatorShortcut, row: Int, press: KeyPress) {
        let line = document.lines[row]
        let word = selectedWord.flatMap { line.words.indices.contains($0) ? $0 : nil }
        switch action {
        case .previous, .following, .jumpBack, .jumpForward:
            let backwards = action == .previous || action == .jumpBack
            let target = adjacentPiece(row: row, word: word, step: backwards ? -1 : 1)
            if let target {
                selectTimingSegment(.init(line: document.lines[target.row].id, word: target.word))
                let piece = document.lines[target.row].words[target.word]
                if canSeek, piece.hasOnset, action == .jumpBack || action == .jumpForward {
                    seek(piece.start + document.offset)
                }
            }
        case .replay:
            if canSeek, press.phase == .down {
                let start = line.words.first(where: \.hasOnset)?.start ?? line.start
                seek(start + document.offset - 2)
            }
        case .clear:
            if let word, press.phase == .down { clearWordTimes(line.id, index: word) }
        default: break
        }
    }

    private func handleTimingShortcut(_ action: CreatorShortcut, press: KeyPress, uptime: TimeInterval?) {
        if press.phase == .up {
            let missed = heldTimingKeys.remove(action) == nil
            guard missed, canMark, selectedIndex != nil else { return }
            var details = ["action": action.rawValue]
            if let uptime { details["releaseUptimeMs"] = CreatorTimingTrace.milliseconds(uptime) }
            session.recordDiagnostic("Creator", "Missing timing keydown", details: details)
            guard !warnedMissingTimingPress else { return }
            warnedMissingTimingPress = true
            notice = "Creator missed the timing key press. You can rebind it in Creator Shortcuts."
            return
        }
        guard press.phase == .down else { return }
        heldTimingKeys.insert(action)
        guard canMark, let row = selectedIndex else { return }
        let boundary: Boundary = action == .start ? .start : .end
        let assisted = !press.modifiers.contains(.shift)
        let input = timingInput(source: uptime == nil ? "keyboard handler" : "keyboard event", at: uptime)
        let line = document.lines[row]
        guard let word = selectedWord, line.words.indices.contains(word) else {
            markLine(boundary, row: row, assisted: assisted, input: input)
            if action == .next, document.lines.indices.contains(row + 1) { select(document.lines[row + 1]) }
            return
        }
        let raw = markedLyricTime(boundary, assisted: false, position: input.position)
        let target = keyboardTimingPiece(row: row, word: word, at: raw)
        markSelectedPiece(row: target.row, word: target.word, boundary: boundary, advance: action == .next,
                          assisted: assisted, input: input)
    }

    private func keyboardTimingPiece(row: Int, word: Int, at time: TimeInterval) -> (row: Int, word: Int) {
        let line = document.lines[row]
        let current = (row: row, word: word)
        guard manualTimingPiece != .init(line: line.id, word: word),
              let first = line.words.lazy.filter(\.hasOnset).map(\.start).min(), time < first else { return current }
        for earlier in (0..<row).reversed() {
            let words = document.lines[earlier].words
            guard let index = words.lastIndex(where: { $0.hasOnset && $0.start <= time }) else { continue }
            if !words[index].hasTiming || words[index].end > time { return (earlier, index) }
            if let next = words.indices.dropFirst(index + 1).first(where: { !words[$0].hasOnset }) {
                return (earlier, next)
            }
            return current
        }
        return current
    }

    private func adjacentPiece(row: Int, word: Int?, step: Int) -> (row: Int, word: Int)? {
        let current = document.lines[row].words
        let index = (word ?? (step > 0 ? -1 : current.count)) + step
        if current.indices.contains(index) { return (row, index) }
        var next = row + step
        while document.lines.indices.contains(next) {
            let words = document.lines[next].words
            if !words.isEmpty { return (next, step > 0 ? 0 : words.count - 1) }
            next += step
        }
        return nil
    }

    private func markSelectedPiece(row: Int, word: Int, boundary: Boundary, advance: Bool, assisted: Bool,
                                   input: TimingInput) {
        let line = document.lines[row]
        let manual = manualTimingPiece == .init(line: line.id, word: word)
        var words = line.words
        let edge: Boundary = advance && !words[word].hasOnset ? .start : boundary
        let time = markedPieceTime(edge, row: row, word: word, assisted: assisted, position: input.position)
        guard setBoundary(edge, at: time, index: word, words: &words, exact: true) else {
            logTimingMark(edge, row: row, word: word, requested: time, input: input, applied: false)
            notice = "Move the playhead between the neighboring piece times."
            return
        }
        let target = advance && edge == .end ? adjacentPiece(row: row, word: word, step: 1) : nil
        recordEdit()
        if let target, target.row == row, !words[target.word].hasOnset {
            _ = setBoundary(.start, at: time, index: target.word, words: &words, exact: true)
        }
        replaceWords(words, line: row)
        guard let target else {
            logTimingMark(edge, row: row, word: word, requested: time, input: input, applied: true)
            if selected != line.id { select(document.lines[row]) }
            selectedWord = word
            return
        }
        if target.row != row {
            var next = document.lines[target.row].words
            if !next[target.word].hasOnset, setBoundary(.start, at: time, index: target.word, words: &next, exact: true) {
                replaceWords(next, line: target.row)
            }
        }
        logTimingMark(edge, row: row, word: word, requested: time, input: input, applied: true, next: target)
        if selected != document.lines[target.row].id { select(document.lines[target.row]) }
        selectedWord = target.word
        if manual { manualTimingPiece = .init(line: document.lines[target.row].id, word: target.word) }
    }

    private struct MetronomePlan: Equatable {
        let beat: CreatorBeat?
        let enabled: Bool
        let source: Int
    }

    private func actions(maxHeight: CGFloat) -> some View {
        LyssnaActionPanel(title: "Creator actions", height: min(maxHeight, session.preview ? 410 : 450),
                          close: { showActions = false }) {
            creatorAction("Undo edit", "arrow.uturn.backward") { undoEdit() }.disabled(undoEdits.isEmpty)
            creatorAction("Redo edit", "arrow.uturn.forward") { redoEdit() }.disabled(redoEdits.isEmpty)
            creatorAction("Creator tour", "questionmark.circle") { openTour() }
            creatorAction("Song metadata", "tag") { showingMetadata = true }
            creatorAction("Split draft lyrics", "scissors") { showingDraftSplits = true }
                .disabled(document.lines.isEmpty)
            HStack {
                Menu {
                    Picker("Romanization", selection: $romanizationMode) {
                        ForEach(LyricLanguageMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    Button("Generate missing romanization", systemImage: "character") {
                        showActions = false
                        writeDraftReadings(generate: true)
                    }
                    .disabled(writingReadings != nil || !document.lines.contains { $0.romanization.stripped.isEmpty && !$0.text.stripped.isEmpty })
                    Button("Time saved romanization", systemImage: "clock") {
                        showActions = false
                        writeDraftReadings(generate: false)
                    }
                    .disabled(writingReadings != nil || !document.lines.contains {
                        !$0.romanization.stripped.isEmpty && $0.romanizedWords?.isEmpty != false && $0.words.contains(where: \.hasTiming)
                    })
                } label: {
                    Label("Romanization · \(romanizationMode.rawValue)", systemImage: "character")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                SettingsBadge(ids: [.creatorRomanization], settingName: "Creator romanization", startOnAppear: true)
            }
            .padding(12)
            Divider().padding(.vertical, 4)
            creatorAction("Preview lyrics", "eye", action: openPreview).disabled(!document.usable)
            if review == nil {
                creatorAction("Preview in lyrics stage", "rectangle.inset.filled") { previewOnStage() }
                    .disabled(!document.usable || !matchesHost)
                creatorAction("Use for this song", "checkmark.circle") { useForSong() }.disabled(song == nil || !document.usable)
                creatorAction("Saves", "clock.arrow.circlepath") { if saveDraft() { showSaves = true } }
                    .disabled(capture.isActive || loadingAudio || submitting)
            }
            Divider().padding(.vertical, 4)
            creatorAction("Copy TTML", "doc.on.doc") {
                guard let result = outputDocument() else { return }
                UIPasteboard.general.string = LyricFiles.ttml(result, song: song, preferDocumentMetadata: true)
            }.disabled(!document.usable)
            creatorAction("Export lyrics", "square.and.arrow.up") { showingExportFormats = true }
                .disabled(!document.usable)
            if review == nil, !session.preview {
                creatorAction(geniusTask == nil ? "Genius" : "Loading Genius…", "globe") { showingGenius = true }
                    .disabled(song == nil || geniusTask != nil || capture.isActive || submitting)
            }
            if !session.preview, review == nil {
                creatorAction("Submit to Lyssna", "paperplane") {
                    guard outputDocument() != nil else { return }
                    Task {
                        submissionDelegation = await session.service.activeDelegation()
                        showSubmit = true
                    }
                }
                .disabled(document.timing == .text || !document.usable || submitting)
            }
        }
    }

    private func creatorAction(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        LyssnaActionRow(title: title, icon: icon) {
            showActions = false
            action()
        }
    }

    private func openTour() {
        tourAction = nil
        tourSeen = true
        showTour = true
    }

    private func finishTourAction() {
        guard let action = tourAction else { return }
        tourAction = nil
        switch action {
        case .paste:
            pastedLyrics = CreatorLyricText.format(document.lines)
            showTextEditor = true
        case .audio:
            guard !capture.isActive, !loadingAudio else { return }
            importAudio = true
            showImport = true
        case .calibration:
            if !capture.isActive { calibratingTapOffset = true }
        case .shortcuts:
            showShortcuts = true
        case .saves:
            if review == nil, saveDraft() { showSaves = true }
        }
    }

    private var pasteSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 7) {
                Text("Use [Verse] for a section, (words) for backing vocals, v2: for a second singer, or | to split syllables.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextEditor(text: $pastedLyrics)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(11)
                .background(LyssnaSurface.field, in: .rect(cornerRadius: LyssnaSurface.corner))
            }
                .padding(20)
                .lyssnaPage("Paste lyrics", close: { showTextEditor = false }) {
                    Button("Use text", action: applyPastedLyrics)
                    .buttonStyle(LyssnaButtonStyle(primary: true))
                    .disabled(pastedLyrics.stripped.isEmpty)
                }
                .modifier(CreatorEmDashShortcut())
        }
    }

    private func applyPastedLyrics() {
        if geniusImport == nil, pastedLyrics == CreatorLyricText.format(document.lines) {
            showTextEditor = false
            return
        }
        guard pastedLyrics.utf8.count <= 1_000_000 else { return }
        let lines = CreatorLyricText.parse(pastedLyrics, bareSections: false)
        guard !lines.isEmpty, lines.count <= 2_000 else { return }
        var updated = document
        updated.lines = CreatorLyricText.preservingTimings(lines, from: document.lines)
        updated.instrumental = false
        if let geniusImport {
            let styled = CreatorLyricText.preservingTimings(lines, from: geniusImport)
            for index in updated.lines.indices where updated.lines[index].words.count == styled[index].words.count {
                for word in updated.lines[index].words.indices {
                    updated.lines[index].words[word].singer = styled[index].words[word].singer
                }
            }
            updated.appleOriginal = nil
        }
        replace(with: updated)
        showTextEditor = false
    }

    private func loadGenius(_ mode: CreatorGenius) {
        guard let song, geniusTask == nil else { return }
        let original = document.lines
        geniusTask = Task {
            defer { geniusTask = nil }
            do {
                let text: String
                if let geniusSource, geniusSource.song == song { text = geniusSource.text }
                else { text = try await CreatorGenius.fetch(for: song) }
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    mode.proposals(for: original, text: text, song: song)
                }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard self.song?.uri == song.uri, document.lines == original else {
                    notice = "The draft changed while Genius was loading. Fetch again to review suggestions."
                    return
                }
                geniusSource = GeniusSource(song: song, text: text)
                let updated = result.lines
                if mode == .lyrics {
                    guard updated.contains(where: { !$0.text.isEmpty }) else {
                        notice = "Genius returned no lyric lines for this track."
                        return
                    }
                    pastedLyrics = CreatorLyricText.format(updated)
                    geniusImport = updated
                    showTextEditor = true
                } else if updated != original || !result.missing.isEmpty {
                    selectedGeniusRows = Set(updated.indices.filter { updated[$0] != original[$0] })
                    selectedGeniusAdditions.removeAll()
                    geniusProposal = GeniusProposal(songURI: song.uri, mode: mode, original: original,
                                                    updated: updated, missing: result.missing, backingLines: result.backingLines)
                } else {
                    notice = "Genius has no matching changes for these lyrics."
                }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func geniusReview(_ proposal: GeniusProposal) -> some View {
        NavigationStack {
            LyssnaList {
                ForEach(proposal.updated.indices.filter { proposal.updated[$0] != proposal.original[$0] }, id: \.self) { index in
                    let before = proposal.original[index]
                    let after = proposal.updated[index]
                    Toggle(isOn: Binding(get: { selectedGeniusRows.contains(index) }, set: { enabled in
                        if enabled { selectedGeniusRows.insert(index) } else { selectedGeniusRows.remove(index) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            if proposal.mode == .sections {
                                Text(after.section ?? "").font(.headline)
                                Text(after.text).foregroundStyle(.secondary)
                            } else {
                                Text(before.text).foregroundStyle(.secondary)
                                Text(after.text)
                            }
                            if before.backing != after.backing {
                                Text(after.backing ? "Backing vocal" : "Lead vocal").font(.caption).foregroundStyle(.secondary)
                            }
                            if let backing = proposal.backingLines[index] {
                                ForEach(backing) { line in
                                    Text("Backing vocal: \(line.text)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if before.singer != after.singer {
                                Text(after.singer.title).font(.caption).foregroundStyle(.secondary)
                            }
                            if before.words.map(\.singer) != after.words.map(\.singer) {
                                Text("Updated syllable voices").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !proposal.missing.isEmpty {
                    LyssnaSection("Missing lines") {
                        ForEach(proposal.missing) { addition in
                            Toggle(isOn: Binding(get: { selectedGeniusAdditions.contains(addition.id) }, set: { enabled in
                                if enabled { selectedGeniusAdditions.insert(addition.id) }
                                else { selectedGeniusAdditions.remove(addition.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(addition.line.text)
                                    Text(addition.line.backing ? "Untimed backing vocal" : "Untimed lyric")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(addition.index == 0 ? "Before the first line" : "After “\(proposal.original[addition.index - 1].text)”")
                                        .lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .lyssnaPage(proposal.mode.title, close: { geniusProposal = nil }) {
                Button("Apply selected") {
                    if song?.uri == proposal.songURI, document.lines == proposal.original {
                        applyGeniusProposal(proposal)
                    } else { notice = "The draft changed. Fetch Genius suggestions again." }
                    geniusProposal = nil
                }
                .disabled(selectedGeniusRows.isEmpty && selectedGeniusAdditions.isEmpty)
                .buttonStyle(LyssnaButtonStyle(primary: true))
            }
        }
    }

    private func applyGeniusProposal(_ proposal: GeniusProposal) {
        var lines = proposal.original
        for index in selectedGeniusRows { lines[index] = proposal.updated[index] }
        let additions = proposal.missing.filter { selectedGeniusAdditions.contains($0.id) }
        let splits = proposal.backingLines.filter { selectedGeniusRows.contains($0.key) }
        let addedCount = additions.count + splits.values.reduce(0) { $0 + $1.count }
        guard addedCount == 0 || lines.count + addedCount <= 2_000 else {
            notice = "Creator can hold up to 2,000 lines."
            return
        }
        let leadIDs = Set((lines + additions.map(\.line)).lazy.filter { !$0.backing }.map(\.id))
        let insertions = Dictionary(grouping: additions, by: \.index)
        for index in (0...lines.count).reversed() {
            let missing = (insertions[index] ?? []).map { addition in
                var line = addition.line
                line.backingFor = line.backingFor.flatMap { leadIDs.contains($0) ? $0 : nil }
                return line
            }
            lines.insert(contentsOf: (splits[index - 1] ?? []) + missing, at: index)
        }
        applyLineEdits(lines)
    }

    private func openPreview() {
        showingPreviewOriginal = false
        if let review {
            previewOriginal = review.submitted.prepared(for: duration)
        } else if matchesHost, let song, !session.library.isTemporary(song), session.stageDraft?.showingDraft != true {
            previewOriginal = session.document
        } else {
            previewOriginal = nil
        }
        showPreview = true
    }

    private var previewSheet: some View {
        let draft = prepared()
        let preview = showingPreviewOriginal ? previewOriginal ?? draft : draft
        return NavigationStack {
            ReviewLyricPreview(document: preview, submitted: review?.submitted) { translated, settings in
                let reading = reviewPreviewReading(translated, settings: settings)
                LyricPlaybackTimeline(playing: live) { frame in
                    LyricReader(document: reading, time: elapsed - reading.offset, settings: settings,
                                frame: frame, reviewing: reviewer, seek: canSeek ? { seek($0 + reading.offset) } : nil)
                        .padding(.horizontal, 17)
                }
            }
            .background {
                StageBackdrop(song: song, background: session.preferences.values.background, motionCover: session.motionCover)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if previewOriginal != nil {
                        Picker("Lyrics revision", selection: $showingPreviewOriginal) {
                            Text("Draft").tag(false)
                            Text(review == nil ? "Original" : "Submitted").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    HStack {
                        Toggle("Reviewer", isOn: $reviewer).toggleStyle(LyssnaToggleStyle())
                        Button(live ? "Pause" : "Play", systemImage: live ? "pause.fill" : "play.fill") { togglePlayback() }
                            .buttonStyle(LyssnaButtonStyle())
                            .disabled(!canControl)
                    }
                }
                .padding(13)
                .background(LyssnaColor.panel)
            }
            .lyssnaPage("Lyrics preview", close: { showPreview = false })
            .task {
                guard review == nil, previewOriginal == nil, let song, !session.preview else { return }
                let reference = try? await session.creatorSourceLyrics(for: song)
                guard !Task.isCancelled, showPreview, self.song?.uri == song.uri else { return }
                previewOriginal = reference
            }
        }
    }

    private func reviewPreviewReading(_ document: LyricDocument, settings: LyssnaSettings) -> LyricDocument {
        guard review != nil else { return document }
        var preview = document
        LyricWording(filter: .original, romanization: .off, translation: settings.translationMode).apply(to: &preview)
        return preview
    }

    private var savesSheet: some View {
        CreatorSavesScreen(library: session.library, currentSong: song,
                           knownSongs: [session.playback.song].compactMap { $0 } + session.playback.queue,
                           restore: restoreDraft)
    }

    private func restoreDraft(_ target: Song, _ draft: LyricDraft) -> Bool {
        guard !capture.isActive, !loadingAudio, !submitting else {
            notice = "Finish the current Creator operation before opening a draft."
            return false
        }
        guard saveDraft(checkpoint: true) else { return false }
        let restored = restoreBackingVocals(in: draft.document, for: target)
        if target.uri == song?.uri {
            replace(with: restored)
        } else {
            audio.close()
            useLocalAudio = false
            activeTake = nil
            scrub = nil
            undoEdits.removeAll()
            redoEdits.removeAll()
            openEditor(for: target, document: restored)
            dirty = restored != draft.document || session.library.drafts(for: target).first?.id != draft.id
        }
        return true
    }

    private func start() {
        guard song == nil else { return }
        if let review {
            openEditor(for: review.song, document: review.document)
            return
        }
        guard let current = session.identifiedSong else { return }
        if let saved = session.library.drafts(for: current).first?.document {
            let restored = restoreBackingVocals(in: saved, for: current)
            openEditor(for: current, document: restored)
            dirty = restored != saved
        } else {
            let seed = session.currentCreatorLyrics(for: current, estimateWords: session.preferences.values.estimateWords)
            openEditor(for: current, document: seed ?? LyricDocument())
        }
    }

    private func restoreBackingVocals(in draft: LyricDocument, for song: Song) -> LyricDocument {
        guard draft.estimated, draft.timing == .word, draft.lines.last?.backing == true else { return draft }
        let source = session.currentCreatorLyrics(for: song, estimateWords: true)
        var restored = draft
        restored.lines = BracketVocals.restoreDraftOrder(draft.lines, from: source?.estimated == true ? source?.lines ?? [] : [])
        return restored
    }

    private func refreshCreatorSource() {
        guard review == nil, let song, undoEdits.isEmpty, !dirty else { return }
        if let saved = session.library.drafts(for: song).first?.document {
            guard saved == document else { return }
            let restored = restoreBackingVocals(in: document, for: song)
            guard restored != document else { return }
            document = restored
            dirty = true
        } else if document == LyricDocument(),
                  let seed = session.currentCreatorLyrics(for: song, estimateWords: session.preferences.values.estimateWords) {
            document = seed
            select(seed.lines.first)
        }
    }

    private func resetToSource() {
        guard resettingSource == nil, let song else { return }
        let original = document
        resettingSource = Task {
            defer { resettingSource = nil }
            do {
                let seed: LyricDocument
                if let review { seed = review.submitted }
                else { seed = try await session.creatorSourceLyrics(for: song) }
                try Task.checkCancellation()
                guard self.song?.uri == song.uri, document == original else {
                    notice = "The draft changed while looking up source lyrics."
                    return
                }
                replace(with: seed)
                notice = review == nil ? "Loaded \(seed.source.title). Undo restores the previous draft." :
                    "Restored submitted lyrics. Undo restores the previous draft."
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func openEditor(for current: Song, document: LyricDocument) {
        clearPieceSelection()
        song = current
        songwriterDefaults = []
        spotifyMetadata = review == nil && current.spotifyID != nil ? TTMLMetadataField.spotifyFields(for: current) : []
        allowsCatalogWriters = true
        savedEditorBeat = session.library.creatorBeat(for: current)
        detectedEditorBeat = nil
        beatEdited = false
        takes = CreatorTake.takes(for: current)
        self.document = document
        select(document.lines.first)
    }

    private func replace(with document: LyricDocument) {
        guard self.document != document else { return }
        recordEdit()
        self.document = document
        select(document.lines.first)
        changed()
    }

    private func select(_ line: LyricLine?) {
        focusedTime = nil
        typing = nil
        manualTimingPiece = nil
        selected = line?.id
        let words = line?.words ?? []
        selectedWord = nextCapture(in: words) ?? words.indices.first
        wordText = line.map(splitFieldText) ?? ""
    }

    private func splitFieldText(_ line: LyricLine) -> String {
        if line.words.isEmpty { return line.text }
        return line.words.reduce(into: "") { text, word in
            if !text.isEmpty, word.text.first?.isWhitespace == false { text += "|" }
            text += word.text
        }
    }

    private func lineField<Value: Equatable>(_ captured: LyricLine, _ key: WritableKeyPath<LyricLine, Value>) -> Binding<Value> {
        Binding(get: {
            (document.lines.first { $0.id == captured.id } ?? captured)[keyPath: key]
        }, set: { value in
            guard let index = document.lines.firstIndex(where: { $0.id == captured.id }),
                  document.lines[index][keyPath: key] != value else { return }
            if key == \LyricLine.text || key == \LyricLine.translation ||
                key == \LyricLine.romanization || key == \LyricLine.section {
                recordEdit(typingIn: captured.id, field: key)
            } else {
                recordEdit()
            }
            document.lines[index][keyPath: key] = value
            if key == \LyricLine.text {
                document.lines[index].words.removeAll()
                document.lines[index].romanizedWords = nil
                if captured.id == selected {
                    wordText = document.lines[index].text
                    selectedWord = nil
                }
            }
            if key == \LyricLine.romanization { document.lines[index].romanizedWords = nil }
            changed()
        })
    }

    private func timestamp(_ title: String, field: TimeField, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number.precision(.fractionLength(3)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit())
                .focused($focusedTime, equals: field)
                .accessibilityLabel("\(title) in seconds")
            Text("s").foregroundStyle(.secondary)
        }
    }

    private func markStart() {
        if let row = selectedIndex { markLine(.start, row: row, input: timingInput(source: "touch")) }
    }

    private func markEnd() {
        if let row = selectedIndex { markLine(.end, row: row, input: timingInput(source: "touch")) }
    }

    private func markLine(_ edge: Boundary, row: Int, assisted: Bool = true, input: TimingInput) {
        let line = document.lines[row]
        let time = markedLyricTime(edge, assisted: assisted, position: input.position)
        editLineTime(line.id, edge, value: time)
        logTimingMark(edge, row: row, word: nil, requested: time, input: input, applied: document.lines[row] != line)
    }

    private func lineTime(_ line: LyricLine, _ boundary: Boundary) -> Binding<Double> {
        Binding(get: {
            let current = document.lines.first { $0.id == line.id } ?? line
            return boundary == .start ? current.start : current.end
        }, set: { editLineTime(line.id, boundary, value: $0) })
    }

    private func editLineTime(_ id: UUID, _ boundary: Boundary, value: Double) {
        guard value.isFinite, let index = document.lines.firstIndex(where: { $0.id == id }) else { return }
        var line = document.lines[index]
        let known = line.words.filter(\.hasOnset)
        switch boundary {
        case .start:
            let lineLimit = min(line.end > line.start ? line.end : timingLimit, timingLimit) - Self.minimumSpan
            let lastStart = max(0, min(timingLimit, lineLimit, known.map(\.start).min() ?? timingLimit))
            line.start = min(max(0, value), lastStart)
        case .end:
            let lastWord = known.map { $0.hasTiming ? $0.end : $0.start + Self.minimumSpan }.max() ?? 0
            let firstEnd = max(line.start + Self.minimumSpan, lastWord)
            line.end = max(firstEnd, min(timingLimit, value))
        }
        guard document.lines[index] != line else { return }
        recordEdit()
        document.lines[index] = line
        changed()
    }

    private func selectTimingSegment(_ target: CreatorTimingLanes.Selection) {
        guard let line = document.lines.first(where: { $0.id == target.line }) else { return }
        focusedTime = nil
        if selected != target.line { select(line) }
        selectedWord = target.word
        manualTimingPiece = target
    }

    private func playTimingSegment(_ target: CreatorTimingLanes.Selection) {
        guard useLocalAudio, canSeek, let line = document.lines.first(where: { $0.id == target.line }) else { return }
        let word = target.word.flatMap { line.words.indices.contains($0) ? line.words[$0] : nil }
        if let word, !word.hasTiming { return }
        let start = (word?.start ?? line.start) + document.offset - audioOffset
        let end = (word?.end ?? line.end) + document.offset - audioOffset
        let lower = max(0, start)
        let upper = min(audio.duration, end)
        guard start.isFinite, end.isFinite, end > start,
              upper > lower else {
            notice = "This section is outside the available audio."
            return
        }
        selectTimingSegment(target)
        playTimingAudio(lower...upper)
    }

    private func playTimingAudio(from position: TimeInterval) {
        guard useLocalAudio, canSeek, position.isFinite else { return }
        let start = max(0, position - audioOffset)
        guard start < audio.duration else { return }
        playTimingAudio(start...audio.duration)
    }

    private func playTimingAudio(_ range: ClosedRange<TimeInterval>) {
        if matchesHost, session.playback.playing { _ = session.playback.command(.toggle) }
        do {
            try audio.playPreview(range)
            audioSeekRevision &+= 1
        } catch {
            notice = error.localizedDescription
        }
    }

    private func editTimingSegment(_ target: CreatorTimingLanes.Selection, _ edge: CreatorTimingLanes.Edge,
                                   _ shift: TimeInterval, _ snap: Bool, _ link: Bool) {
        guard canSeek, shift.isFinite, shift != 0,
              let row = document.lines.firstIndex(where: { $0.id == target.line }) else { return }
        let line = document.lines[row]
        guard let index = target.word else {
            guard edge != .move else { return }
            let boundary: Boundary = edge == .start ? .start : .end
            let time = (edge == .start ? line.start : line.end) + shift
            editLineTime(line.id, boundary, value: adjustedDragTime(time, edge: edge, snap: snap))
            return
        }
        var words = line.words
        guard words.indices.contains(index), words[index].hasTiming else { return }
        let original = words[index]
        let previous = words[..<index].lastIndex(where: \.hasOnset)
        let next = words.dropFirst(index + 1).firstIndex(where: \.hasOnset)
        let minimum = Self.minimumSpan
        let linkedStart = link && previous.map { words[$0].hasTiming && abs(words[$0].end - original.start) < minimum / 2 } == true
        let linkedEnd = link && next.map { words[$0].hasTiming && abs(words[$0].start - original.end) < minimum / 2 } == true
        let lower = previous.map {
            linkedStart || !words[$0].hasTiming ? words[$0].start + minimum : words[$0].end
        } ?? 0
        let upper = min(timingLimit, next.map { linkedEnd ? words[$0].end - minimum : words[$0].start } ?? timingLimit)

        switch edge {
        case .start:
            let last = original.end - minimum
            guard last >= lower else { return }
            words[index].start = min(last, max(lower, adjustedDragTime(original.start + shift, edge: edge, snap: snap)))
        case .end:
            let first = original.start + minimum
            guard upper >= first else { return }
            words[index].end = max(first, min(upper, adjustedDragTime(original.end + shift, edge: edge, snap: snap)))
        case .move:
            let width = original.end - original.start
            guard upper - width >= lower else { return }
            words[index].start = min(upper - width, max(lower, adjustedDragTime(original.start + shift, edge: edge, snap: snap)))
            words[index].end = words[index].start + width
        }
        if linkedStart, let previous { words[previous].end = words[index].start }
        if linkedEnd, let next { words[next].start = words[index].end }
        guard words != line.words else { return }
        recordEdit()
        replaceWords(words, line: row)
    }

    private func adjustedDragTime(_ time: TimeInterval, edge: CreatorTimingLanes.Edge, snap: Bool) -> TimeInterval {
        guard snap else { return time }
        let position = time + document.offset
        if timingMode == .beat, let snapped = editorBeat?.snapped(position, dividing: beatDivision, duration: duration) {
            return snapped - document.offset
        }
        if timingMode == .spectrum, let adjusted = audio.assistedTime(position - audioOffset, ending: edge == .end,
                                                                     settings: timingAssistance) {
            return adjusted + audioOffset - document.offset
        }
        return abs(elapsed - position) <= 0.08 ? elapsed - document.offset : time
    }

    private func prepareWords() {
        guard let index = selectedIndex else { return }
        let pieces = wordText.split(whereSeparator: \.isWhitespace).enumerated().flatMap { wordIndex, word in
            word.split(separator: "|").enumerated().map { pieceIndex, piece in
                (wordIndex > 0 && pieceIndex == 0 ? " " : "") + piece
            }
        }
        guard !pieces.isEmpty else { return }
        let saved = document.lines[index].words
        let split = pieces.map { LyricWord(text: $0, start: 0, end: 0) }
        let edits = split.difference(from: saved) { $0.text == $1.text }
        let words = saved.applying(edits) ?? split
        let text = pieces.joined()
        guard saved != words || document.lines[index].text != text else { return }
        recordEdit()
        document.lines[index].text = text
        selectedWord = nextCapture(in: words) ?? words.indices.first
        replaceWords(words, line: index)
    }

    private func suggestWordSplits(_ line: LyricLine, byCharacter: Bool) {
        let text = wordText
        let useExisting = !line.words.isEmpty && text == splitFieldText(line)
        let input = useExisting ? line.words.map { $0.text.stripped } :
            text.split(whereSeparator: \.isWhitespace).map(String.init)
        let learned = CreatorSyllables.remembered(from: rememberedSplits)
        suggestingSplits = true
        Task {
            defer { suggestingSplits = false }
            let suggestions = await Task.detached(priority: .userInitiated) {
                input.map { word in
                    if word.contains("|") { return [word] }
                    return byCharacter ? CreatorSyllables.characters(word) : CreatorSyllables.split(word, learned: learned)
                }
            }.value
            guard let row = selectedIndex, document.lines[row] == line, wordText == text else { return }
            guard suggestions.contains(where: { $0.count > 1 }) else {
                notice = "No splits were suggested for this line."
                return
            }
            if useExisting {
                let words = zip(line.words, suggestions).flatMap { word, pieces in
                    pieces.count > 1 ? (splitPiece(word, into: pieces) ?? [word]) : [word]
                }
                guard words != line.words else { return }
                recordEdit()
                replaceWords(words, line: row)
                select(document.lines[row])
            } else {
                wordText = suggestions.map { $0.joined(separator: "|") }.joined(separator: " ")
            }
        }
    }

    private func replacePiece(_ target: CreatorPieceEditor.Target, with pieces: [String], allMatches: Bool) -> String? {
        guard let selectedRow = document.lines.firstIndex(where: { $0.id == target.line }),
              document.lines[selectedRow].words.indices.contains(target.index),
              document.lines[selectedRow].words[target.index].text == target.original else {
            return "This piece changed. Close the editor and select it again."
        }
        var edited = [(row: Int, words: [LyricWord])]()
        var newIndex = target.index
        let rows = allMatches ? document.lines.indices : selectedRow..<(selectedRow + 1)
        for row in rows {
            let existing = document.lines[row].words
            var words = [LyricWord]()
            for (index, word) in existing.enumerated() {
                let exactTarget = row == selectedRow && index == target.index
                if exactTarget { newIndex = words.count }
                let matches = allMatches && word.text.stripped == target.original.stripped
                if exactTarget || matches {
                    guard let replacements = splitPiece(word, into: pieces) else {
                        if exactTarget { return "The selected timing is too short for this many syllables." }
                        words.append(word)
                        continue
                    }
                    words.append(contentsOf: replacements)
                } else {
                    words.append(word)
                }
            }
            if words != existing { edited.append((row, words)) }
        }
        guard !edited.isEmpty else { return nil }
        recordEdit()
        for edit in edited {
            document.lines[edit.row].text = edit.words.map(\.text).joined()
            replaceWords(edit.words, line: edit.row)
        }
        select(document.lines[selectedRow])
        selectedWord = newIndex
        return nil
    }

    private func splitPiece(_ word: LyricWord, into pieces: [String]) -> [LyricWord]? {
        guard !pieces.isEmpty else { return nil }
        let spacing = String(word.text.prefix(while: \.isWhitespace))
        let trailing = String(word.text.reversed().prefix(while: \.isWhitespace).reversed())
        let step = word.hasTiming ? (word.end - word.start) / Double(pieces.count) : 0
        guard !word.hasTiming || step >= Self.minimumSpan || pieces.count == 1 else { return nil }
        return pieces.enumerated().map { index, piece in
            let first = index == 0
            let last = index == pieces.count - 1
            let text = (first ? spacing : "") + piece + (last ? trailing : "")
            let start = word.hasTiming ? word.start + step * Double(index) : first ? word.start : 0
            let end = word.hasTiming ? (last ? word.end : start + step) : first ? word.end : 0
            return LyricWord(text: text, start: start, end: end, singer: word.singer)
        }
    }

    private func splitDraft(japanese: Bool = false) {
        let learned = CreatorSyllables.remembered(from: rememberedSplits)
        var count = 0
        let lines = document.lines.map { line -> LyricLine in
            guard line.romanizedWords?.isEmpty != false else { return line }
            let words = line.words.isEmpty ? line.text.matches(of: #/\s*\S+\s*/#).map {
                LyricWord(text: String($0.output), start: 0, end: 0)
            } : line.words
            var updated = line
            updated.words = words.enumerated().flatMap { index, word -> [LyricWord] in
                let leftJoined = index > 0 && word.text.first?.isWhitespace == false && words[index - 1].text.last?.isWhitespace == false
                let rightJoined = index + 1 < words.count && word.text.last?.isWhitespace == false && words[index + 1].text.first?.isWhitespace == false
                let text = word.text.stripped
                guard !leftJoined, !rightJoined, !word.awaitsEnd, !text.isEmpty else { return [word] }
                if japanese && text.firstMatch(of: #/[\p{Script=Hiragana}\p{Script=Katakana}]/#) == nil { return [word] }
                let pieces = japanese ? CreatorSyllables.characters(text) : CreatorSyllables.split(text, learned: learned)
                guard pieces.count > 1, let split = splitPiece(word, into: pieces) else { return [word] }
                count += 1
                return split
            }
            return updated.words == words ? line : updated
        }
        applySyllableEdits(lines, count: count, empty: "No whole words found for this split.")
    }

    private func fixIngSplits() {
        var count = 0
        let lines = document.lines.map { line -> LyricLine in
            guard line.words.count > 1, line.romanizedWords?.isEmpty != false else { return line }
            var updated = line
            for index in 1..<line.words.count {
                var first = line.words[index - 1]
                var suffix = line.words[index]
                let joinedAfter = index + 1 < line.words.count && suffix.text.last?.isWhitespace == false &&
                    line.words[index + 1].text.first?.isWhitespace == false
                guard !joinedAfter, suffix.text.first?.isWhitespace == false,
                      suffix.text.stripped.wholeMatch(of: #/in(?:g|['’])\p{P}*/#.ignoresCase()) != nil,
                      first.text.last?.isWhitespace == false,
                      first.text.firstMatch(of: #/[b-df-hj-np-tv-xz]$/#.ignoresCase()) != nil,
                      let ending = first.text.last, first.singer == suffix.singer,
                      first.text.dropLast().contains(where: \.isLetter) else { continue }
                let boundary = min(first.hasTiming ? first.end : .infinity, suffix.hasOnset ? suffix.start : .infinity)
                let shift = min(0.05, max(0, boundary - max(0.001, first.start + Self.minimumSpan)))
                first.text.removeLast()
                suffix.text.insert(ending, at: suffix.text.startIndex)
                if first.hasTiming { first.end -= shift }
                if suffix.hasOnset { suffix.start -= shift }
                updated.words[index - 1] = first
                updated.words[index] = suffix
                count += 1
            }
            return updated
        }
        applySyllableEdits(lines, count: count, empty: "No “ing” splits to fix.")
    }

    private func applySyllableEdits(_ lines: [LyricLine], count: Int, empty: String) {
        guard count > 0 else { notice = empty; return }
        let current = selected
        applyLineEdits(lines)
        select(lines.first(where: { $0.id == current }) ?? lines.first)
        notice = count == 1 ? "Updated 1 split." : "Updated \(count) splits."
    }

    private func wordRange(at index: Int, in words: [LyricWord]) -> Range<Int> {
        var start = index
        var end = index + 1
        while start > 0, pieceSpacing(in: words, before: start) == false { start -= 1 }
        while end < words.count, pieceSpacing(in: words, before: end) == false { end += 1 }
        return start..<end
    }

    private func moveTimedPieces(_ request: CreatorWordMove.Request, to target: LyricLine, before index: Int) -> String? {
        let original = document.lines
        let rowByID = Dictionary(original.enumerated().map { ($0.element.id, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        guard let to = rowByID[target.id], original[to] == target, !request.sources.isEmpty,
              request.sources.allSatisfy({ source in
                  guard let row = rowByID[source.line.id], original[row] == source.line,
                        let last = source.indices.last else { return false }
                  return last < source.line.words.count
              }) else { return "The lyrics changed. Open Move Pieces again." }

        let targetWords = CreatorWordMove.pieces(in: target)
        guard (0...targetWords.count).contains(index), !request.blocksInsertion(in: target.id, before: index) else {
            return "Choose a different insertion point."
        }
        var lines = original
        let destinationIndices = request.sources.first { $0.line.id == target.id }?.indices ?? IndexSet()
        let insertion = index - destinationIndices.count(in: 0..<index)
        let crossesLines = request.sources.contains { $0.line.id != target.id }
        var remainingTarget = targetWords.enumerated().compactMap { destinationIndices.contains($0.offset) ? nil : $0.element }
        var moving = [LyricWord]()
        var readings = MovedAnnotations()
        var translations = MovedAnnotations()
        var removed = Set<UUID>()

        for source in request.sources {
            guard let row = rowByID[source.line.id] else { continue }
            let original = source.line
            var remaining = original
            let wholeLine = source.indices.count == original.words.count
            var previous: Int?
            for index in source.indices {
                var piece = original.words[index]
                if let last = moving.last, previous != index - 1, last.text.last?.isWhitespace != true,
                   piece.text.first?.isWhitespace == false {
                    piece.text = " " + piece.text
                }
                if original.singer != target.singer, piece.singer == nil { piece.singer = original.singer }
                moving.append(piece)
                previous = index
            }
            readings.append(takeMoveAnnotations(from: &remaining, words: \.romanizedWords, text: \.romanization,
                                                selected: source.indices, wholeLine: wholeLine))
            translations.append(takeMoveAnnotations(from: &remaining, words: \.translationWords, text: \.translation,
                                                     selected: source.indices, wholeLine: wholeLine))
            if row != to {
                let kept = original.words.enumerated().compactMap { source.indices.contains($0.offset) ? nil : $0.element }
                let pieces = cleanedLinePieces(kept, capitalize: original.text.stripped.first?.isUppercase == true)
                assignLinePieces(pieces, to: &remaining)
                if pieces.isEmpty, remaining.translation.isEmpty, remaining.romanization.isEmpty,
                   remaining.translationWords?.isEmpty != false, remaining.romanizedWords?.isEmpty != false {
                    removed.insert(remaining.id)
                }
            }
            lines[row] = remaining
        }

        let joins = insertion < remainingTarget.count && pieceSpacing(in: remainingTarget, before: insertion) == false
        let needsSpace = insertion > 0 && !joins && remainingTarget[insertion - 1].text.last?.isWhitespace != true
        moving[0].text = (needsSpace ? " " : "") + moving[0].text.drop(while: \.isWhitespace)
        if !joins, insertion < remainingTarget.count, remainingTarget[insertion].text.first?.isWhitespace == false,
           moving.last?.text.last?.isWhitespace != true {
            remainingTarget[insertion].text = " " + remainingTarget[insertion].text
        }

        var destination = lines[to]
        let annotationAnchor = index < targetWords.count && targetWords[index].hasOnset ? targetWords[index].start : nil
        insertMoveAnnotations(readings, into: &destination, words: \.romanizedWords, text: \.romanization,
                              at: insertion, remaining: remainingTarget.count, before: annotationAnchor)
        insertMoveAnnotations(translations, into: &destination, words: \.translationWords, text: \.translation,
                              at: insertion, remaining: remainingTarget.count, before: annotationAnchor)
        remainingTarget.insert(contentsOf: moving, at: insertion)
        remainingTarget[0].text = String(remainingTarget[0].text.drop(while: \.isWhitespace))
        let placed = crossesLines
            ? cleanedLinePieces(remainingTarget, capitalize: target.text.stripped.first?.isUppercase == true)
            : remainingTarget
        guard !placed.isEmpty else { return "Choose pieces with lyric text." }
        assignLinePieces(placed, to: &destination)
        if targetWords.isEmpty, request.sources.allSatisfy({ $0.line.backing }) {
            destination.backing = true
            let owners = Set(request.sources.map { $0.line.backingFor })
            if owners.count == 1, let owner = owners.first ?? nil, owner != target.id, !removed.contains(owner) {
                destination.backingFor = owner
            }
        }
        lines[to] = destination
        lines = CreatorLineMove.removing(lines, ids: removed, reparentTo: destination.backing ? nil : destination.id)
        applyLineEdits(lines)
        select(lines.first { $0.id == destination.id })
        selectedWord = min(insertion, placed.count - 1)
        return nil
    }

    private struct MovedAnnotations {
        var pieces = [LyricWord]()
        var text = [String]()
        var hasIndependentText = false

        mutating func append(_ next: Self) {
            var incoming = next.pieces
            if pieces.last?.text.last?.isWhitespace == false, incoming.first?.text.first?.isWhitespace == false {
                incoming[0].text = " " + incoming[0].text
            }
            pieces.append(contentsOf: incoming)
            text.append(contentsOf: next.text)
            hasIndependentText = hasIndependentText || next.hasIndependentText
        }
    }

    private func takeMoveAnnotations(from line: inout LyricLine, words: WritableKeyPath<LyricLine, [LyricWord]?>,
                                     text: WritableKeyPath<LyricLine, String>, selected: IndexSet,
                                     wholeLine: Bool) -> MovedAnnotations {
        if wholeLine {
            let pieces = line[keyPath: words] ?? []
            let written = line[keyPath: text].stripped
            line[keyPath: words] = nil
            line[keyPath: text] = ""
            let timedText = pieces.map(\.text).joined().stripped
            let independent = !written.isEmpty && written != timedText
            return MovedAnnotations(pieces: pieces, text: [independent ? written : timedText],
                                    hasIndependentText: independent)
        }
        let original = line.words
        let pieces = removeAnnotations(from: &line, words: words, text: text, moving: selected, original: original)
        return MovedAnnotations(pieces: pieces, text: [pieces.map(\.text).joined().stripped])
    }

    private func insertMoveAnnotations(_ moved: MovedAnnotations, into line: inout LyricLine,
                                       words: WritableKeyPath<LyricLine, [LyricWord]?>,
                                       text: WritableKeyPath<LyricLine, String>, at insertion: Int,
                                       remaining count: Int, before anchor: TimeInterval?) {
        guard !moved.pieces.isEmpty || moved.hasIndependentText else { return }
        var kept = line[keyPath: words] ?? []
        var incoming = moved.pieces
        let written = line[keyPath: text].stripped
        let timedText = kept.map(\.text).joined().stripped
        let independent = !written.isEmpty && written != timedText
        let at: Int
        if kept.count == count { at = insertion }
        else if let anchor { at = kept.firstIndex { $0.hasTiming && $0.end > anchor } ?? kept.count }
        else { at = insertion == 0 ? 0 : kept.count }

        if at > 0, kept[at - 1].text.last?.isWhitespace != true, incoming.first?.text.first?.isWhitespace == false {
            incoming[0].text = " " + incoming[0].text
        }
        if at < kept.count, kept[at].text.first?.isWhitespace == false, incoming.last?.text.last?.isWhitespace == false {
            kept[at].text = " " + kept[at].text
        }
        kept.insert(contentsOf: incoming, at: at)
        line[keyPath: words] = kept.isEmpty ? nil : kept
        if independent || moved.hasIndependentText {
            let incomingText = moved.text.filter { !$0.isEmpty }.joined(separator: " ")
            let current = independent ? written : timedText
            line[keyPath: text] = (insertion == 0 ? [incomingText, current] : [current, incomingText])
                .filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            line[keyPath: text] = kept.map(\.text).joined().stripped
        }
    }

    private var annotationFields: [(WritableKeyPath<LyricLine, [LyricWord]?>, WritableKeyPath<LyricLine, String>)] {
        [(\.romanizedWords, \.romanization), (\.translationWords, \.translation)]
    }

    private func assignLinePieces(_ pieces: [LyricWord], to line: inout LyricLine) {
        line.words = pieces
        line.text = pieces.map(\.text).joined()
        line.displayTranslationWords = nil
        if let start = pieces.lazy.filter(\.hasOnset).map(\.start).min() {
            line.start = start
            line.end = pieces.lazy.filter(\.hasTiming).map(\.end).max() ?? start
        }
    }

    private func removeAnnotations(from line: inout LyricLine, words: WritableKeyPath<LyricLine, [LyricWord]?>,
                                   text: WritableKeyPath<LyricLine, String>, moving indices: IndexSet,
                                   original: [LyricWord]) -> [LyricWord] {
        guard let pieces = line[keyPath: words] else { return [] }
        var kept = [LyricWord]()
        var moved = [LyricWord]()
        for (index, piece) in pieces.enumerated() {
            let nearest = piece.hasTiming ? original.enumerated().lazy.filter { $0.element.hasTiming }
                .map { entry in
                    (entry.offset, max(0, min(entry.element.end, piece.end) - max(entry.element.start, piece.start)))
                }.max { $0.1 < $1.1 } : nil
            let transfer = if let nearest, nearest.1 > 0 {
                indices.contains(nearest.0)
            } else {
                pieces.count == original.count && indices.contains(index)
            }
            if transfer { moved.append(piece) } else { kept.append(piece) }
        }
        guard !moved.isEmpty else { return [] }
        let current = line[keyPath: text]
        if current.isEmpty || current.stripped == pieces.map(\.text).joined().stripped {
            line[keyPath: text] = kept.map(\.text).joined().stripped
        }
        line[keyPath: words] = kept.isEmpty ? nil : kept
        return moved
    }

    private func splitTimedLine(_ id: UUID, at index: Int, onlyPiece: Bool) {
        guard let row = document.lines.firstIndex(where: { $0.id == id }) else { return }
        guard document.lines.count < 2_000 else { notice = "Creator can hold up to 2,000 lines."; return }
        var lines = document.lines
        var original = lines[row]
        guard original.words.indices.contains(index), original.words.count > 1, onlyPiece || index > 0 else { return }
        let movedRange = index..<(onlyPiece ? index + 1 : original.words.count)
        let allPieces = original.words
        let moved = Array(allPieces[movedRange])
        var staying = allPieces
        staying.removeSubrange(movedRange)
        let capitalize = original.words[0].text.first(where: { !$0.isWhitespace })?.isUppercase == true
        let retained = cleanedLinePieces(staying, capitalize: capitalize)
        let movedPieces = cleanedLinePieces(moved, capitalize: capitalize)
        guard !retained.isEmpty, !movedPieces.isEmpty else { return }

        var newLine = LyricLine(text: "", singer: original.singer, backing: original.backing, backingFor: original.backingFor)
        assignLinePieces(retained, to: &original)
        assignLinePieces(movedPieces, to: &newLine)
        for (words, text) in annotationFields {
            let transfer = removeAnnotations(from: &original, words: words, text: text, moving: IndexSet(movedRange), original: allPieces)
            if !transfer.isEmpty {
                newLine[keyPath: words] = transfer
                newLine[keyPath: text] = transfer.map(\.text).joined().stripped
            }
        }

        if index == 0 {
            newLine.section = original.section
            newLine.blankLinesBefore = original.blankLinesBefore
            original.section = nil
            original.blankLinesBefore = nil
        }
        lines[row] = original
        lines.insert(newLine, at: index == 0 ? row : row + 1)
        if !original.backing, newLine.end > newLine.start {
            for i in lines.indices where lines[i].backingFor == original.id &&
                lines[i].start >= newLine.start && lines[i].end <= newLine.end &&
                (lines[i].start >= original.end || lines[i].end <= original.start) {
                lines[i].backingFor = newLine.id
            }
        }
        applyLineEdits(lines)
        select(newLine)
        selectedWord = 0
    }

    private func cleanedLinePieces(_ pieces: [LyricWord], capitalize: Bool) -> [LyricWord] {
        var result = pieces
        while let last = result.indices.last {
            let text = result[last].text.reversed().drop(while: { $0.isWhitespace || ",，、".contains($0) })
            if text.isEmpty {
                result.removeLast()
            } else {
                result[last].text = String(text.reversed())
                break
            }
        }
        guard !result.isEmpty else { return [] }
        let first = result[0].text.drop(while: \.isWhitespace)
        if capitalize, let letter = first.first, letter.isLowercase {
            result[0].text = letter.uppercased() + first.dropFirst()
        } else {
            result[0].text = String(first)
        }
        return result
    }

    private func pieceSpacing(in words: [LyricWord], before index: Int) -> Bool? {
        guard words.indices.contains(index - 1),
              words[index - 1].text.contains(where: { !$0.isWhitespace }) else { return nil }
        let trailing = words[index - 1].text.last?.isWhitespace == true
        if index == words.count { return trailing ? true : nil }
        guard words[index].text.contains(where: { !$0.isWhitespace }) else { return nil }
        return trailing || words[index].text.first?.isWhitespace == true
    }

    private func setPieceSpacing(_ id: UUID, before index: Int, spaced: Bool) {
        guard let row = document.lines.firstIndex(where: { $0.id == id }) else { return }
        var words = document.lines[row].words
        guard let previous = pieceSpacing(in: words, before: index), previous != spaced else { return }
        updatePieceSpacing(in: &words, before: index, spaced: spaced)
        recordEdit()
        document.lines[row].text = words.map(\.text).joined()
        replaceWords(words, line: row)
        wordText = splitFieldText(document.lines[row])
    }

    private func updatePieceSpacing(in words: inout [LyricWord], before index: Int, spaced: Bool) {
        if spaced {
            words[index].text.insert(" ", at: words[index].text.startIndex)
        } else {
            let left = words[index - 1].text
            words[index - 1].text = String(left.reversed().drop(while: \.isWhitespace).reversed())
            if words.indices.contains(index) {
                words[index].text = String(words[index].text.drop(while: \.isWhitespace))
            }
        }
    }

    private func mergePieces(_ selection: (line: UUID, range: Range<Int>)) {
        guard let row = document.lines.firstIndex(where: { $0.id == selection.line }) else { return }
        let line = document.lines[row]
        var words = line.words
        let range = selection.range
        guard range.count >= 2, range.lowerBound >= 0, range.upperBound <= words.count else { return }
        let pieces = words[range]
        let voice = pieces.first?.singer ?? line.singer
        guard pieces.allSatisfy({ ($0.singer ?? line.singer) == voice }) else {
            notice = "Choose pieces sung by the same voice."
            return
        }
        let start = pieces.first(where: \.hasOnset)?.start
        let end = pieces.last(where: \.hasOnset).flatMap { $0.hasTiming ? $0.end : nil }
        let merged = LyricWord(text: pieces.map(\.text).joined(), start: start ?? 0,
                               end: start.map { onset in end.flatMap { $0 > onset ? $0 : nil } ?? -1 } ?? 0,
                               singer: pieces.first?.singer)
        recordEdit()
        words.replaceSubrange(range, with: [merged])
        replaceWords(words, line: row)
        select(document.lines[row])
        selectedWord = range.lowerBound
    }

    private func nextCapture(in words: [LyricWord]) -> Int? {
        words.firstIndex(where: \.awaitsEnd) ?? words.firstIndex { !$0.hasTiming }
    }

    private func markedPieceTime(_ boundary: Boundary, row: Int, word: Int, assisted: Bool = true,
                                 position: TimeInterval? = nil) -> TimeInterval {
        let time = markedLyricTime(boundary, assisted: assisted, position: position)
        guard boundary == .start, assisted, predictAfterPause,
              !(timingMode == .beat && editorBeat != nil),
              !(timingMode == .spectrum && (useLocalAudio || hasLiveRecording)) else { return time }

        let line = document.lines[row]
        let voice = line.words[word].singer ?? line.singer
        let precedingLimit = line.words.prefix(word).lazy.filter(\.hasOnset)
            .map { $0.hasTiming ? $0.end : $0.start + Self.minimumSpan }.max() ?? 0
        var start = min(time, max(precedingLimit, time - 0.05))
        var latestOnset = -TimeInterval.infinity
        var awaitingEnd = false

        func consider(onset: TimeInterval, end: TimeInterval?) {
            guard onset <= time else { return }
            if onset >= latestOnset {
                awaitingEnd = end == nil || (onset == latestOnset && awaitingEnd)
                latestOnset = onset
            }
            if let end { start = max(start, min(time, end)) }
        }

        for (lineIndex, other) in document.lines.enumerated() where other.backing == line.backing {
            let hasPieces = other.words.contains(where: \.hasOnset)
            if lineIndex != row, !hasPieces, other.singer == voice, other.end > other.start {
                consider(onset: other.start, end: other.end)
            } else if hasPieces {
                for (wordIndex, piece) in other.words.enumerated()
                    where piece.hasOnset && (piece.singer ?? other.singer) == voice && (lineIndex != row || wordIndex != word) {
                    consider(onset: piece.start, end: piece.hasTiming ? piece.end : nil)
                }
            }
            if start >= time { return time }
        }
        return awaitingEnd ? time : start
    }

    private func markWord(_ id: UUID) {
        guard let line = document.lines.firstIndex(where: { $0.id == id }) else { return }
        var words = document.lines[line].words
        guard let index = nextCapture(in: words) else { return }
        let ending = words[index].awaitsEnd
        let edge: Boundary = ending ? .end : .start
        let input = timingInput(source: "touch")
        let mark = markedPieceTime(edge, row: line, word: index, position: input.position)
        guard setBoundary(edge, at: mark, index: index, words: &words, exact: true) else {
            logTimingMark(edge, row: line, word: index, requested: mark, input: input, applied: false)
            notice = "Move the playhead between the neighboring piece times."
            return
        }
        recordEdit()
        let next = index + 1
        if ending, words.indices.contains(next), !words[next].hasOnset,
           setBoundary(.start, at: mark, index: next, words: &words, exact: true) {
            selectedWord = next
        } else {
            selectedWord = index
        }
        replaceWords(words, line: line)
        logTimingMark(edge, row: line, word: index, requested: mark, input: input, applied: true,
                      next: selectedWord == next ? (line, next) : nil)
    }

    private var calibrationTrace: ((String, [String: String]) -> Void)? {
        guard session.preferences.values.collectLyricDiagnostics else { return nil }
        return { status, details in session.recordDiagnostic("Tap calibration", status, details: details) }
    }

    private func logTimingMark(_ edge: Boundary, row: Int, word: Int?, requested: TimeInterval, input: TimingInput,
                               applied: Bool, next: (row: Int, word: Int)? = nil) {
        guard session.preferences.values.collectLyricDiagnostics else { return }
        let milliseconds = CreatorTimingTrace.milliseconds
        let line = document.lines[row]
        var details = [
            "input": input.source, "boundary": edge == .start ? "start" : "end", "line": String(row + 1),
            "inputUptimeMs": milliseconds(input.uptime), "handlerDelayMs": milliseconds(input.handlerDelay),
            "playheadMs": milliseconds(input.playhead), "correctedPlayheadMs": milliseconds(input.position),
            "positionMs": milliseconds(requested), "tapOffsetMs": String(tapOffset),
            "lyricOffsetMs": milliseconds(document.offset), "mode": timingMode.rawValue,
            "audio": useLocalAudio ? (audio.previewing ? "audition" : "local") : "spotify"
        ]
        if let word {
            let piece = line.words[word]
            details["piece"] = String(word + 1)
            if piece.hasOnset { details["savedStartMs"] = milliseconds(piece.start) }
            if piece.hasTiming { details["savedEndMs"] = milliseconds(piece.end) }
        } else {
            details["savedStartMs"] = milliseconds(line.start)
            details["savedEndMs"] = milliseconds(line.end)
        }
        if let next {
            let piece = document.lines[next.row].words[next.word]
            if piece.hasOnset { details["nextStartMs"] = milliseconds(piece.start) }
        }
        session.recordDiagnostic("Creator", applied ? "Timing mark applied" : "Timing mark rejected", details: details)
    }

    private func wordTime(_ line: LyricLine, index: Int, boundary: Boundary) -> Binding<Double> {
        Binding(get: {
            let current = document.lines.first { $0.id == line.id } ?? line
            let word = current.words.indices.contains(index) ? current.words[index] : line.words[index]
            return boundary == .start || !word.hasTiming ? word.start : word.end
        }, set: { editWordTime(line.id, index: index, boundary: boundary, value: $0, exact: false) })
    }

    private func editWordTime(_ id: UUID, index: Int, boundary: Boundary, value: Double, exact: Bool) {
        guard let line = document.lines.firstIndex(where: { $0.id == id }),
              document.lines[line].words.indices.contains(index) else { return }
        var words = document.lines[line].words
        guard setBoundary(boundary, at: value, index: index, words: &words, exact: exact) else {
            notice = "Choose a valid time between the neighboring pieces."
            return
        }
        guard words != document.lines[line].words else { return }
        recordEdit()
        replaceWords(words, line: line)
    }

    private func setBoundary(_ boundary: Boundary, at value: Double, index: Int,
                             words: inout [LyricWord], exact: Bool) -> Bool {
        guard value.isFinite else { return false }
        let minimum = Self.minimumSpan
        let preceding = words.prefix(index).filter(\.hasOnset)
        let lower = preceding.map { $0.hasTiming ? $0.end : $0.start + minimum }.max() ?? 0
        let following = words.dropFirst(index + 1).filter(\.hasOnset)
        let upper = min(timingLimit, following.map(\.start).min() ?? timingLimit)
        guard upper - lower >= minimum - 1e-9 else { return false }
        let lastStart = max(lower, upper - minimum)
        var word = words[index]

        let range: ClosedRange<Double>
        switch boundary {
        case .start:
            if word.hasTiming {
                word.end = min(max(word.end, lower + minimum), upper)
                range = lower...max(lower, word.end - minimum)
            } else {
                range = lower...lastStart
                word.end = -1
            }
        case .end:
            word.start = min(max(word.hasOnset ? word.start : lower, lower), lastStart)
            range = min(word.start + minimum, upper)...upper
        }
        if exact, value < range.lowerBound - 1e-9 || value > range.upperBound + 1e-9 { return false }
        let time = min(max(value, range.lowerBound), range.upperBound)
        switch boundary {
        case .start: word.start = time
        case .end: word.end = time
        }
        words[index] = word
        return true
    }

    private func clearWordTimes(_ id: UUID, index: Int? = nil) {
        guard let line = document.lines.firstIndex(where: { $0.id == id }) else { return }
        var words = document.lines[line].words
        let indexes = index.map { [$0] } ?? Array(words.indices)
        for i in indexes where words.indices.contains(i) {
            words[i].start = 0
            words[i].end = 0
        }
        guard words != document.lines[line].words else { return }
        recordEdit()
        selectedWord = index ?? words.indices.first
        replaceWords(words, line: line)
    }

    private func replaceWords(_ words: [LyricWord], line index: Int) {
        var line = document.lines[index]
        let known = words.filter(\.hasOnset)
        if let first = known.map(\.start).min() {
            if line.start > first || line.end <= line.start { line.start = first }
            if let last = known.filter(\.hasTiming).map(\.end).max() {
                line.end = max(line.end, last)
            }
        }
        if let reading = line.romanizedWords {
            let original = line.words
            if original.map(\.text) == words.map(\.text) {
                line.romanizedWords = reading.map { piece in
                    guard piece.hasTiming, let word = original.firstIndex(where: {
                        $0.hasTiming && $0.start <= piece.start + 0.000_001 && $0.end >= piece.end - 0.000_001
                    }), words[word].hasTiming else { return piece }
                    let before = original[word]
                    let after = words[word]
                    let scale = (after.end - after.start) / (before.end - before.start)
                    var updated = piece
                    updated.start = after.start + max(0, piece.start - before.start) * scale
                    updated.end = min(after.end, after.start + (piece.end - before.start) * scale)
                    return updated
                }
            }
        }
        line.words = words
        document.lines[index] = line
        changed()
    }

    private func changed() {
        if document.lines.contains(where: { $0.words.contains(where: \.hasTiming) }) {
            document.timing = .word
        } else if document.lines.contains(where: { $0.start > 0 || $0.end > 0 }) {
            document.timing = .line
        } else {
            document.timing = .text
        }
        dirty = true
    }

    private var editSnapshot: EditSnapshot { EditSnapshot(document: document, line: selected, word: selectedWord) }

    private func recordEdit(typingIn line: UUID? = nil, field: AnyKeyPath? = nil) {
        clearPieceSelection()
        let time = ProcessInfo.processInfo.systemUptime
        let continued = line != nil && field != nil && typing.map {
            $0.line == line && $0.field == field && time - $0.time < 0.8
        } == true
        if !continued {
            undoEdits.append(editSnapshot)
            if undoEdits.count > Self.historyLimit { undoEdits.removeFirst() }
        }
        redoEdits.removeAll()
        if let line, let field { typing = TypingEdit(line: line, field: field, time: time) }
        else { typing = nil }
    }

    private func undoEdit() {
        guard let previous = undoEdits.popLast() else { return }
        redoEdits.append(editSnapshot)
        restoreEdit(previous)
    }

    private func redoEdit() {
        guard let next = redoEdits.popLast() else { return }
        undoEdits.append(editSnapshot)
        restoreEdit(next)
    }

    private func restoreEdit(_ snapshot: EditSnapshot) {
        clearPieceSelection()
        document = snapshot.document
        let line = document.lines.first { $0.id == snapshot.line }
        select(line)
        if let word = snapshot.word, line?.words.indices.contains(word) == true { selectedWord = word }
        dirty = true
    }

    private func hasUnfinishedTiming(_ line: LyricLine) -> Bool {
        line.words.contains(where: \.hasOnset) && line.words.contains { !$0.hasTiming }
    }

    private func outputDocument() -> LyricDocument? {
        if let line = document.lines.first(where: hasUnfinishedTiming) {
            select(line)
            notice = "Finish timing “\(line.text.prefix(80))” or reset its word timing to keep only line timing."
            return nil
        }
        return prepared()
    }

    private func prepared() -> LyricDocument {
        var result = documentWithSongwriters
        if result.includeSpotifyMetadata != false, !spotifyMetadata.isEmpty {
            result.ttmlMetadata = TTMLMetadataField.mergingSpotifyFields(spotifyMetadata, into: result.ttmlMetadata ?? [])
        }
        result.lines = result.lines.map { line in
            var line = line
            if line.words.contains(where: \.hasTiming) {
                line.words = line.words.map { word in
                    guard !word.hasTiming else { return word }
                    return LyricWord(text: word.text, start: 0, end: 0, singer: word.singer)
                }
            } else {
                line.words.removeAll()
            }
            return line
        }
        if result.timing == .word, !result.lines.contains(where: { !$0.words.isEmpty }) { result.timing = .line }
        result.source = .local
        result.spotifyURI = song?.spotifyID == nil ? result.spotifyURI : song?.uri
        result.isrc = song?.recordingCode ?? result.isrc
        return result.prepared(for: duration)
    }

    @discardableResult
    private func saveDraft(checkpoint: Bool = false) -> Bool {
        guard review == nil else { return true }
        guard let song else { return true }
        let currentIsSaved = checkpoint && session.library.drafts(for: song).first?.document == document
        guard dirty || currentIsSaved else { return true }
        do {
            try session.library.saveDraft(document, for: song, checkpoint: checkpoint)
            dirty = false
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }

    private func useForSong() {
        guard let song, let result = outputDocument() else { return }
        do {
            try session.library.saveLyrics(result, for: song)
            saveDraft()
            session.localLyricsChanged()
            notice = "Saved for \(song.title)."
        } catch { notice = error.localizedDescription }
    }

    private func previewOnStage() {
        guard let song, matchesHost, saveDraft() else { return }
        do {
            try session.previewDraft(prepared(), for: song)
            dismiss()
        } catch { notice = error.localizedDescription }
    }

    private func readFile(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            if importAudio {
                loadingAudio = true
                defer { loadingAudio = false }
                try await audio.load(url)
                activeTake = nil
                useLocalAudio = true
            } else {
                let data = try externalData(url, maxBytes: LyricFiles.byteLimit)
                replace(with: try LyricFiles.parse(data, duration: duration, filename: url.lastPathComponent))
            }
        } catch { notice = error.localizedDescription }
    }

    private var exportFilename: String {
        let title = song?.title ?? "Timed Lyrics"
        return exportFormat.map { "\(title).\($0.rawValue)" } ?? title
    }

    private func exportLyrics(as format: TimedLyricFormat? = nil) {
        guard let result = outputDocument() else { return }
        let text: String
        if let format {
            guard let formatted = format.write(result) else {
                notice = "No timed lyrics can be exported as \(format.title)."
                return
            }
            text = formatted
        } else {
            text = LyricFiles.ttml(result, song: song, preferDocumentMetadata: true)
        }
        exportFormat = format
        export = LyssnaFile(Data(text.utf8))
        showExport = true
    }

    private func togglePlayback() {
        if useLocalAudio { audio.toggle() }
        else if matchesHost, !session.playback.command(.toggle) { notice = "Spotify playback control is unavailable." }
    }

    private func seek(_ position: Double) {
        if useLocalAudio {
            audio.seek(position - audioOffset)
            audioSeekRevision &+= 1
        } else if matchesHost {
            if session.playback.seek(position) { audioSeekRevision &+= 1 }
            else { notice = "Spotify seeking is unavailable." }
        }
    }

    private func startCapture() {
        guard let song, matchesHost, session.playback.playing, !capture.isActive, !session.autoCapture.isActive else { return }
        useLocalAudio = false
        audio.pause()
        Task {
            guard !session.autoCapture.isActive else { return }
            do {
                try await capture.start(for: song) {
                    matchesHost && session.playback.playing ? session.playback.elapsed : nil
                }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func finishCapture(play: Bool) {
        guard capture.phase == .recording else { return }
        Task {
            do {
                guard let take = try await capture.finish(), let song else { return }
                takes = CreatorTake.takes(for: song)
                if play {
                    if matchesHost, session.playback.playing { _ = session.playback.command(.toggle) }
                    openTake(take)
                }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func skipRecordingGap(_ coverage: CreatorRecordingCoverage) {
        guard matchesHost, !session.playback.narrating,
              let target = coverage.nextMissing(after: session.playback.elapsed) else { return }
        if session.playback.seek(target) {
            audio.pause()
            useLocalAudio = false
            audioSeekRevision &+= 1
        } else {
            notice = "Spotify couldn’t seek to the unrecorded section."
        }
    }

    private func replayRecording(_ coverage: CreatorRecordingCoverage) {
        guard !loadingAudio, !capture.isActive else { return }
        let position = useLocalAudio && activeTake != nil ? elapsed : matchesHost ? session.playback.elapsed : 0
        let plan = coverage.replayPlan(at: position)
        guard let start = plan.first?.range.lowerBound, let end = plan.last?.range.upperBound else { return }
        let combined = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        loadingAudio = true
        replayTask = Task {
            defer {
                loadingAudio = false
                replayTask = nil
                try? FileManager.default.removeItem(at: combined)
            }
            do {
                try await CreatorRecordingCoverage.writePCM(plan, to: combined)
                try Task.checkCancellation()
                try await audio.load(combined, name: "Recorded section", recorded: true)
                if Task.isCancelled { audio.close(); return }
                if matchesHost, session.playback.playing { _ = session.playback.command(.toggle) }
                activeTake = CreatorTake(url: combined, offset: start)
                useLocalAudio = true
                spectrogram = true
                audio.seek((start..<end).contains(position) ? position - start : 0)
                audioSeekRevision &+= 1
                audio.toggle()
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    private func openTake(_ take: CreatorTake) {
        guard !loadingAudio else { return }
        loadingAudio = true
        Task {
            defer { loadingAudio = false }
            do {
                try await audio.load(take.url, recorded: true)
                activeTake = take
                useLocalAudio = true
                spectrogram = true
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func removeTake(_ take: CreatorTake) {
        if let error = session.autoCapture.removeSavedTakes([take]).first {
            notice = error.localizedDescription
            return
        }
        takes.removeAll { $0.id == take.id }
        if activeTake == take {
            audio.close()
            activeTake = nil
            useLocalAudio = false
        }
    }

    private func send(as delegation: LyssnaDelegation?, includeCover: Bool = false) {
        guard let song, !submitting, let result = outputDocument() else { return }
        let cover = includeCover ? LocalArtwork.shared.submissionPNG(for: song) : nil
        if includeCover && cover == nil {
            notice = "The embedded cover is unavailable. Try again after Spotify loads it."
            return
        }
        saveDraft()
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let response = try await session.service.submit(result, for: song, coverPNG: cover, as: delegation,
                                                                confirmFirstUpload: { await firstUpload.confirm() })
                uploadNotice = SubmissionNotice(message: response.message, celebrate: response.approved)
                if response.approved { session.reload(clearSavedLookups: true) }
            } catch is CancellationError {
                return
            } catch { notice = error.localizedDescription }
        }
    }
}

private extension LyricWord {
    // A negative end keeps an onset at zero distinct from an unmarked draft piece.
    var awaitsEnd: Bool { start.isFinite && start >= 0 && (end == -1 || (end == 0 && start > 0)) }
    var hasOnset: Bool { hasTiming || awaitsEnd }

    var timingDescription: String {
        if hasTiming { return String(format: "%.3f–%.3f s", start, end) }
        if awaitsEnd { return String(format: "Starts at %.3f s", start) }
        return "Untimed"
    }
}
