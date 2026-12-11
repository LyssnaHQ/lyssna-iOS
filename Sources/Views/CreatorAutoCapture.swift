import AVFoundation
import Observation
import ReplayKit
import SwiftUI
import UIKit

@MainActor @Observable final class CreatorAutoCapture {
    enum Phase { case idle, starting, listening, stopping }

    private(set) var phase = Phase.idle
    private(set) var recordingSong: Song?
    private(set) var savedRevision = 0
    private(set) var savingCount = 0
    private(set) var notice: String?
    private(set) var awaitingRestart = false
    private(set) var skipComplete = false
    @ObservationIgnored var refreshPlayback: (() -> Void)?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var appObserver: NSObjectProtocol?
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var editorCount = 0
    @ObservationIgnored private var localAudioEditors = 0
    @ObservationIgnored private var pass: Pass?
    @ObservationIgnored private let router = AutoTakeRouter()
    @ObservationIgnored private var spectrumViewers = 0
    @ObservationIgnored private weak var playback: Playback?
    @ObservationIgnored private var coverageTask: Task<Void, Never>?
    @ObservationIgnored private var coverageSong: CoverageSong?
    @ObservationIgnored private var completeOnArrival = false
    @ObservationIgnored private var skippedSongs = Set<String>()
    @ObservationIgnored private var skipContext: String?
    @ObservationIgnored private var deletedPlaythrough: DeletedPlaythrough?
    @ObservationIgnored private var pendingSaves = [UUID: String]()

    private struct CoverageSong: Equatable {
        let uri: String
        let duration: TimeInterval
    }

    private struct Pass {
        let song: Song
        let playbackID: String?
        let position: TimeInterval
        let clock: TimeInterval
        let writer: TakeWriter
        var reportedPosition: TimeInterval
    }

    private struct DeletedPlaythrough {
        let uri: String
        let playbackID: String?
        var position: TimeInterval
        var restartDeadline: TimeInterval = 0
    }

    var isActive: Bool { phase != .idle }

    func setSpectrumVisible(_ visible: Bool) {
        spectrumViewers = max(0, spectrumViewers + (visible ? 1 : -1))
        router.setSpectrumEnabled(spectrumViewers > 0)
    }

    func latestSpectrum(for uri: String, now: TimeInterval) -> [Float]? {
        guard phase == .listening, recordingSong?.uri == uri, let frame = router.latestSpectrum(),
              now - frame.time < 0.8 else { return nil }
        return frame.bands
    }

    func liveFrames(for uri: String) -> [CreatorLiveSpectrum.Frame] {
        guard phase == .listening, let pass, pass.song.uri == uri else { return [] }
        return router.spectrumFrames(from: pass.clock, position: pass.position)
    }

