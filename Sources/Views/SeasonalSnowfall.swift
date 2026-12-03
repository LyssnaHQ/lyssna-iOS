import SwiftUI

struct SeasonalSnowfall: View {
    let schedule: WinterSchedule
    let playback: Playback
    var document: LyricDocument?
    var offset: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    var body: some View {
        Color.clear.overlay {
            if visible && !reduceMotion && scenePhase == .active {
                SnowfallCanvas(playback: playback, cues: cues, offset: offset)
            }
        }
        .task(id: ScheduleCheck(schedule: schedule, observing: scenePhase == .active && !reduceMotion)) {
            visible = false
            guard scenePhase == .active, !reduceMotion, let window = schedule.localWindow else { return }
            let now = Date()
            if now >= window.upperBound { return }
            if now < window.lowerBound {
                try? await Task.sleep(for: .seconds(window.lowerBound.timeIntervalSince(now)))
            }
            guard !Task.isCancelled, window.contains(Date()) else { return }
            visible = true
            try? await Task.sleep(for: .seconds(max(0, window.upperBound.timeIntervalSinceNow)))
            if !Task.isCancelled { visible = false }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var cues: [TimeInterval] {
        guard let document, document.timing != .text else { return [] }
        return document.lines.filter { !$0.backing && $0.start.isFinite && $0.end > $0.start }.map(\.start)
    }

    private struct ScheduleCheck: Equatable {
        var schedule: WinterSchedule
        var observing: Bool
    }
}

private struct SnowfallCanvas: View {
    let playback: Playback
    let cues: [TimeInterval]
    let offset: TimeInterval
    @State private var started = ProcessInfo.processInfo.systemUptime

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            let drift = ProcessInfo.processInfo.systemUptime - started
            let position = playback.elapsed - offset
            let elapsed = playback.playing ? cues.last(where: { $0 <= position }).map { position - $0 } : nil
            let pulse = elapsed.map { pow(max(0, 1 - $0 / 0.3), 2) * 0.65 } ?? 0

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
