import AVFoundation
import CryptoKit
import Observation
import ReplayKit

struct CreatorTake: Equatable, Identifiable, Sendable {
    var url: URL
    var offset: TimeInterval

    var id: URL { url }
    var size: Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
    var date: Date {
        let name = url.lastPathComponent.split(separator: "_").first.flatMap { Double($0) } ?? 0
        return Date(timeIntervalSince1970: name / 1_000)
    }

    static func directory(for song: Song) -> URL {
        let key = SHA256.hash(data: Data(song.uri.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: key, directoryHint: .isDirectory)
    }

    static var root: URL {
        URL.applicationSupportDirectory.appending(path: "Lyssna/Recordings", directoryHint: .isDirectory)
    }

    static func takes(for song: Song) -> [CreatorTake] {
        takes(in: directory(for: song))
    }

    static func takes(in directory: URL) -> [CreatorTake] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                         includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return files.compactMap { url -> CreatorTake? in
            let fields = url.deletingPathExtension().lastPathComponent.split(separator: "_")
            guard url.pathExtension == "m4a", fields.count == 2,
                  let timestamp = Int64(fields[0]), timestamp > 0, let offset = Int(fields[1]), offset >= 0 else { return nil }
            return CreatorTake(url: url, offset: Double(offset) / 1_000)
        }.sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    static func storage() -> [(song: Song?, take: CreatorTake)] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                         options: .skipsHiddenFiles)) ?? []
        return folders.flatMap { folder -> [(song: Song?, take: CreatorTake)] in
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [] }
            let data = try? Data(contentsOf: folder.appending(path: "Song.json"))
            let song = data.flatMap { try? JSONDecoder().decode(Song.self, from: $0) }
            return takes(in: folder).map { (song: song, take: $0) }
        }.sorted { $0.take.date > $1.take.date }
    }

    static func save(_ file: URL, for song: Song, offset: TimeInterval) throws -> CreatorTake {
        let folder = directory(for: song)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(song).write(to: folder.appending(path: "Song.json"), options: .atomic)
        let start = Int(max(0, min(offset, 604_800)) * 1_000)
        var clock = Int64((Date().timeIntervalSince1970 * 1_000).rounded())
        func path() -> URL { folder.appending(path: "\(clock)_\(start).m4a") }
        while manager.fileExists(atPath: path().path) { clock += 1 }
        let target = path()
        try manager.moveItem(at: file, to: target)
        return CreatorTake(url: target, offset: Double(start) / 1_000)
    }
}

@MainActor @Observable final class CreatorCapture {
    enum Phase: Equatable { case idle, starting, recording, stopping }

    private(set) var phase = Phase.idle
    private(set) var failure: String?
    private var writer: TakeWriter?
    private var song: Song?
    private var startOffset: TimeInterval = 0
    private var startClock: TimeInterval = 0
    private var discardOnStart = false
    @ObservationIgnored private var spectrum: CreatorLiveSpectrum?

    var available: Bool { RPScreenRecorder.shared().isAvailable }
    var isActive: Bool { phase != .idle }

    func start(for song: Song, position: @escaping @MainActor () -> TimeInterval?) async throws {
        guard !isActive else { return }
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable, !recorder.isRecording else {
            throw LyricsServiceError.unavailable("Audio capture is unavailable. Stop other screen recordings and try again.")
        }
        guard position() != nil else { throw LyricsServiceError.unavailable("Start Spotify playback before recording.") }
        let writer = TakeWriter()
        let spectrum = CreatorLiveSpectrum()
        self.writer = writer
        self.spectrum = spectrum
        self.song = song
        failure = nil
        phase = .starting
        discardOnStart = false
        recorder.isMicrophoneEnabled = false

        do {
            try await withCheckedThrowingContinuation { (started: CheckedContinuation<Void, any Error>) in
                recorder.startCapture(handler: { [weak self] buffer, kind, error in
                    if let error {
                        let message = error.localizedDescription
                        Task { @MainActor in
                            guard self?.writer === writer else { return }
                            self?.failure = message
                        }
                    } else if kind == .audioApp {
                        let time = ProcessInfo.processInfo.systemUptime
                        writer.append(buffer, receivedAt: time)
                        spectrum.receive(buffer, at: time)
                    }
                }, completionHandler: { error in
                    if let error { started.resume(throwing: error) }
                    else { started.resume() }
                })
            }
            guard !discardOnStart, !Task.isCancelled, let offset = position() else {
                phase = .stopping
                await Self.stopSystemCapture()
                writer.cancel()
                reset()
                return
            }
            startOffset = offset
            startClock = ProcessInfo.processInfo.systemUptime
            writer.begin()
            phase = .recording
        } catch {
            writer.cancel()
            reset()
            throw error
        }
    }

    func follows(_ position: TimeInterval) -> Bool {
        guard phase == .recording else { return true }
        let elapsed = ProcessInfo.processInfo.systemUptime - startClock
        return elapsed < 2_700 && abs(startOffset + elapsed - position) < 0.8
    }

