import SwiftUI

/// The desktop Highlighter's six-segment trail with spring-coupled interior points.
struct GravityInkTrail {
    struct Pose {
        var entry: CGPoint
        var exit: CGPoint
        var angle: CGFloat
        var width: CGFloat
    }

    private struct Knot {
        var horizontal: KaraokeSpring
        var vertical: KaraokeSpring
    }

    private var knots = [Knot]()
    let begin: TimeInterval
    let finish: TimeInterval
    let wordAt: Double

    init(from: Pose, to: Pose, start: TimeInterval, end: TimeInterval, next: TimeInterval) {
        let distance = Self.distance(from.exit, to.entry)
        let travel = min(0.680, max(0.135, 0.090 + distance * 0.0011))
        finish = max(start + 0.016, next - 0.028)
        let depart = min(start + min(0.090, (end - start) * 0.28), max(start, finish - 0.070))
        begin = max(depart, finish - travel)
        let curve = max(1, distance * 1.2)
        wordAt = min(0.9, max(0.45, curve / (curve + Self.distance(to.entry, to.exit))))
    }

    mutating func path(from: Pose, to: Pose, delta: TimeInterval, reveal: Double, trim: Double, seed: UInt32) -> Path {
        let a = from.exit
        let b = to.entry
        let length = Self.distance(a, b)
        let reach = min(160, length * 0.45)
        let swing = (Double(seed % 200) / 100 - 1) * .pi / 12
        let first = Self.offset(a, angle: from.angle + swing, distance: reach)
        let second = Self.offset(b, angle: to.angle - swing, distance: -reach)
        let rest = (0...6).map { index in
            let t = CGFloat(index) / 6
            let left = Self.mix(Self.mix(a, first, t), Self.mix(first, second, t), t)
            let right = Self.mix(Self.mix(first, second, t), Self.mix(second, b, t), t)
            return Self.mix(left, right, t)
        }
        if knots.isEmpty {
            knots = rest[1..<6].map {
                Knot(horizontal: KaraokeSpring(position: $0.x, frequency: 4, damping: 0.57),
                     vertical: KaraokeSpring(position: $0.y, frequency: 4, damping: 0.57))
            }
        }
        let prior = [a] + knots.map { CGPoint(x: $0.horizontal.position, y: $0.vertical.position) } + [b]
        let slack = max(4, min(56, length * 0.21))
        for index in 1..<6 {
            let base = rest[index]
            let x = base.x + 0.39 * (prior[index - 1].x + prior[index + 1].x - rest[index - 1].x - rest[index + 1].x)
            let y = base.y + 0.39 * (prior[index - 1].y + prior[index + 1].y - rest[index - 1].y - rest[index + 1].y)
            var knot = knots[index - 1]
            let dx = knot.horizontal.step(goal: x, dt: delta, snap: false) - base.x
            let dy = knot.vertical.step(goal: y, dt: delta, snap: false) - base.y
            let distance = hypot(dx, dy)
            if distance > slack {
                knot.horizontal.position = base.x + dx * slack / distance
                knot.vertical.position = base.y + dy * slack / distance
                knot.horizontal.velocity *= 0.5
                knot.vertical.velocity *= 0.5
            }
            knots[index - 1] = knot
        }

        let points = [a] + knots.map { CGPoint(x: $0.horizontal.position, y: $0.vertical.position) } + [b]
        let handles = points.indices.map { index -> CGPoint in
            let point = points[index]
            if index == 0 || index == 6 {
                let endpoint = index == 0 ? points[1] : points[5]
                let angle = index == 0 ? from.angle : to.angle
                return Self.offset(.zero, angle: angle, distance: Self.distance(point, endpoint) / 3)
            }
            let before = points[index - 1], after = points[index + 1]
            let reach = 0.48 * min(Self.distance(point, before), Self.distance(point, after))
            let gain = min(1 / 6, reach / max(1, Self.distance(before, after)))
            return CGPoint(x: (after.x - before.x) * gain, y: (after.y - before.y) * gain)
        }
        var curve = Path()
        curve.move(to: a)
        for index in 0..<6 {
            let point = points[index], next = points[index + 1]
            let outgoing = handles[index], incoming = handles[index + 1]
            curve.addCurve(to: next, control1: CGPoint(x: point.x + outgoing.x, y: point.y + outgoing.y),
                           control2: CGPoint(x: next.x - incoming.x, y: next.y - incoming.y))
        }
        var ink = Path()
        ink.move(to: Self.mix(from.entry, from.exit, 0.5))
        ink.addLine(to: a)
        if reveal < wordAt {
            ink.addPath(curve.trimmedPath(from: 0, to: reveal / wordAt))
        } else {
            ink.addPath(curve)
            ink.move(to: b)
            ink.addLine(to: Self.mix(b, to.exit, (reveal - wordAt) / (1 - wordAt)))
        }
        return trim > 0 ? ink.trimmedPath(from: trim, to: 1) : ink
    }

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private static func offset(_ point: CGPoint, angle: CGFloat, distance: CGFloat) -> CGPoint {
        CGPoint(x: point.x + cos(angle) * distance, y: point.y + sin(angle) * distance)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
