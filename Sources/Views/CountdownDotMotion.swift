import SwiftUI

/// Timing and spring constants from Lyssna Lyrics' countdown.
final class CountdownDotMotion {
    struct Dot {
        let opacity: Double
        let scale: Double
        let glow: Double
        let lift: Double
    }

    private struct Springs {
        var opacity = KaraokeSpring(position: 0.35, frequency: 1, damping: 0.5)
        var scale = KaraokeSpring(position: 1, frequency: 0.7, damping: 0.6)
        var glow = KaraokeSpring(position: 0, frequency: 1, damping: 0.5)
        var lift = KaraokeSpring(position: 0, frequency: 1.25, damping: 0.4)

        mutating func step(toward goal: Dot, dt: TimeInterval, snap: Bool) -> Dot {
            let opacity = Self.unit(opacity.step(goal: goal.opacity, dt: dt, snap: snap))
            let scale = scale.step(goal: goal.scale, dt: dt, snap: snap)
            let glow = Self.unit(glow.step(goal: goal.glow, dt: dt, snap: snap))
            let lift = lift.step(goal: goal.lift, dt: dt, snap: snap)
            return Dot(opacity: opacity, scale: scale, glow: glow, lift: lift)
        }

        private static func unit(_ value: Double) -> Double { min(1, max(0, value)) }
    }

    private static let scale = KaraokeAnimationCurve(points: [(0, 1), (0.7, 1.4), (1, 4.0 / 3)])
    private static let lift = KaraokeAnimationCurve(points: [(0, 0), (0.9, 0.12), (1, 0)])
    private static let opacity = KaraokeAnimationCurve(points: [(0, 0.35), (0.6, 1), (1, 1)])
    private static let row = UnitCurve.bezier(startControlPoint: .init(x: 0.2, y: 0.7),
                                             endControlPoint: .init(x: 0.25, y: 1))
    private static let collapse: [(Double, Double)] = [
        (0, 1), (0.094, 1.006), (0.18, 1.029), (0.433, 1.157), (0.514, 1.185),
        (0.559, 1.189), (0.6, 1.182), (0.639, 1.163), (0.676, 1.133), (0.723, 1.074),
        (0.767, 0.994), (0.85, 0.762), (0.927, 0.434), (1, 0)
    ]

    private var springs = Array(repeating: Springs(), count: 3)
    private var last: (time: TimeInterval, frame: TimeInterval)?

    func dots(time: TimeInterval, frame: TimeInterval, start: TimeInterval, end: TimeInterval, snap: Bool) -> [Dot] {
        let elapsed = max(0, frame - (last?.frame ?? frame))
        let jumped = last.map { abs(time - $0.time - elapsed) > 0.75 || time < $0.time - 0.05 } ?? true
        last = (time, frame)
        let progress = (time - start) / max(0.001, end - start - 0.55)
        return springs.indices.map { index in
            let phase = min(1, max(0, progress * 3 - Double(index)))
            let opacity = min(1, Self.opacity.value(at: phase))
            let goal = Dot(opacity: opacity, scale: snap ? 1 : Self.scale.value(at: phase),
                           glow: (opacity - 0.35) / 0.65, lift: snap ? 0 : Self.lift.value(at: phase) * 1.65)
            return springs[index].step(toward: goal, dt: min(elapsed, 0.1), snap: snap || jumped)
        }
    }

    static func rowProgress(time: TimeInterval, start: TimeInterval, exit: TimeInterval, snap: Bool) -> Double {
        if snap { return time < exit ? 1 : 0 }
        let opening = row.value(at: min(1, max(0, (time - start) / 0.45)))
        let closing = row.value(at: min(1, max(0, (time - exit - 0.15) / 0.45)))
        return opening * (1 - closing)
    }

    static func groupScale(time: TimeInterval, start: TimeInterval, exit: TimeInterval, snap: Bool) -> Double {
        if snap { return time < exit ? 1 : 0 }
        if time < exit { return row.value(at: min(1, max(0, (time - start) / 0.3))) }
        let phase = (time - exit) / 0.4
        guard phase < 1, let upper = collapse.firstIndex(where: { phase < $0.0 }) else { return 0 }
        let (start, from) = collapse[upper - 1]
        let (end, to) = collapse[upper]
        return from + (to - from) * (phase - start) / (end - start)
    }
}
