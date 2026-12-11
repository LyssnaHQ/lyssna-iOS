import AVFoundation
import SwiftUI

struct CreatorSpectrumBandPlan {
    let frequencies: [Double]
    private let coefficients: [Float]
    private let window: [Float]
    private let scale: Float

    init(rate: Double, frames: Int, rows: Int, voice: Bool) {
        let upper = min(voice ? 8_000 : 20_000, rate / 2)
        let lower = min(voice ? 80.0 : 40.0, upper)
        let mel = voice ? 700.0 : 0
        frequencies = (0..<rows).map { index in
            (lower + mel) * pow((upper + mel) / (lower + mel), Double(index) / Double(rows - 1)) - mel
        }
        coefficients = frequencies.map { Float(2 * cos(2 * .pi * $0 / rate)) }
        window = (0..<frames).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(frames - 1))) }
        scale = Float(frames * frames) / 16
    }

    func power(_ samples: [Float]) -> [Float] {
        let tapered = zip(samples, window).map { $0.0 * $0.1 }
        return coefficients.map { coefficient in
            var last: Float = 0
            var previous: Float = 0
            for sample in tapered {
                let next = sample + coefficient * last - previous
                previous = last
                last = next
            }
            return max(0, last * last + previous * previous - coefficient * previous * last) / scale
        }
    }
}

final class CreatorLiveSpectrum: @unchecked Sendable {
    static let period = 0.05
    static let rows = 40

    struct Frame: Sendable {
        let time: TimeInterval
        let peak: Float
        let bands: [Float]
        let voice: [Float]
    }

    private let queue = DispatchQueue(label: "org.lyssna.creator.live-spectrum", qos: .userInitiated)
    private let lock = NSLock()
    private var frames = [Frame]()
    private var lastTime = -Double.infinity
    private var analyzing = false
    // Only the analysis queue uses the plans and rolling background estimate.
    private var analysisRate = 0.0
    private var analysisFrames = 0
    private var bandPlan: CreatorSpectrumBandPlan?
    private var voicePlan: CreatorSpectrumBandPlan?
    private var background = [[Float]]()

    func receive(_ sample: CMSampleBuffer, at time: TimeInterval) {
        let accept = lock.withLock {
            guard !analyzing, time - lastTime >= Self.period * 0.85 else { return false }
            lastTime = time
            analyzing = true
            return true
        }
        guard accept else { return }
        let pending = Sample(value: sample)
        queue.async { [weak self] in
            guard let self else { return }
            let frame = self.measure(pending.value, at: time)
            self.lock.withLock {
                self.analyzing = false
                guard let frame else { return }
                self.frames.append(frame)
                if self.frames.count > 200 { self.frames.removeFirst(self.frames.count - 200) }
            }
        }
    }

    func snapshot(from clock: TimeInterval, position: TimeInterval) -> [Frame] {
        let recent = lock.withLock { frames }
        return recent.compactMap { frame in
            guard frame.time >= clock else { return nil }
            return Frame(time: position + frame.time - clock, peak: frame.peak, bands: frame.bands, voice: frame.voice)
        }
    }

    func latest() -> Frame? { lock.withLock { frames.last } }

    private struct Sample: @unchecked Sendable {
        let value: CMSampleBuffer
    }

    private func measure(_ source: CMSampleBuffer, at time: TimeInterval) -> Frame? {
        guard let description = CMSampleBufferGetFormatDescription(source),
              CMSampleBufferDataIsReady(source) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let channels = Int(format.channelCount)
        let available = CMSampleBufferGetNumSamples(source)
        let count = min(available, 2_048)
        guard channels > 0, channels <= 8, format.sampleRate.isFinite, format.sampleRate > 0, count >= 32,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        pcm.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(source, at: Int32(available - count), frameCount: Int32(count),
                                                          into: pcm.mutableAudioBufferList) == noErr,
              let samples = mono(pcm, channels: channels, count: count) else { return nil }
        if format.sampleRate != analysisRate || count != analysisFrames {
            analysisRate = format.sampleRate
            analysisFrames = count
            bandPlan = CreatorSpectrumBandPlan(rate: analysisRate, frames: count, rows: Self.rows, voice: false)
            voicePlan = CreatorSpectrumBandPlan(rate: analysisRate, frames: count, rows: Self.rows, voice: true)
            background.removeAll()
        }
        guard let bandPlan, let voicePlan else { return nil }
        let bands = bandPlan.power(samples).map { 10 * log10(max($0, 0.000_000_001)) }
        let voicePower = voicePlan.power(samples)
        let voice = voicePower.enumerated().map { index, power in
            let floor = background.count >= 3 ? background.map { $0[index] }.sorted()[2] * 0.8 : 0
            let tilt = Float(max(1, voicePlan.frequencies[index] / 500))
            return 10 * log10(max(max(power * 0.12, power - floor) * tilt, 0.000_000_001))
        }
        background.append(voicePower)
        if background.count > 10 { background.removeFirst() }
        return Frame(time: time, peak: min(1, samples.map(abs).max() ?? 0), bands: bands, voice: voice)
    }

