import AVFoundation
import AudioToolbox
import Observation
import SwiftUI

@MainActor @Observable final class EditorAudio: NSObject, AVAudioPlayerDelegate {
    private(set) var name: String?
    private(set) var playing = false
    private(set) var waveform: AudioAnalysis?
    private(set) var sourceVersion = 0
    private var player: AVAudioPlayer?
    private var copy: URL?
    private var timingFile: AVAudioFile?
    private var analysis: Task<AudioAnalysis?, Never>?
    private var preview: Preview?
    private var lastAudition: (clip: ClosedRange<TimeInterval>, endedAt: TimeInterval, rate: Double)?

    private struct Preview {
        let id: UUID
        let engine: AVAudioEngine
        let node: AVAudioPlayerNode
        let pitch: AVAudioUnitTimePitch
        let limiter: AVAudioUnitEffect
        let file: AVAudioFile
        let range: ClosedRange<TimeInterval>
        let audition: Bool
    }

    var duration: TimeInterval { player?.duration ?? 0 }
    var elapsed: TimeInterval {
        if let preview {
            guard let time = preview.node.lastRenderTime, let samples = preview.node.playerTime(forNodeTime: time),
                  samples.sampleRate > 0 else { return preview.range.lowerBound }
            return min(preview.range.upperBound, preview.range.lowerBound + max(0, Double(samples.sampleTime)) / samples.sampleRate)
        }
        return player?.currentTime ?? 0
    }

    func timingPosition(at uptime: TimeInterval) -> (time: TimeInterval, rate: Double) {
        let speed = Double(playbackRate)
        if let preview {
            guard let render = preview.node.lastRenderTime,
                  let samples = preview.node.playerTime(forNodeTime: render), samples.sampleRate > 0 else {
                return (preview.range.lowerBound, speed)
            }
            let played = Double(samples.sampleTime) / samples.sampleRate
            let fromRender = render.isHostTimeValid ? uptime - AVAudioTime.seconds(forHostTime: render.hostTime) : 0
            let point = preview.range.lowerBound + played + fromRender * speed
            return (min(preview.range.upperBound, max(preview.range.lowerBound, point)), speed)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastAudition, (0...1).contains(last.endedAt - uptime) {
            let point = last.clip.upperBound - (last.endedAt - uptime) * last.rate
            return (max(last.clip.lowerBound, point), last.rate)
        }
        let position = elapsed
        guard playing else { return (position, 0) }
        return (max(0, position - max(0, now - uptime) * speed), speed)
    }
    var loaded: Bool { player != nil }
    var previewing: Bool { preview?.audition == true }
    var playbackRate: Float { previewing ? 1 : rate }
    var sourceURL: URL? { copy }
    var repeats = false {
        didSet { player?.numberOfLoops = repeats ? -1 : 0 }
    }
    var rate: Float = 1 {
        didSet {
            player?.rate = rate
            if !previewing { preview?.pitch.rate = rate }
        }
    }
    private(set) var recorded = false
    var savedGain: Double = 0 {
        didSet {
            if recorded { updateGain() }
        }
    }

    private var playbackGain: Double { recorded ? min(24, max(0, savedGain.isFinite ? savedGain : 0)) : 2 }

    func load(_ source: URL, name displayName: String? = nil, recorded: Bool = false) async throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(source.pathExtension)
        do {
            try FileManager.default.copyItem(at: source, to: url)
            let next = try AVAudioPlayer(contentsOf: url)
            guard next.duration.isFinite, next.duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
            close()
            copy = url
            player = next
            self.recorded = recorded
            name = displayName ?? source.deletingPathExtension().lastPathComponent
            next.enableRate = true
            next.numberOfLoops = repeats ? -1 : 0
            next.rate = rate
            next.delegate = self
            next.prepareToPlay()
            let task = Task.detached(priority: .utility) { AudioAnalysis.read(url) }
            analysis = task
            let result = await task.value
            if copy == url { waveform = result }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func toggle() {
        lastAudition = nil
        if preview != nil { stopPreview(); return }
        guard let player else { return }
        if player.isPlaying { player.pause(); playing = false }
        else { resumePlayback() }
    }

    func pause() {
        lastAudition = nil
        stopPreview()
        player?.pause()
        playing = false
    }

    func seek(_ seconds: TimeInterval) {
        lastAudition = nil
        let resume = preview != nil && !previewing
        stopPreview()
        player?.currentTime = min(max(seconds, 0), duration)
        if resume { resumePlayback() }
    }

    func close() {
        lastAudition = nil
        stopPreview()
        player?.stop()
        player = nil
        recorded = false
        playing = false
        analysis?.cancel()
        analysis = nil
        name = nil
        waveform = nil
        if let copy { try? FileManager.default.removeItem(at: copy) }
        copy = nil
        timingFile = nil
        sourceVersion &+= 1
    }

    func playPreview(_ range: ClosedRange<TimeInterval>) throws {
        guard try playSegment(range, audition: true) else { throw CocoaError(.fileReadCorruptFile) }
    }

    private func resumePlayback() {
        guard let player else { return }
        let start = player.currentTime >= duration ? 0 : player.currentTime
        player.currentTime = start
        if playbackGain > 0, (try? playSegment(start...duration, audition: false)) == true { return }
        playing = player.play()
    }

    private func updateGain() {
        if let preview {
            setGain(on: preview.limiter)
        } else if player?.isPlaying == true, playbackGain > 0 {
            resumePlayback()
        }
    }

    private func setGain(on limiter: AVAudioUnitEffect) {
        AudioUnitSetParameter(limiter.audioUnit, AudioUnitParameterID(kLimiterParam_PreGain),
                              kAudioUnitScope_Global, 0, Float(playbackGain), 0)
    }

    @discardableResult
    private func playSegment(_ range: ClosedRange<TimeInterval>, audition: Bool) throws -> Bool {
        guard let copy, let player else { return false }
        pause()
        let file = try AVAudioFile(forReading: copy)
        let rate = file.processingFormat.sampleRate
        guard rate.isFinite, rate > 0, file.length > 0 else { return false }
        let start = min(file.length, AVAudioFramePosition(max(0, range.lowerBound) * rate))
        let end = min(file.length, AVAudioFramePosition(min(duration, range.upperBound) * rate))
        guard start < end, let count = AVAudioFrameCount(exactly: end - start) else { return false }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        ))
        pitch.rate = audition ? 1 : self.rate
        engine.attach(node)
        engine.attach(pitch)
        engine.attach(limiter)
        engine.connect(node, to: pitch, format: file.processingFormat)
        engine.connect(pitch, to: limiter, format: file.processingFormat)
        engine.connect(limiter, to: engine.mainMixerNode, format: file.processingFormat)
        setGain(on: limiter)
        try engine.start()
        let id = UUID()
        let clip = Double(start) / rate...Double(end) / rate
        preview = Preview(id: id, engine: engine, node: node, pitch: pitch, limiter: limiter, file: file,
                          range: clip, audition: audition)
        player.currentTime = clip.lowerBound
        node.scheduleSegment(file, startingFrame: start, frameCount: count, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.preview?.id == id else { return }
                if audition {
                    self.lastAudition = (clip, ProcessInfo.processInfo.systemUptime, Double(self.playbackRate))
                }
                self.stopPreview(position: clip.upperBound)
                if !audition, self.repeats {
                    self.player?.currentTime = 0
                    self.resumePlayback()
                }
            }
        }
        node.play()
        playing = true
        return true
    }

    private func stopPreview(position: TimeInterval? = nil) {
        guard let preview else { return }
        let point = position ?? elapsed
        self.preview = nil
        preview.node.stop()
        preview.engine.stop()
        player?.currentTime = point
        playing = false
    }

    func assistedTime(_ target: TimeInterval, ending: Bool, settings: CreatorTimingAssistance) -> TimeInterval? {
        guard let copy else { return nil }
        if timingFile == nil {
            timingFile = try? AVAudioFile(forReading: copy, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        guard let timingFile else { return nil }
        return settings.adjusted(target, ending: ending, file: timingFile)
    }

    func findTempos(near taps: CreatorBeatTapSequence.Estimate?) async throws -> [CreatorTempoAnalysis.Candidate] {
        guard let file = copy else { return [] }
        let version = sourceVersion
        let task = Task.detached(priority: .userInitiated) { try CreatorTempoAnalysis.read(file, near: taps) }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        guard sourceVersion == version else { return [] }
        return result
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            if self?.player === player { self?.playing = false }
        }
    }
}

