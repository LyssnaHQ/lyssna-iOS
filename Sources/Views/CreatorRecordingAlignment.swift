import AVFoundation
import Foundation

enum CreatorRecordingAlignment {
    private static let sampleRate = 8_000
    private static let radius = 1_600
    private static let probeFrames = 1_440

    static func correction(previous: CreatorRecordingCoverage.Section, previousCorrection: TimeInterval,
                           next: CreatorRecordingCoverage.Section) -> TimeInterval? {
        let lower = max(previous.take.offset - previousCorrection, next.take.offset)
        let upper = min(previous.range.upperBound - max(0, previousCorrection), next.range.lowerBound) - 0.005
        let length = Double(probeFrames + 2 * radius) / Double(sampleRate)
        guard upper - lower >= length else { return nil }
        let referenceStart = upper - length
        let nominalStart = referenceStart + Double(radius) / Double(sampleRate)
        guard let reference = read(previous.take.url, from: referenceStart - previous.take.offset + previousCorrection,
                                   count: probeFrames + 2 * radius),
              let probe = read(next.take.url, from: nominalStart - next.take.offset, count: probeFrames),
              let displacement = match(probe, in: reference) else { return nil }
        return -Double(displacement - radius) / Double(sampleRate)
    }

    private static func read(_ url: URL, from offset: TimeInterval, count: Int) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard (8_000...192_000).contains(rate), offset >= 0, offset < Double(file.length) / rate else { return nil }
        let stride = rate / Double(sampleRate)
        let frames = Int(ceil(Double(count) * stride)) + 2
        let start = AVAudioFramePosition(offset * rate)
        guard start + AVAudioFramePosition(frames) <= file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        file.framePosition = start
        do { try file.read(into: buffer, frameCount: AVAudioFrameCount(frames)) }
        catch { return nil }
        guard Int(buffer.frameLength) >= frames, let channels = buffer.floatChannelData,
              buffer.format.channelCount > 0 else { return nil }
        let countChannels = min(2, Int(buffer.format.channelCount))
        let fraction = offset * rate - Double(start)
        return (0..<count).map { index in
            let position = fraction + Double(index) * stride
            let low = Int(position)
            let weight = Float(position - Double(low))
            var value: Float = 0
            for channel in 0..<countChannels {
                value += channels[channel][low] * (1 - weight) + channels[channel][low + 1] * weight
            }
            return value / Float(countChannels)
        }
    }

    private static func match(_ probe: [Float], in reference: [Float]) -> Int? {
        func detail(_ samples: [Float]) -> [Double] {
            zip(samples.dropFirst(), samples).map { Double($0.0 - 0.85 * $0.1) }
        }
        let incoming = detail(probe)
        let existing = detail(reference)
        let count = Double(incoming.count)
        let mean = incoming.reduce(0, +) / count
        let centered = incoming.map { $0 - mean }
        let energy = centered.reduce(0) { $0 + $1 * $1 }
        guard energy > count * 1e-8 else { return nil }
        var peaks = [(start: Int, score: Double)]()
        for start in 0...(existing.count - centered.count) {
            if start.isMultiple(of: 64), Task.isCancelled { return nil }
            var sum = 0.0
            var squares = 0.0
            var product = 0.0
            for index in centered.indices {
                let sample = existing[start + index]
                sum += sample
                squares += sample * sample
                product += centered[index] * sample
            }
            let referenceEnergy = squares - sum * sum / count
            let score = referenceEnergy > count * 1e-8 ? product / sqrt(energy * referenceEnergy) : 0
            peaks.append((start, score))
        }
        guard let best = peaks.max(by: { $0.score < $1.score }), best.score >= 0.87 else { return nil }
        let competing = peaks.lazy.filter { abs($0.start - best.start) >= 24 }.map(\.score).max() ?? 0
        return best.score - competing >= 0.05 ? best.start : nil
    }
}
