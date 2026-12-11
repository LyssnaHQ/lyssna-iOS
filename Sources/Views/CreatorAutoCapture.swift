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
    @ObservationIgnored var refreshPlayback: (() -> Void)?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var appObserver: NSObjectProtocol?
    @ObservationIgnored private var stopRequested = false
    @ObservationIgnored private var editorCount = 0
    @ObservationIgnored private var pass: Pass?
    @ObservationIgnored private let router = AutoTakeRouter()
    @ObservationIgnored private var spectrumViewers = 0

    private struct Pass {
        let song: Song
        let playbackID: String?
        let position: TimeInterval
        let clock: TimeInterval
        let writer: TakeWriter
        var reportedPosition: TimeInterval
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

    func start(unless manualCapture: CreatorCapture) async {
        guard phase == .idle, refreshPlayback != nil, !manualCapture.isActive else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable, !recorder.isRecording else {
            notice = "Spotify audio capture is unavailable."
            return
        }
        phase = .starting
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
        if editorCount > 0, pass != nil { rotate(to: nil) }
    }

    func receive(song: Song?, position: TimeInterval, rate: Double, playbackID: String?) {
        guard phase == .listening else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard editorCount == 0, let song, abs(rate - 1) < 0.03, position.isFinite, position >= 0,
              song.duration <= 0 || position < song.duration else {
            if pass != nil { rotate(to: nil) }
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

    private func rotate(to next: Pass?) {
        let previous = pass
        pass = next
        recordingSong = next?.song
        router.replace(next?.writer, at: next?.clock)
        guard let previous else { return }
        guard previous.writer.hasAudio else { previous.writer.cancel(); return }
        savingCount += 1
        Task {
            defer { savingCount -= 1 }
            do {
                let (file, firstSampleClock) = try await previous.writer.finish()
                defer { try? FileManager.default.removeItem(at: file) }
                let offset = previous.position + max(0, firstSampleClock - previous.clock)
                _ = try CreatorTake.save(file, for: previous.song, offset: offset)
                savedRevision &+= 1
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func reset() {
        if let appObserver { NotificationCenter.default.removeObserver(appObserver) }
        appObserver = nil
        stopRequested = false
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
                        Task { await capture.start(unless: session.creatorCapture) }
                    }
                        .disabled(session.creatorCapture.isActive || capture.refreshPlayback == nil)
                case .starting:
                    ProgressView("Waiting for audio capture")
                    Button("Cancel", role: .cancel) { Task { await capture.stop() } }
                case .listening:
                    Button("Stop Auto Record", systemImage: "stop.circle") { Task { await capture.stop() } }
                    if capture.recordingSong == nil { Text("Waiting for Spotify playback").foregroundStyle(.secondary) }
                case .stopping:
                    ProgressView("Ending audio capture")
                }
                if capture.savingCount > 0 { ProgressView("Saving recordings") }
                if let notice = capture.notice { Text(notice).foregroundStyle(.secondary) }
            } footer: {
                Text("Auto Record saves Spotify app audio for each song while Spotify is open. Open Creator to replay saved takes.")
            }
            if let coverage, !coverage.ranges.isEmpty {
                LyssnaSection("Current song") {
                    CreatorRecordingMeter(coverage: coverage)
                    if coverage.nextMissing(after: 0) != nil {
                        Button("Skip to unrecorded audio", systemImage: "forward.end") {
                            if let target = coverage.nextMissing(after: session.playback.elapsed) {
                                _ = session.playback.seek(target)
                            }
                        }
                        .disabled(session.playback.narrating || session.playback.seekAction == nil)
                    }
                }
            }
        }
        .lyssnaPage("Auto Record", close: close)
        .task(id: request) {
            coverage = nil
            guard let song = request.song else { return }
            let scan = Task.detached(priority: .utility) {
                CreatorRecordingCoverage(takes: CreatorTake.takes(for: song), duration: song.duration)
            }
            let result = await withTaskCancellationHandler {
                await scan.value
            } onCancel: {
                scan.cancel()
            }
            if !Task.isCancelled { coverage = result }
        }
    }
}