    func start(playback: Playback, unless manualCapture: CreatorCapture) async {
        guard phase == .idle, refreshPlayback != nil, !manualCapture.isActive else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable, !recorder.isRecording else {
            notice = "Spotify audio capture is unavailable."
            return
        }
        phase = .starting
        self.playback = playback
        notice = nil
        stopRequested = false
        recorder.isMicrophoneEnabled = false
        appObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.stop() }
        }
        let router = router
        do {
            try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, any Error>) in
                recorder.startCapture(handler: { [weak self] sample, kind, error in
                    if let error {
                        let message = error.localizedDescription
                        Task { @MainActor in
                            guard let self, self.isActive else { return }
                            self.notice = message
                            await self.stop()
                        }
                    } else if kind == .audioApp {
                        router.receive(sample)
                    }
                }, completionHandler: { error in
                    if let error { started.resume(throwing: error) }
                    else { started.resume() }
                })
            }
            phase = .listening
            if stopRequested || Task.isCancelled {
                await stop()
                return
            }
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, self.phase == .listening else { return }
                    self.refreshPlayback?()
                    try? await Task.sleep(for: .milliseconds(225))
                }
            }
        } catch {
            notice = error.localizedDescription
            reset()
        }
    }

    func stop() async {
        if phase == .starting { stopRequested = true; return }
        guard phase == .listening else { return }
        phase = .stopping
        heartbeat?.cancel()
        heartbeat = nil
        rotate(to: nil)
        await CreatorCapture.stopSystemCapture()
        reset()
    }

    func setEditorActive(_ active: Bool) {
        editorCount = max(0, editorCount + (active ? 1 : -1))
        if editorCount == (active ? 1 : 0) {
            skippedSongs.removeAll()
            if !active, phase == .listening { refreshPlayback?() }
        }
    }

    func setEditorLocalAudio(_ active: Bool) {
        localAudioEditors = max(0, localAudioEditors + (active ? 1 : -1))
        if localAudioEditors > 0, pass != nil { rotate(to: nil) }
    }

    func setSkipComplete(_ enabled: Bool) {
        guard phase == .listening, skipComplete != enabled else { return }
        skipComplete = enabled
        skippedSongs.removeAll()
        if enabled, editorCount == 0 { refreshPlayback?() }
    }

    func receive(song: Song?, position: TimeInterval, rate: Double, playbackID: String?) {
        guard phase == .listening else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let song, var deleted = deletedPlaythrough {
            let newPlayback = playbackID != nil && deleted.playbackID != nil && playbackID != deleted.playbackID
            let rewound = (0..<0.4).contains(position) && (position + 0.065 < deleted.position || now < deleted.restartDeadline)
            if deleted.uri != song.uri || newPlayback || rewound {
                clearDeletedPlaythrough()
            } else {
                if position.isFinite { deleted.position = position }
                deletedPlaythrough = deleted
                return
            }
        }
        guard localAudioEditors == 0, let song, abs(rate - 1) < 0.03, position.isFinite, position >= 0,
              song.duration <= 0 || position < song.duration else {
            if pass != nil { rotate(to: nil) }
            return
        }
        let target = CoverageSong(uri: song.uri, duration: song.duration)
        if coverageSong != target { checkCoverage(for: song, target: target) }
        if completeOnArrival {
            skipSavedSong(song, playbackID: playbackID)
            return
        }
        let current = pass.flatMap { $0.song.uri == song.uri && $0.playbackID == playbackID ? $0 : nil }
        let unchanged = current?.reportedPosition == position
        let predicted = current.map { $0.position + now - $0.clock } ?? position
        if let current, now - current.clock < 2_700, unchanged || abs(predicted - position) < 0.35 {
            pass?.reportedPosition = position
            router.confirm(at: now)
        } else {
            let writer = TakeWriter()
            writer.begin()
            rotate(to: Pass(song: song, playbackID: playbackID, position: unchanged ? predicted : position,
                            clock: now, writer: writer, reportedPosition: position))
        }
    }

    func restartAfterDeletion() {
        guard let playback, deletedPlaythrough?.uri == playback.song?.uri, awaitingRestart else { return }
        deletedPlaythrough?.restartDeadline = ProcessInfo.processInfo.systemUptime + 1.5
        if !playback.seek(0) {
            deletedPlaythrough?.restartDeadline = 0
            notice = "Spotify couldn’t restart the song."
        }
    }

    func removeSavedTakes(_ takes: [CreatorTake]) -> [Error] {
        var errors = [Error]()
        var folders = Set<URL>()
        for take in takes {
            do {
                try FileManager.default.removeItem(at: take.url)
                folders.insert(take.url.deletingLastPathComponent())
            } catch {
                errors.append(error)
            }
        }
        guard !folders.isEmpty else { return errors }
        savedRevision &+= 1

        let emptied = Set(folders.filter { CreatorTake.takes(in: $0).isEmpty }.map(\.path))
        pendingSaves = pendingSaves.filter { !emptied.contains($0.value) }
        guard let playback, let song = playback.song else { return errors }
        let currentFolder = CreatorTake.directory(for: song).path
        guard folders.contains(where: { $0.path == currentFolder }) else { return errors }
        coverageTask?.cancel()
        coverageTask = nil
        coverageSong = nil
        completeOnArrival = false
        skippedSongs.remove(song.uri)
        if emptied.contains(currentFolder), phase == .listening || phase == .starting {
            deletedPlaythrough = DeletedPlaythrough(uri: song.uri, playbackID: playback.hostPlaybackID,
                                                     position: playback.elapsed)
            awaitingRestart = true
            if pass?.song.uri == song.uri { discardPass() }
        }
        return errors
    }

    private func clearDeletedPlaythrough() {
        deletedPlaythrough = nil
        awaitingRestart = false
    }

    private func discardPass() {
        let writer = pass?.writer
        pass = nil
        recordingSong = nil
        router.replace(nil, at: nil)
        writer?.cancel()
    }

    private func checkCoverage(for song: Song, target: CoverageSong) {
        coverageTask?.cancel()
        coverageSong = target
        completeOnArrival = false
        guard target.duration.isFinite, target.duration > 0 else { return }
        coverageTask = Task {
            let worker = Task.detached(priority: .utility) {
                CreatorRecordingCoverage(takes: CreatorTake.takes(for: song), duration: target.duration).percentage == 100
            }
            let complete = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, phase == .listening, coverageSong == target else { return }
            coverageTask = nil
            completeOnArrival = complete
            if complete, pass?.song.uri == target.uri {
                // This pass began while the saved coverage was loading.
                discardPass()
            } else if !complete {
                skippedSongs.removeAll()
            }
        }
    }

    private func skipSavedSong(_ song: Song, playbackID: String?) {
        guard editorCount == 0, skipComplete, let playback, playback.song?.uri == song.uri,
              playback.playing, !playback.narrating,
              playback.hostOptions?.repeatMode != .track,
              playbackID == nil || playback.hostPlaybackID == nil || playback.hostPlaybackID == playbackID else { return }
        if skipContext != playback.playlistURI {
            skipContext = playback.playlistURI
            skippedSongs.removeAll()
        }
        guard skippedSongs.insert(song.uri).inserted else { return }
        if !playback.command(.next) { notice = "Spotify couldn’t skip the saved song." }
    }

    private func rotate(to next: Pass?) {
        let previous = pass
        pass = next
        recordingSong = next?.song
        router.replace(next?.writer, at: next?.clock)
        guard let previous else { return }
        guard previous.writer.hasAudio else { previous.writer.cancel(); return }
        let save = UUID()
        pendingSaves[save] = CreatorTake.directory(for: previous.song).path
        savingCount += 1
        Task {
            defer {
                pendingSaves.removeValue(forKey: save)
                savingCount -= 1
            }
            do {
                let (file, firstSampleClock) = try await previous.writer.finish()
                defer { try? FileManager.default.removeItem(at: file) }
                guard pendingSaves[save] != nil else { return }
                let offset = previous.position + max(0, firstSampleClock - previous.clock)
                _ = try CreatorTake.save(file, for: previous.song, offset: offset)
                savedRevision &+= 1
            } catch {
                if pendingSaves[save] != nil { notice = error.localizedDescription }
            }
        }
    }

    private func reset() {
        if let appObserver { NotificationCenter.default.removeObserver(appObserver) }
        appObserver = nil
        stopRequested = false
        coverageTask?.cancel()
        coverageTask = nil
        coverageSong = nil
        completeOnArrival = false
        skipComplete = false
        skippedSongs.removeAll()
        skipContext = nil
        clearDeletedPlaythrough()
        playback = nil
        phase = .idle
    }
}

