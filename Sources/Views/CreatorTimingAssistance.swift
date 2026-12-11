import AVFoundation
import SwiftUI

enum CreatorTimingMode: String, CaseIterable, Identifiable {
    case off, spectrum, beat

    var id: Self { self }

    var title: String {
        switch self {
        case .off: return "Off"
        case .spectrum: return "Spectrogram assistant"
        case .beat: return "Snap to beat grid"
        }
    }
}

struct CreatorTimingAssistance {
    var softness = 35.0
    var accuracy = 60.0

    // Compare energy around each candidate near the captured boundary.
    func adjusted(_ target: TimeInterval, ending: Bool, file: AVAudioFile,
                  radius: TimeInterval = 0.12) -> TimeInterval? {
        let format = file.processingFormat
        let rate = format.sampleRate
        guard target.isFinite, target >= 0, (8_000...384_000).contains(rate),
              (0.016...0.5).contains(radius), softness < 100 else { return nil }
        let duration = Double(file.length) / rate
        guard target <= duration else { return nil }

        let step = 0.008
        let frameSize = min(4_096, max(128, Int((rate * 0.024).rounded())))
        let half = frameSize / 2
        let flank = 4
        let first = Int(ceil((target - radius) / step))
        let last = Int(floor((target + radius) / step))
        let centers = ((first - flank)...(last + flank)).map { Int((Double($0) * step * rate).rounded()) }
        let lower = max(0, (centers.first ?? 0) - half)
        let upper = min(Int(file.length), (centers.last ?? 0) - half + frameSize)
        guard upper > lower,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(upper - lower)) else { return nil }
        file.framePosition = AVAudioFramePosition(lower)
        guard (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData else { return nil }
        let channelCount = Int(format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channelCount > 0, frames >= frameSize else { return nil }
        var mono = [Float](repeating: 0, count: frames)
        for channel in 0..<channelCount {
            for frame in mono.indices { mono[frame] += channels[channel][frame] / Float(channelCount) }
        }

        let bandCount = 16
        let top = min(5_000, rate * 0.4)
        let coefficients = (0..<bandCount).map { index in
            let frequency = 200 * pow(top / 200, (Double(index) + 0.5) / Double(bandCount))
            return Float(2 * cos(2 * .pi * frequency / rate))
        }
        let window = (0..<frameSize).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(frameSize - 1))) }
        let scale = Float(frameSize * frameSize)
        let spectrum: [[Float]?] = centers.map { center in
            let start = center - half - lower
            guard start >= 0, start + frameSize <= frames else { return nil }
            let samples = window.indices.map { mono[start + $0] * window[$0] }
            return coefficients.map { coefficient in
                var previous: Float = 0
                var earlier: Float = 0
                for sample in samples {
                    let next = sample + coefficient * previous - earlier
                    earlier = previous
                    previous = next
                }
                let power = max(previous * previous + earlier * earlier - coefficient * previous * earlier,
                                Float.leastNormalMagnitude)
                return max(0, min(1, (10 * log10(power / scale) + 73) / 65))
            }
        }

        let direction: Float = ending ? -1 : 1
        let width = 3
        var scores = [Float](repeating: -.infinity, count: spectrum.count)
        for index in width..<(spectrum.count - width) {
            let before = spectrum[(index - width)..<index].compactMap { $0 }
            let after = spectrum[(index + 1)...(index + width)].compactMap { $0 }
            guard before.count == width, after.count == width, spectrum[index] != nil else { continue }
            var change: Float = 0
            for band in 0..<bandCount {
                let delta = zip(after, before).reduce(Float.zero) { $0 + $1.0[band] - $1.1[band] } * direction
                change += delta >= 0 ? delta : 0.5 * delta
            }
            scores[index] = change / Float(width * bandCount)
        }

        let threshold = Float(0.008 + 0.035 * accuracy / 100)
        var bestScore = 0.0
        var bestTime: Double?
        for index in flank..<(scores.count - flank) {
            let score = scores[index]
            guard score >= threshold, score >= scores[index - 1], score >= scores[index + 1] else { continue }
            let time = Double(first - flank + index) * step
            let weighted = Double(score) / (1 + abs(time - target) / (radius * (0.064 / 0.12)))
            if weighted > bestScore {
                bestScore = weighted
                bestTime = time
            }
        }
        return bestTime.map { target + ($0 - target) * (1 - softness / 100) }
    }
}

struct CreatorTimingPieceLabel: View {
    let title: String
    let reading: String?
    let timing: String
    let selected: Bool
    let playing: Bool
    let voiceColor: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(playing ? LyssnaColor.accent : voiceColor ?? .primary)
            if let reading { Text(reading).font(.caption).foregroundStyle(.secondary) }
            Text(timing).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(selected ? LyssnaColor.accent.opacity(0.21) : .white.opacity(0.07), in: Capsule())
        .overlay { if playing { Capsule().strokeBorder(LyssnaColor.accent, lineWidth: 1) } }
    }
}

struct CreatorTapOffsetField: View {
    @Binding var offset: Int
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        LabeledContent("Tap offset (ms)") {
            TextField("Tap offset in milliseconds", text: $draft)
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 88)
                .focused($editing)
                .onSubmit { editing = false }
                .onChange(of: draft) {
                    if let value = Int(draft.stripped.replacingOccurrences(of: "−", with: "-")) {
                        offset = min(2_000, max(-2_000, value))
                    }
                }
                .onChange(of: offset, initial: true) { if !editing { draft = String(offset) } }
                .onChange(of: editing) { if !editing { draft = String(offset) } }
        }
    }
}

struct CreatorTimingControls: View {
    let localAudio: Bool
    let hasBeat: Bool
    @Binding var mode: CreatorTimingMode
    @Binding var settings: CreatorTimingAssistance
    @Binding var predictAfterPause: Bool
    @Binding var replayOnDoubleTap: Bool

    var body: some View {
        DisclosureGroup("Timing assistance") {
            Picker("How to adjust timing marks", selection: $mode) {
                ForEach(CreatorTimingMode.allCases) { Text($0.title).tag($0) }
            }
            if mode == .spectrum {
                let defaults = CreatorTimingAssistance()
                if !localAudio {
                    Text("Open or record audio to use the spectrogram assistant.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LyssnaRange(title: "Softness", value: $settings.softness, range: 0...100, step: 1, unit: "%",
                            resetValue: defaults.softness) { "\(Int($0))%" }
                LyssnaRange(title: "Accuracy", value: $settings.accuracy, range: 0...100, step: 1, unit: "%",
                            resetValue: defaults.accuracy) { "\(Int($0))%" }
            }
            if mode == .beat, !hasBeat {
                Text("Set a tempo to snap timing marks to the beat grid.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Predict word starts after a pause", isOn: $predictAfterPause)
            Text("Moves a tapped start up to 50 ms earlier when the same voice has a gap.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Double-tap a piece to replay", isOn: $replayOnDoubleTap)
        }
    }
}