struct AudioAnalysis: Sendable {
    var peaks: [Float]
    var bands: [[Float]]

    static func read(_ url: URL, range: ClosedRange<TimeInterval>? = nil, voice: Bool = false) -> AudioAnalysis? {
        let sampleCount = range == nil ? 1_024 : 2_048
        let columns = range == nil ? 108 : 240
        let rows = range == nil ? 28 : 48
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.processingFormat.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(range == nil ? sampleCount : 65_536))
        else { return nil }

        let rate = file.processingFormat.sampleRate
        let spectrum = CreatorSpectrumBandPlan(rate: rate, frames: sampleCount, rows: rows, voice: voice)
        let fileDuration = Double(file.length) / rate
        let low = min(max(0, range?.lowerBound ?? 0), fileDuration)
        let high = min(max(low, range?.upperBound ?? fileDuration), fileDuration)
        let interval = (high - low) / Double(columns)
        let historyLength = voice && interval > 0 ? Int(min(12, floor(0.5 / interval))) : 0
        var history = [[Float]]()
        var peaks = [Float]()
        var bands = [[Float]]()
        var bufferStart: AVAudioFramePosition = -1
        for column in 0..<columns {
            guard !Task.isCancelled else { return nil }
            let time = low + (Double(column) + 0.5) * interval
            let center = min(file.length - 1, AVAudioFramePosition(time * rate))
            let first = max(0, center - AVAudioFramePosition(sampleCount / 2))
            let end = min(file.length, first + AVAudioFramePosition(sampleCount))
            if bufferStart < 0 || first < bufferStart || end > bufferStart + AVAudioFramePosition(buffer.frameLength) {
                file.framePosition = first
                guard (try? file.read(into: buffer)) != nil else { return nil }
                bufferStart = first
            }
            guard let channels = buffer.floatChannelData,
                  end <= bufferStart + AVAudioFramePosition(buffer.frameLength) else { return nil }
            let start = Int(first - bufferStart)
            let count = Int(end - first)
            let channelCount = Int(buffer.format.channelCount)
            guard count > 0, channelCount > 0 else { return nil }

            var peak: Float = 0
            let samples = (0..<count).map { index -> Float in
                var average: Float = 0
                for channel in 0..<channelCount { average += channels[channel][start + index] }
                let amplitude = average / Float(channelCount)
                peak = max(peak, abs(amplitude))
                return amplitude
            }
            peaks.append(min(1, peak))
            let energy = spectrum.power(samples)
            let prior = history
            bands.append(energy.enumerated().map { index, power in
                guard voice else { return 10 * log10(max(power, 0.000_000_001)) }
                let background = prior.count >= 3 ? prior.map { $0[index] }.sorted()[2] * 0.8 : 0
                let tilt = Float(max(1, spectrum.frequencies[index] / 500))
                return 10 * log10(max(max(power * 0.12, power - background) * tilt, 0.000_000_001))
            })
            if historyLength > 0 {
                history.append(energy)
                if history.count > historyLength { history.removeFirst() }
            }
        }
        guard !peaks.isEmpty else { return nil }
        return AudioAnalysis(peaks: peaks, bands: bands)
    }
}

