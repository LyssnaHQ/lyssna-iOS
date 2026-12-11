import AVFAudio
import Foundation

@MainActor final class CreatorMetronome {
    private var player: AVAudioPlayer?
    private var lastTick: Double?

    func update(position: TimeInterval, beat: CreatorBeat, rate: Double) -> TimeInterval {
        guard position.isFinite, CreatorBeat.range.contains(beat.bpm), rate > 0 else { return 0.1 }
        let phase = (position - beat.anchor) / beat.period
        let tick = floor(phase)
        if let previous = lastTick, tick == previous + 1 {
            if player == nil {
                player = try? AVAudioPlayer(data: Self.clickAudio)
                player?.volume = 0.28
                player?.prepareToPlay()
            }
            player?.currentTime = 0
            player?.play()
        }
        lastTick = tick
        let untilNext = (tick + 1 - phase) * beat.period / rate
        return max(0.006, min(0.05, untilNext))
    }

    func stop() {
        lastTick = nil
        player?.stop()
    }

    private static var clickAudio: Data {
        wave(samples: 882, sampleRate: 22_050) { sample in
            let progress = Double(sample) / 882
            let time = Double(sample) / 22_050
            let envelope = min(1, Double(sample) / 14) * pow(1 - progress, 4)
            return Int16(13_500 * envelope * sin(2 * .pi * 1_400 * time))
        }
    }

    static func wave(samples: UInt32, sampleRate: UInt32, sample: (UInt32) -> Int16) -> Data {
        var data = Data()
        func bytes<T: FixedWidthInteger>(_ value: T) {
            var order = value.littleEndian
            withUnsafeBytes(of: &order) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        bytes(UInt32(36 + samples * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        bytes(UInt32(16))
        bytes(UInt16(1))
        bytes(UInt16(1))
        bytes(sampleRate)
        bytes(sampleRate * 2)
        bytes(UInt16(2))
        bytes(UInt16(16))
        data.append(contentsOf: "data".utf8)
        bytes(samples * 2)
        for index in 0..<samples { bytes(sample(index)) }
        return data
    }
}
