import AVFoundation
import Foundation

// Native adaptation of the Lyssna Lyrics Creator tap fit and spectral-flux tempo analysis.
struct CreatorBeatTapSequence {
    struct Estimate: Sendable {
        let bpm: Double
        var anchor: TimeInterval?
        let error: Double
    }

    private struct Tap {
        var wall: TimeInterval
        var songTime: TimeInterval?
        var time: TimeInterval { songTime ?? wall }
    }

    private var taps = [Tap]()
    var count: Int { taps.count }

    mutating func reset() { taps.removeAll() }

    mutating func tap(wall: TimeInterval, songTime: TimeInterval?) {
        guard wall.isFinite, songTime?.isFinite != false else { return }
        let tap = Tap(wall: wall, songTime: songTime)
        if let prior = taps.last {
            let gap = wall - prior.wall
            if !(0...2.5).contains(gap) || tap.time <= prior.time || (prior.songTime == nil) != (songTime == nil) {
                reset()
            }
        }
        taps.append(tap)
        if taps.count > 24 { taps.removeFirst() }
    }

    func estimate() -> Estimate? {
        guard taps.count >= 3, let first = taps.first else { return nil }
        let gaps = zip(taps.dropFirst(), taps).map { $0.time - $1.time }.filter { (0.075...4).contains($0) }.sorted()
        guard !gaps.isEmpty else { return nil }
        let midpoint = gaps.count / 2
        let typical = (gaps[midpoint] + gaps[(gaps.count - 1) / 2]) / 2
        var previous = (beat: 0.0, time: first.time)
        var points = [previous]
        for tap in taps.dropFirst() {
            let distance = (tap.time - previous.time) / typical
            let step = distance.rounded()
            guard step >= 1 else { continue }
            let next = (beat: previous.beat + step, time: tap.time)
            if next.beat > (points.last?.beat ?? 0) { points.append(next) }
            if abs(distance - step) < 0.3 { previous = next }
        }
        guard let rough = fit(points) else { return nil }
        let inTime = points.filter { abs($0.time - rough.origin - $0.beat * rough.period) < rough.period / 4 }
        let used = inTime.count >= 3 ? inTime : points
        let refined = fit(used) ?? rough
        let bpm = (60 / refined.period * 100).rounded() / 100
        guard CreatorBeat.range.contains(bpm) else { return nil }
        let anchor = first.songTime.map { _ in refined.origin }
        return Estimate(bpm: bpm, anchor: anchor, error: bpm / refined.period * refined.error)
    }

    private func fit(_ points: [(beat: Double, time: TimeInterval)]) -> (period: TimeInterval, origin: TimeInterval, error: Double)? {
        guard points.count >= 3 else { return nil }
        let meanBeat = points.reduce(0) { $0 + $1.beat } / Double(points.count)
        let meanTime = points.reduce(0) { $0 + $1.time } / Double(points.count)
        var spread = 0.0
        var along = 0.0
        for point in points {
            let delta = point.beat - meanBeat
            spread += delta * delta
            along += delta * (point.time - meanTime)
        }
        guard spread > 0, along > 0 else { return nil }
        let period = along / spread
        let residual = points.reduce(0.0) { sum, point in
            let delta = point.time - meanTime - (point.beat - meanBeat) * period
            return sum + delta * delta
        }
        return (period, meanTime - period * meanBeat, sqrt(residual / (Double(points.count - 2) * spread)))
    }
}

enum CreatorTempoAnalysis {
    static let minimumDuration: TimeInterval = 5

    struct Candidate: Equatable, Identifiable, Sendable {
        var beat: CreatorBeat
        var score: Double
        var id: Double { beat.bpm }
    }

    private struct Onset {
        var time: TimeInterval
        var strength: Double
    }

    private struct Window {
        var hits: [Onset]
        var weight: Double
        var noise: Double
    }