private final class AutoTakeRouter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.lyssna.creator.auto-audio")
    private var writer: TakeWriter?
    private var confirmedAt = 0.0
    private var pending = [(CMSampleBuffer, TimeInterval)]()
    private var spectrum: CreatorLiveSpectrum?

    func setSpectrumEnabled(_ enabled: Bool) {
        queue.sync {
            if enabled, spectrum == nil { spectrum = CreatorLiveSpectrum() }
            else if !enabled { spectrum = nil }
        }
    }

    func latestSpectrum() -> CreatorLiveSpectrum.Frame? {
        queue.sync { spectrum?.latest() }
    }

    func spectrumFrames(from clock: TimeInterval, position: TimeInterval) -> [CreatorLiveSpectrum.Frame] {
        queue.sync { spectrum?.snapshot(from: clock, position: position) ?? [] }
    }

    func receive(_ sample: CMSampleBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.sync {
            guard writer != nil, now - confirmedAt <= 0.85, pending.count < 128 else { return }
            // Wait for the next Spotify state check before assigning the buffer to a song.
            pending.append((sample, now))
        }
    }

    func confirm(at clock: TimeInterval) {
        queue.sync {
            if clock - confirmedAt <= 0.85 {
                for (sample, receivedAt) in pending {
                    writer?.append(sample, receivedAt: receivedAt)
                    spectrum?.receive(sample, at: receivedAt)
                }
            }
            pending.removeAll(keepingCapacity: true)
            confirmedAt = clock
        }
    }

    func replace(_ writer: TakeWriter?, at clock: TimeInterval?) {
        queue.sync {
            pending.removeAll(keepingCapacity: true)
            self.writer = writer
            if spectrum != nil { spectrum = CreatorLiveSpectrum() }
            confirmedAt = clock ?? 0
        }
    }
}