struct EditorWaveform: View {
    let analysis: AudioAnalysis
    let spectrumStyle: CreatorSpectrumStyle?
    let progress: Double
    var beat: CreatorBeat?
    var timeSpan: ClosedRange<TimeInterval>?
    var dataSpan: ClosedRange<TimeInterval>?
    var subdivision = 1

    var body: some View {
        let colors = spectrumStyle?.colors.map(LyssnaColor.rgb)
        Canvas { context, size in
            let visibleLength = (timeSpan?.upperBound ?? 1) - (timeSpan?.lowerBound ?? 0)
            let dataLength = (dataSpan?.upperBound ?? visibleLength) - (dataSpan?.lowerBound ?? 0)
            let scale = size.width / max(0.001, visibleLength)
            let origin = ((dataSpan?.lowerBound ?? timeSpan?.lowerBound ?? 0) - (timeSpan?.lowerBound ?? 0)) * scale
            let width = dataLength * scale / CGFloat(max(1, analysis.peaks.count))
            if let spectrumStyle, let colors, let rows = analysis.bands.first?.count, rows > 0 {
                let height = size.height / CGFloat(rows)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colors[0]))
                for (column, bands) in analysis.bands.enumerated() {
                    let x = origin + CGFloat(column) * width
                    guard x + width >= 0, x < size.width else { continue }
                    for (row, decibels) in bands.enumerated() {
                        let index = spectrumStyle.colorIndex(decibels: decibels)
                        guard index > 0 else { continue }
                        let rect = CGRect(x: x, y: size.height - CGFloat(row + 1) * height,
                                          width: width + 0.4, height: height + 0.4)
                        context.fill(Path(rect), with: .color(colors[index]))
                    }
                }
            } else {
                for (column, peak) in analysis.peaks.enumerated() {
                    let x = origin + CGFloat(column) * width
                    guard x + width >= 0, x < size.width else { continue }
                    let height = max(1, CGFloat(peak) * size.height)
                    let rect = CGRect(x: x, y: (size.height - height) * 0.5,
                                      width: max(1, width - 1), height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 3), with: .color(LyssnaColor.accent.opacity(0.72)))
                }
            }
            if let beat, let timeSpan {
                beatGrid(beat, in: timeSpan, subdividing: subdivision, size: size, context: context)
            }
            if (0...1).contains(progress) {
                let x = CGFloat(progress) * size.width
                context.stroke(Path { path in
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }, with: .color(.white), lineWidth: 2)
            }
        }
        .frame(height: 88)
        .background(LyssnaColor.ink, in: .rect(cornerRadius: 9))
        .clipShape(.rect(cornerRadius: 9))
        .accessibilityLabel(spectrumStyle != nil ? "Spectrogram" : "Waveform")
    }
}

private func beatGrid(_ beat: CreatorBeat, in range: ClosedRange<TimeInterval>, subdividing division: Int,
                      size: CGSize, context: GraphicsContext) {
    let duration = range.upperBound - range.lowerBound
    guard duration.isFinite, duration > 0, size.width > 0, CreatorBeat.range.contains(beat.bpm) else { return }
    let spacing = beat.period / Double(max(1, division))
    let step = spacing * max(1, ceil(duration * 6 / Double(size.width) / spacing))
    var second = beat.anchor + ceil((range.lowerBound - beat.anchor) / step) * step
    var path = Path()
    while second <= range.upperBound {
        let x = (second - range.lowerBound) / duration * size.width
        path.move(to: CGPoint(x: x, y: 0))
        path.addLine(to: CGPoint(x: x, y: size.height))
        second += step
    }
    context.stroke(path, with: .color(.white.opacity(0.35)), lineWidth: 1)
}