    func liveFrames() -> [CreatorLiveSpectrum.Frame] {
        guard phase == .recording, let spectrum else { return [] }
        return spectrum.snapshot().compactMap { frame in
            guard frame.time >= startClock else { return nil }
            return .init(time: startOffset + frame.time - startClock, peak: frame.peak, bands: frame.bands, voice: frame.voice)
        }
    }

    func assistedTime(_ target: TimeInterval, ending: Bool, settings: CreatorTimingAssistance) -> TimeInterval? {
        guard settings.softness < 100 else { return nil }
        let frames = liveFrames().filter { abs($0.time - target) <= 0.16 }
        let direction = ending ? -1.0 : 1.0
        let precision = 0.1 + 0.4 * settings.accuracy / 100
        let strength = 1 - settings.softness / 100
        func energy(_ frame: CreatorLiveSpectrum.Frame) -> Double {
            Double(frame.voice.prefix(30).reduce(0, +)) / 30
        }
        let edges = zip(frames, frames.dropFirst()).compactMap { before, after -> (time: TimeInterval, score: Double)? in
            guard after.time - before.time <= 0.12 else { return nil }
            let time = (before.time + after.time) / 2
            let score = direction * (energy(after) - energy(before)) - abs(time - target) * 120 * precision
            return score > 2 ? (time, score) : nil
        }
        guard let best = edges.max(by: { $0.score < $1.score }) else { return nil }
        return max(0, target + (best.time - target) * strength)
    }

    func finish() async throws -> CreatorTake? {
        guard phase == .recording, let writer, let song else { return nil }
        phase = .stopping
        defer { reset() }
        await Self.stopSystemCapture()
        let (file, firstSampleClock) = try await writer.finish()
        defer { try? FileManager.default.removeItem(at: file) }
        let firstSampleOffset = startOffset + max(0, firstSampleClock - startClock)
        return try CreatorTake.save(file, for: song, offset: firstSampleOffset)
    }

    func cancel() async {
        switch phase {
        case .idle, .stopping: return
        case .starting:
            discardOnStart = true
            return
        case .recording:
            phase = .stopping
            await Self.stopSystemCapture()
            writer?.cancel()
            reset()
        }
    }

    static func stopSystemCapture() async {
        await withCheckedContinuation { (stopped: CheckedContinuation<Void, Never>) in
            RPScreenRecorder.shared().stopCapture { _ in stopped.resume() }
        }
    }

    private func reset() {
        writer = nil
        song = nil
        spectrum = nil
        phase = .idle
        discardOnStart = false
    }
}

final class TakeWriter: @unchecked Sendable {
    // AVAssetWriter and every buffer append are confined to this queue.
    private let queue = DispatchQueue(label: "org.lyssna.creator.audio")
    private let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var accepting = false
    private var error: (any Error)?
    private var firstSampleClock: TimeInterval?

    func begin() { queue.sync { accepting = true } }

    func append(_ sample: CMSampleBuffer, receivedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        queue.sync {
            guard accepting, error == nil, CMSampleBufferDataIsReady(sample) else { return }
            do {
                if writer == nil { try configure(sample) }
                if let input, input.isReadyForMoreMediaData {
                    guard input.append(sample) else { throw writer?.error ?? CocoaError(.fileWriteUnknown) }
                    if firstSampleClock == nil { firstSampleClock = receivedAt }
                }
            } catch {
                self.error = error
            }
        }
    }

    var hasAudio: Bool { queue.sync { firstSampleClock != nil } }

    private func configure(_ sample: CMSampleBuffer) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) else { throw CocoaError(.fileReadCorruptFile) }
        let writer = try AVAssetWriter(outputURL: file, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: description.pointee.mSampleRate,
            AVNumberOfChannelsKey: description.pointee.mChannelsPerFrame,
            AVEncoderBitRateKey: 128_000
        ], sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
        self.writer = writer
        self.input = input
    }

    func cancel() {
        queue.sync {
            accepting = false
            writer?.cancelWriting()
            try? FileManager.default.removeItem(at: file)
        }
    }

    func finish() async throws -> (URL, TimeInterval) {
        try await withCheckedThrowingContinuation { finished in
            queue.async {
                self.accepting = false
                guard self.error == nil, let writer = self.writer, writer.status == .writing,
                      let firstSampleClock = self.firstSampleClock else {
                    self.writer?.cancelWriting()
                    try? FileManager.default.removeItem(at: self.file)
                    finished.resume(throwing: self.error ??
                        LyricsServiceError.unavailable("Spotify didn’t provide any recordable audio."))
                    return
                }
                self.input?.markAsFinished()
                writer.finishWriting {
                    if writer.status == .completed {
                        finished.resume(returning: (self.file, firstSampleClock))
                    } else {
                        try? FileManager.default.removeItem(at: self.file)
                        finished.resume(throwing: writer.error ?? CocoaError(.fileWriteUnknown))
                    }
                }
            }
        }
    }
}