struct CreatorAutoRecordScreen: View {
    let session: LyssnaSession
    var close: (() -> Void)?
    @State private var coverage: CreatorRecordingCoverage?
    @State private var coveredSongURI: String?
    @State private var savedTakes = [CreatorTake]()
    @State private var prompt: LyssnaPrompt?
    @State private var audioExport: CreatorRecordingExport.Request?

    private struct CoverageRequest: Equatable {
        let song: Song?
        let savedRevision: Int
    }

    private var capture: CreatorAutoCapture { session.autoCapture }

    var body: some View {
        let request = CoverageRequest(song: session.playback.song, savedRevision: capture.savedRevision)
        LyssnaList {
            LyssnaSection {
                if let track = capture.recordingSong {
                    Label(track.displayName, systemImage: "record.circle")
                }
                switch capture.phase {
                case .idle:
                    Button("Start Auto Record", systemImage: "record.circle") {
                        Task { await capture.start(playback: session.playback, unless: session.creatorCapture) }
                    }
                        .disabled(session.creatorCapture.isActive || capture.refreshPlayback == nil)
                case .starting:
                    ProgressView("Waiting for audio capture")
                    Button("Cancel", role: .cancel) { Task { await capture.stop() } }
                case .listening:
                    Button("Stop Auto Record", systemImage: "stop.circle") { Task { await capture.stop() } }
                    Toggle("Skip fully saved songs", isOn: Binding(
                        get: { capture.skipComplete },
                        set: { capture.setSkipComplete($0) }
                    ))
                    if capture.awaitingRestart {
                        Button("Restart song to record again", systemImage: "backward.end") { capture.restartAfterDeletion() }
                            .disabled(session.playback.seekAction == nil || session.playback.narrating)
                    } else if capture.recordingSong == nil {
                        Text("Waiting for Spotify playback").foregroundStyle(.secondary)
                    }
                case .stopping:
                    ProgressView("Ending audio capture")
                }
                if capture.savingCount > 0 { ProgressView("Saving recordings") }
                if let notice = capture.notice { Text(notice).foregroundStyle(.secondary) }
            } footer: {
                Text("Auto Record saves Spotify app audio for each song while Spotify is open. Open Creator to replay saved takes.")
            }
            if let coverage, let song = request.song, coveredSongURI == song.uri, !coverage.ranges.isEmpty {
                LyssnaSection("Current song") {
                    CreatorRecordingMeter(coverage: coverage)
                    CreatorSectionExportMenu(coverage: coverage, song: song, position: { session.playback.elapsed }, request: $audioExport)
                    if coverage.nextMissing(after: 0) != nil {
                        Button("Skip to unrecorded audio", systemImage: "forward.end") {
                            if let target = coverage.nextMissing(after: session.playback.elapsed) {
                                _ = session.playback.seek(target)
                            }
                        }
                        .disabled(session.playback.narrating || session.playback.seekAction == nil)
                    }
                    if !savedTakes.isEmpty {
                        Button("Delete current song’s recordings", systemImage: "trash", role: .destructive) {
                            confirmDelete(savedTakes)
                        }
                    }
                }
            }
        }
        .lyssnaPage("Auto Record", close: close)
        .lyssnaPrompt(prompt) { prompt = nil }
        .modifier(CreatorRecordingExport(session: session, request: $audioExport))
        .task(id: request) {
            coverage = nil
            savedTakes = []
            guard let song = request.song else { return }
            let scan = Task.detached(priority: .utility) {
                let takes = CreatorTake.takes(for: song)
                return (takes, CreatorRecordingCoverage(takes: takes, duration: song.duration))
            }
            let result = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            if !Task.isCancelled {
                (savedTakes, coverage) = result
                coveredSongURI = song.uri
            }
        }
    }

    private func confirmDelete(_ takes: [CreatorTake]) {
        prompt = LyssnaPrompt(title: "Delete this song’s recordings?", button: "Delete", cancel: "Cancel", destructive: true) {
            let errors = capture.removeSavedTakes(takes)
            if let error = errors.first {
                prompt = LyssnaPrompt(title: "Couldn’t delete recordings", message: error.localizedDescription)
            }
        }
    }
}