    private func mono(_ pcm: AVAudioPCMBuffer, channels: Int, count: Int) -> [Float]? {
        let stride = pcm.format.isInterleaved ? channels : 1
        let planar = !pcm.format.isInterleaved
        func average(_ sample: (Int, Int) -> Float) -> [Float] {
            (0..<count).map { frame in
                var sum: Float = 0
                for channel in 0..<channels {
                    let value = sample(planar ? channel : 0, frame * stride + (planar ? 0 : channel))
                    if value.isFinite { sum += value }
                }
                return sum / Float(channels)
            }
        }
        if let data = pcm.floatChannelData { return average { data[$0][$1] } }
        if let data = pcm.int16ChannelData { return average { Float(data[$0][$1]) / 32_768 } }
        if let data = pcm.int32ChannelData { return average { Float(data[$0][$1]) / 2_147_483_648 } }
        return nil
    }
}

struct CreatorLiveSpectrumView: View {
    let liveFrames: () -> [CreatorLiveSpectrum.Frame]
    let position: TimeInterval
    let style: CreatorSpectrumStyle
    let beat: CreatorBeat?
    let subdivision: Int
    let lanes: CreatorTimingLanes
    let selection: CreatorTimingLanes.Selection?
    let group: Set<CreatorTimingLanes.Selection>?
    let lyricOffset: TimeInterval
    let selectSegment: (CreatorTimingLanes.Selection) -> Void

    @AppStorage("Lyssna.creator.spectrum.voice") private var voice = false
    @AppStorage("Lyssna.creator.spectrum.lyricLanes") private var showLanes = true
    @AppStorage("Lyssna.creator.spectrum.everyLine") private var showAllLines = true

    var body: some View {
        let span = 8.0
        let start = max(0, position - span + 0.3)
        let range = start...(start + span)
        let frames = liveFrames()
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Live spectrogram", systemImage: "record.circle")
                    .font(.caption.weight(.semibold))
                Spacer()
                Menu("Live audio view", systemImage: "waveform") {
                    Toggle("Voice view", isOn: $voice)
                    Toggle("Show lyric lanes", isOn: $showLanes)
                    if showLanes { Toggle("Show every line", isOn: $showAllLines) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            if showLanes {
                CreatorTimingLaneView(lanes: lanes, selection: selection, group: group, timeSpan: range, offset: lyricOffset,
                                      showAll: showAllLines, canEdit: false, select: selectSegment, audition: nil,
                                      freeze: { _ in }, edit: { _, _, _ in })
            }
            if frames.isEmpty {
                ProgressView("Waiting for Spotify audio").frame(maxWidth: .infinity, minHeight: 65)
            } else {
                EditorWaveform(analysis: chart(for: range, frames: frames), spectrumStyle: style,
                               progress: (position - start) / span, beat: beat, timeSpan: range, subdivision: subdivision)
            }
        }
    }

    private func chart(for range: ClosedRange<TimeInterval>, frames: [CreatorLiveSpectrum.Frame]) -> AudioAnalysis {
        let period = CreatorLiveSpectrum.period
        let count = Int(((range.upperBound - range.lowerBound) / period).rounded())
        let quiet = [Float](repeating: -90, count: CreatorLiveSpectrum.rows)
        var peaks = [Float](repeating: 0, count: count)
        var bands = [[Float]](repeating: quiet, count: count)
        for frame in frames where range.contains(frame.time) {
            let index = Int((frame.time - range.lowerBound) / period)
            guard bands.indices.contains(index) else { continue }
            peaks[index] = frame.peak
            bands[index] = voice ? frame.voice : frame.bands
        }
        return AudioAnalysis(peaks: peaks, bands: bands)
    }
}
