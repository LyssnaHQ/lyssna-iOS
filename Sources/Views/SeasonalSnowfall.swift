import SwiftUI

struct SeasonalSnowfall: View {
    let song: Song
    let schedule: WinterSchedule?
    let playback: Playback
    let capture: CreatorAutoCapture
    let library: LyricLibrary
    let frameRate: Int
    var document: LyricDocument?
    var offset: TimeInterval
    @Environment(\.lyssnaReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { frame in
            let season = WinterSchedule.snowfall(for: song, reported: schedule, now: frame.date)
            if !reduceMotion, season?.localWindow?.contains(frame.date) == true {
                SnowfallCanvas(song: song, playback: playback, capture: capture, library: library,
                               cues: cues, offset: offset, frameRate: frameRate)
            } else {
                Color.clear
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var cues: [TimeInterval] {
        guard let document, document.timing != .text else { return [] }
        return document.lines.filter { !$0.backing && $0.start.isFinite && $0.end > $0.start }.map(\.start).sorted()
    }

}

private struct SnowfallCanvas: View {
    let song: Song
    let playback: Playback
    let capture: CreatorAutoCapture
    let library: LyricLibrary
    let cues: [TimeInterval]
    let offset: TimeInterval
    let frameRate: Int
    @Environment(\.scenePhase) private var phase
    @State private var animation = SnowAnimation()
    @State private var beat: CreatorBeat?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Double(max(1, min(30, frameRate))), paused: phase != .active)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let target = phase == .active ? pulse(at: playback.time(at: now), now: now) : 0
            let (drift, pulse) = animation.frame(at: now, target: target)

            Canvas { context, size in
                guard size.width > 0, size.height > 0 else { return }
                let count = max(22, min(Self.flakes.count, Int((size.width * size.height / 7_200).rounded())))
                let travel = size.height + 28
                for flake in Self.flakes.prefix(count) {
                    let y = (flake.y * travel + drift * flake.speed).truncatingRemainder(dividingBy: travel) - 14
                    let x = flake.x * size.width + sin(drift * 0.6 + flake.phase) * flake.sway
                    let diameter = flake.size * (1 + pulse * 0.06)
                    var ice = context
                    ice.translateBy(x: x, y: y)
                    ice.rotate(by: .radians(flake.phase + drift * flake.spin))
                    ice.scaleBy(x: diameter, y: diameter)
                    ice.opacity = flake.opacity * (0.78 + pulse * 0.22)
                    ice.stroke(Self.shape, with: .color(LyssnaColor.rgb(0xe9f5ff)),
                               style: StrokeStyle(lineWidth: max(0.072, 0.85 / diameter), lineCap: .round, lineJoin: .round))
                }
            }
        }
        .task(id: song.uri) { beat = library.creatorBeat(for: song) }
        .onAppear { capture.setSpectrumVisible(true) }
        .onDisappear { capture.setSpectrumVisible(false) }
    }

    private func pulse(at position: TimeInterval, now: TimeInterval) -> Double {
        guard playback.playing, playback.song?.uri == song.uri, position >= 0, position.isFinite else { return 0 }
        if let beat {
            let elapsed = position - beat.anchor
            let sinceBeat = elapsed - floor(elapsed / beat.period) * beat.period
            if position >= sinceBeat { return pow(max(0, 1 - sinceBeat / 0.25), 2) }
        }
        if let levels = capture.latestSpectrum(for: song.uri, now: now), !levels.isEmpty {
            let bass = levels.prefix(8)
            return Double(bass.reduce(Float.zero) { $0 + min(1, max(0, ($1 + 65) / 51)) }) / Double(bass.count)
        }
        let lyricPosition = position - offset
        guard let cue = cues.last(where: { $0 <= lyricPosition }) else { return 0 }
        return pow(max(0, 1 - (lyricPosition - cue) / 0.3), 2) * 0.65
    }

    private final class SnowAnimation {
        private var stamp: TimeInterval?
        private var drift: TimeInterval = 0
        private var pulse = 0.0

        func frame(at now: TimeInterval, target: Double) -> (drift: TimeInterval, pulse: Double) {
            let delta = min(0.1, max(0, now - (stamp ?? now)))
            stamp = now
            drift += delta
            let response = target > pulse ? 0.18 : 0.42
            pulse += (target - pulse) * (1 - exp(-delta / response))
            return (drift, pulse)
        }
    }

    private struct Flake {
        let x: Double
        let y: Double
        let phase: Double
        let size: Double
        let speed: Double
        let sway: Double
        let opacity: Double
        let spin: Double
    }

    private static let flakes = (0..<72).map { _ in
        let depth = Double.random(in: 0...1)
        return Flake(x: .random(in: 0...1), y: .random(in: 0...1), phase: .random(in: 0...(2 * .pi)),
                     size: 6 + depth * depth * 8, speed: 14 + depth * 30, sway: 7 + depth * 20,
                     opacity: 0.18 + depth * 0.38, spin: .random(in: 0.35...1.05) * (Bool.random() ? -1 : 1))
    }

    private static let shape = Path { path in
        for arm in 0..<6 {
            let angle = Double(arm) * .pi / 3
            let x = sin(angle), y = -cos(angle)
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: x * 0.45, y: y * 0.45))
            path.move(to: CGPoint(x: x * 0.35 + y * 0.1, y: y * 0.35 - x * 0.1))
            path.addLine(to: CGPoint(x: x * 0.25, y: y * 0.25))
            path.addLine(to: CGPoint(x: x * 0.35 - y * 0.1, y: y * 0.35 + x * 0.1))
        }
    }
}
