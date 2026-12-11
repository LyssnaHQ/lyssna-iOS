import AVFoundation

/// Smooth isolated sample steps at known joins without moving audio on the timeline.
final class CreatorRecordingDeclick {
    private let output: AVAudioFile
    private let joins: [Int64]
    private let channels: Int
    private let fade: Int
    private let probe: Int
    private let weights: [Float]
    private let search = 2
    private var pending = [Float]()
    private var written: Int64 = 0
    private var next = 0

    init(output: AVAudioFile, joins: [Int64]) {
        self.output = output
        self.joins = joins
        channels = Int(output.processingFormat.channelCount)
        let fadeFrames = max(2, Int((output.processingFormat.sampleRate / 1_000).rounded()))
        fade = fadeFrames
        probe = min(12, fadeFrames - 1)
        weights = (0..<fadeFrames).map { Float((1 + cos(.pi * Double($0) / Double(fadeFrames - 1))) / 4) }
    }

    func append(_ buffer: AVAudioPCMBuffer) throws {
        if next == joins.count, pending.isEmpty {
            try output.write(from: buffer)
            written += Int64(buffer.frameLength)
            return
        }
        guard let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength) * channels))
        try flush(finishing: false)
    }

    func finish() throws { try flush(finishing: true) }

    private func flush(finishing: Bool) throws {
        let buffered = pending.count / channels
        let tail = fade + search
        var ready = buffered
        while next < joins.count {
            let join = Int(joins[next] - written)
            if join + tail > buffered {
                if !finishing { ready = max(0, min(buffered, join - tail)) }
                break
            }
            if join >= tail { repair(near: join) }
            next += 1
        }
        guard ready > 0 else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(ready)),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = AVAudioFrameCount(ready)
        pending.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { samples.update(from: base, count: ready * channels) }
        }
        try output.write(from: buffer)
        pending.removeFirst(ready * channels)
        written += Int64(ready)
    }

    private func repair(near join: Int) {
        var selected: Int?
        var strongest: Float = 128 / 32_768
        for frame in (join - search)...(join + search) {
            for channel in 0..<channels {
                let jump = abs(sample(frame, channel) - sample(frame - 1, channel))
                if jump > strongest, isolatedStep(at: frame, channel: channel, jump: jump) {
                    strongest = jump
                    selected = frame
                }
            }
        }
        guard let frame = selected else { return }
        for channel in 0..<channels {
            let left = sample(frame - 1, channel)
            let right = sample(frame, channel)
            let slope = (left - sample(frame - 2, channel) + sample(frame + 1, channel) - right) / 2
            let step = right - left - slope
            for (distance, weight) in weights.enumerated() {
                adjust(frame - 1 - distance, channel, by: step * weight)
                adjust(frame + distance, channel, by: -step * weight)
            }
        }
    }

    private func isolatedStep(at frame: Int, channel: Int, jump: Float) -> Bool {
        let start = sample(frame - 1, channel)
        let end = sample(frame, channel)
        var left = start, right = end
        var leftSlope: Float = 0, rightSlope: Float = 0
        for distance in 1...probe {
            let before = sample(frame - 1 - distance, channel)
            let after = sample(frame + distance, channel)
            leftSlope = max(leftSlope, abs(left - before))
            rightSlope = max(rightSlope, abs(right - after))
            if jump <= 8 * max(leftSlope, rightSlope) { return false }
            left = before
            right = after
        }
        return (start != 0 || leftSlope > 0) && (end != 0 || rightSlope > 0)
    }

    private func sample(_ frame: Int, _ channel: Int) -> Float { pending[frame * channels + channel] }

    private func adjust(_ frame: Int, _ channel: Int, by correction: Float) {
        let index = frame * channels + channel
        pending[index] = min(1, max(-1, pending[index] + correction))
    }
}