    static func read(_ url: URL, near taps: CreatorBeatTapSequence.Estimate? = nil) throws -> [Candidate] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate.isFinite, (8_000...384_000).contains(rate), Double(file.length) / rate >= minimumDuration,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return [] }
        var detector = OnsetDetector(rate: rate)
        let limit = min(file.length, AVAudioFramePosition(rate * 600))
        while file.framePosition < limit {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), limit - file.framePosition))
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            let count = Int(format.channelCount)
            guard count > 0 else { break }
            for i in 0..<Int(buffer.frameLength) {
                var sample = 0.0
                for channel in 0..<count { sample += Double(channels[channel][i]) }
                detector.add(sample / Double(count))
            }
        }
        return try candidates(detector.onsets, near: taps)
    }

    private struct OnsetDetector {
        let rate: Double
        let block: Int
        let bassRate: Double
        let midRate: Double
        var frames = 0
        var count = 0
        var bass = 0.0
        var mid = 0.0
        var energy = [0.0, 0.0, 0.0]
        var priorLevels: [Double]?
        var priorFlux = 0.0
        var earlierFlux = 0.0
        var baseline = 0.0
        var onsets = [Onset]()

        init(rate: Double) {
            self.rate = rate
            block = max(1, Int((0.01 * rate).rounded()))
            bassRate = 1 - exp(-2 * .pi * 180 / rate)
            midRate = 1 - exp(-2 * .pi * 1_500 / rate)
        }

        mutating func add(_ sample: Double) {
            bass += (sample - bass) * bassRate
            mid += (sample - mid) * midRate
            let middle = mid - bass
            let treble = sample - mid
            energy[0] += bass * bass
            energy[1] += middle * middle
            energy[2] += treble * treble
            frames += 1
            count += 1
            guard count == block else { return }

            let levels = energy.map { log1p(80 * sqrt($0 / Double(block))) }
            let flux: Double
            if let priorLevels {
                flux = 3 * max(0, levels[0] - priorLevels[0]) +
                    1.5 * max(0, levels[1] - priorLevels[1]) + max(0, levels[2] - priorLevels[2])
            } else { flux = 0 }
            if frames > 3 * block, priorFlux > earlierFlux, priorFlux >= flux,
               priorFlux > max(0.025, baseline * 1.6) {
                let curvature = earlierFlux - 2 * priorFlux + flux
                let interpolation = curvature < 0 ? 0.5 * (earlierFlux - flux) / curvature : 0
                let time = (Double(frames) + (interpolation - 1.5) * Double(block)) / rate
                let hit = Onset(time: time, strength: priorFlux)
                if let previous = onsets.last, time - previous.time < 0.045 {
                    if priorFlux > previous.strength { onsets[onsets.count - 1] = hit }
                } else {
                    onsets.append(hit)
                }
            }
            baseline += (flux - baseline) * 0.06
            earlierFlux = priorFlux
            priorFlux = flux
            priorLevels = levels
            count = 0
            energy = [0, 0, 0]
        }
    }

    private static func candidates(_ onsets: [Onset], near taps: CreatorBeatTapSequence.Estimate?) throws -> [Candidate] {
        guard onsets.count >= 8, let origin = onsets.first?.time, let last = onsets.last?.time, last - origin >= 5 else { return [] }
        let selected = onsets.count <= 4_096 ? onsets : Array(onsets.sorted { $0.strength > $1.strength }.prefix(4_096))
        let hits = selected.sorted { $0.time < $1.time }.map { Onset(time: $0.time - origin, strength: sqrt($0.strength)) }
        let groups = Dictionary(grouping: hits) { Int(floor($0.time / 12)) }
        let stable = groups.keys.sorted().compactMap { groups[$0] }.filter {
            $0.count >= 6 && ($0.last?.time ?? 0) - ($0.first?.time ?? 0) >= 4
        }
        let windows = (stable.isEmpty ? [hits] : stable).map {
            Window(hits: $0, weight: $0.reduce(0) { $0 + $1.strength },
                   noise: $0.reduce(0) { $0 + $1.strength * $1.strength })
        }
        let total = windows.reduce(0) { $0 + $1.weight }
        let noise = windows.reduce(0) { $0 + $1.noise }
        let maxPower = windows.reduce(0) { $0 + $1.weight * $1.weight } - noise
        guard maxPower > 0, total > 0 else { return [] }
        let deviation = sqrt(windows.reduce(0) { $0 + $1.noise * $1.noise })
        let hintedStrength = max(0.10, sqrt(2 * deviation / maxPower))
        let minimumStrength = taps == nil ? max(0.16, sqrt(3 * deviation / maxPower)) : hintedStrength

        func score(_ bpm: Double) -> (Candidate, Double) {
            let period = 60 / bpm
            let turn = 2 * Double.pi / period
            var real = 0.0, imaginary = 0.0, power = 0.0, harmony = 0.0
            var strongest = 0.0, bestPhase = 0.0
            for window in windows {
                var x = 0.0, y = 0.0, twiceX = 0.0, twiceY = 0.0
                for hit in window.hits {
                    let px = cos(hit.time * turn)
                    let py = sin(hit.time * turn)
                    x += hit.strength * px
                    y += hit.strength * py
                    twiceX += hit.strength * (px * px - py * py)
                    twiceY += 2 * hit.strength * px * py
                }
                let windowPower = x * x + y * y
                if windowPower - window.noise > strongest {
                    strongest = windowPower - window.noise
                    bestPhase = atan2(y, x)
                }
                power += windowPower
                harmony += twiceX * twiceX + twiceY * twiceY
                real += x
                imaginary += y
            }
            let global = hypot(real, imaginary) / total
            let strength = sqrt(max(0, power - noise) / maxPower)
            let harmonic = sqrt(max(0, harmony - noise) / maxPower)
            let distance = taps == nil ? log2(bpm / 120) : 0
            let phase = global >= strength * 0.8 ? atan2(imaginary, real) : bestPhase
            let at = origin + phase / turn
            let anchor = at - floor(at / period) * period
            let fit = (0.75 * strength + 0.25 * global + 0.35 * harmonic) / (1 + 0.45 * distance * distance)
            return (Candidate(beat: CreatorBeat(bpm: bpm, anchor: anchor), score: fit), strength)
        }

        func refine(_ estimate: (Candidate, Double), within range: ClosedRange<Double>) -> (Candidate, Double) {
            var best = estimate
            let base = best.0.beat.bpm
            for step in -25...25 {
                let bpm = (base * 100 + Double(step)).rounded() / 100
                guard range.contains(bpm) else { continue }
                let point = score(bpm)
                if point.0.score > best.0.score { best = point }
            }
            return best
        }

        func search(_ range: ClosedRange<Double>) throws -> [Candidate] {
            var coarse = [(Candidate, Double)]()
            for bpm in stride(from: range.lowerBound, to: range.upperBound, by: 0.25) {
                try Task.checkCancellation()
                coarse.append(score(bpm))
            }
            coarse.append(score(range.upperBound))
            let peaks = coarse.indices.filter { index in
                let value = coarse[index].0.score
                return (index == 0 || value >= coarse[index - 1].0.score) &&
                    (index == coarse.count - 1 || value >= coarse[index + 1].0.score)
            }.sorted { coarse[$0].0.score > coarse[$1].0.score }
            var found = [Candidate]()
            for index in peaks.prefix(16) {
                try Task.checkCancellation()
                let best = refine(coarse[index], within: range)
                guard best.1 >= minimumStrength,
                      !found.contains(where: { abs($0.beat.bpm / best.0.beat.bpm - 1) < 0.02 }) else { continue }
                found.append(best.0)
            }
            return found.sorted { $0.score > $1.score }
        }

        let supported = CreatorBeat.range
        if let taps {
            let tolerance = min(taps.bpm * 0.02, max(0.5, 3 * taps.error))
            for subdivision in [1.0, 2.0, 4.0] {
                let lower = max(supported.lowerBound, (taps.bpm - tolerance) * subdivision)
                let upper = min(supported.upperBound, (taps.bpm + tolerance) * subdivision)
                guard lower <= upper, var candidate = try search(lower...upper).first else { continue }
                let pulse = candidate.beat.period
                candidate.beat.bpm = (candidate.beat.bpm / subdivision * 100).rounded() / 100
                if let anchor = taps.anchor {
                    let adjustment = (candidate.beat.anchor - anchor).remainder(dividingBy: pulse)
                    candidate.beat.anchor = anchor + (abs(adjustment) < pulse / 4 ? adjustment : 0)
                }
                return [candidate]
            }
            return []
        }

        let found = try search(supported)
        guard let best = found.first, best.beat.bpm > 300 else { return Array(found.prefix(5)) }
        let half = refine(score(best.beat.bpm / 2), within: supported)
        var corrected = best
        corrected.beat = half.1 >= hintedStrength
            ? half.0.beat
            : CreatorBeat(bpm: (best.beat.bpm * 50).rounded() / 100, anchor: best.beat.anchor)
        let alternatives = found.filter { abs($0.beat.bpm / corrected.beat.bpm - 1) >= 0.02 }
        return [corrected] + alternatives.prefix(4)
    }
}
