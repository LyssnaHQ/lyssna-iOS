import AVFoundation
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

    var duration: TimeInterval { player?.duration ?? 0 }
    var elapsed: TimeInterval { player?.currentTime ?? 0 }
    var loaded: Bool { player != nil }
    var sourceURL: URL? { copy }
    var rate: Float = 1 {
        didSet { player?.rate = rate }
    }

    func load(_ source: URL) async throws {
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
            name = source.deletingPathExtension().lastPathComponent
            next.enableRate = true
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
        guard let player else { return }
        if player.isPlaying { player.pause(); playing = false }
        else { playing = player.play() }
    }

    func pause() {
        player?.pause()
        playing = false
    }

    func seek(_ seconds: TimeInterval) {
        player?.currentTime = min(max(seconds, 0), duration)
    }

    func close() {
        player?.stop()
        player = nil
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

    func assistedTime(_ target: TimeInterval, ending: Bool, settings: CreatorTimingAssistance) -> TimeInterval? {
        guard let copy else { return nil }
        if timingFile == nil {
            timingFile = try? AVAudioFile(forReading: copy, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        guard let timingFile else { return nil }
        return settings.adjusted(target, ending: ending, file: timingFile)
    }

    func findTempos() async throws -> [CreatorTempoAnalysis.Candidate] {
        guard let file = copy else { return [] }
        let version = sourceVersion
        let task = Task.detached(priority: .userInitiated) { try CreatorTempoAnalysis.read(file) }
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

    static func read(_ url: URL) -> AudioAnalysis? {
        let sampleCount = 1_024
        let columns = 108
        let rows = 28
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.processingFormat.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(sampleCount))
        else { return nil }

        let upper = min(8_000, file.processingFormat.sampleRate * 0.44)
        let coefficients = (0..<rows).map { index -> Float in
            let hz = 48 * pow(upper / 48, Double(index) / Double(rows - 1))
            return Float(2 * cos(2 * .pi * hz / file.processingFormat.sampleRate))
        }
        let window = (0..<sampleCount).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(sampleCount - 1))) }
        var peaks = [Float]()
        var bands = [[Float]]()
        for column in 0..<columns {
            guard !Task.isCancelled else { return nil }
            let center = file.length * AVAudioFramePosition(column) / AVAudioFramePosition(columns)
            file.framePosition = max(0, center - AVAudioFramePosition(sampleCount / 2))
            guard (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData else { continue }
            let count = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            guard count > 0, channelCount > 0 else { continue }

            var peak: Float = 0
            let samples = (0..<count).map { index -> Float in
                var average: Float = 0
                for channel in 0..<channelCount { average += channels[channel][index] }
                let amplitude = average / Float(channelCount)
                peak = max(peak, abs(amplitude))
                return amplitude * window[index]
            }
            peaks.append(min(1, peak))
            bands.append(coefficients.map { coefficient in
                var last: Float = 0
                var previous: Float = 0
                for sample in samples {
                    let next = sample + coefficient * last - previous
                    previous = last
                    last = next
                }
                let power = max(0, last * last + previous * previous - coefficient * previous * last)
                return 10 * log10(max(power / (Float(sampleCount * sampleCount) / 16), 0.000_000_001))
            })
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
    var subdivision = 1

    var body: some View {
        let colors = spectrumStyle?.colors.map(LyssnaColor.rgb)
        Canvas { context, size in
            let width = size.width / CGFloat(max(1, analysis.peaks.count))
            if let spectrumStyle, let colors, let rows = analysis.bands.first?.count, rows > 0 {
                let height = size.height / CGFloat(rows)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colors[0]))
                for (column, bands) in analysis.bands.enumerated() {
                    for (row, decibels) in bands.enumerated() {
                        let index = spectrumStyle.colorIndex(decibels: decibels)
                        guard index > 0 else { continue }
                        let rect = CGRect(x: CGFloat(column) * width, y: size.height - CGFloat(row + 1) * height,
                                          width: width + 0.4, height: height + 0.4)
                        context.fill(Path(rect), with: .color(colors[index]))
                    }
                }
            } else {
                for (column, peak) in analysis.peaks.enumerated() {
                    let height = max(1, CGFloat(peak) * size.height)
                    let rect = CGRect(x: CGFloat(column) * width, y: (size.height - height) * 0.5,
                                      width: max(1, width - 1), height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 3), with: .color(LyssnaColor.accent.opacity(0.72)))
                }
            }
            if let beat, let timeSpan {
                beatGrid(beat, in: timeSpan, subdividing: subdivision, size: size, context: context)
            }
            let x = CGFloat(min(max(progress, 0), 1)) * size.width
            context.stroke(Path { path in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }, with: .color(.white), lineWidth: 2)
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
