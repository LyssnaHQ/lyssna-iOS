import CoreMotion
import simd
import SwiftUI
import UIKit

struct SpaceGravityLyrics: View {
    let document: LyricDocument
    let settings: LyssnaSettings
    let position: () -> TimeInterval
    var seek: ((TimeInterval) -> Void)?
    @Environment(\.scenePhase) private var scenePhase
    @State private var simulation = GravitySimulation()
    @State private var motion = GravityMotion()
    @GestureState private var touchBegan = false

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1 / 60, paused: scenePhase != .active)) { _ in
                let snapshot = simulation.step(document, at: position(), frame: ProcessInfo.processInfo.systemUptime,
                                               size: geometry.size, settings: settings, motion: motion.sample)
                ZStack(alignment: .topLeading) {
                    if settings.gravityLinks {
                        snapshot.links.stroke(.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    }
                    ForEach(snapshot.words) { word in
                        Text(verbatim: word.text)
                            .font(settings.font.sized(word.fontSize, weight: .bold))
                            .foregroundStyle(.white)
                            .opacity(word.opacity)
                            .shadow(color: .white.opacity(word.glow), radius: 8)
                            .fixedSize()
                            .rotationEffect(.radians(word.angle))
                            .position(word.position)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
        }
        .background { GravityWindow(motion: motion).allowsHitTesting(false) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 9)
            .updating($touchBegan) { _, began, _ in began = true }
            .onChanged { simulation.moveTouch(to: $0.location) }
            .onEnded {
                simulation.endTouch(at: $0.location, predicted: $0.predictedEndLocation)
            })
        .simultaneousGesture(SpatialTapGesture().onEnded { event in
            if let time = simulation.timestamp(at: event.location) { seek?(time) }
        }, including: seek == nil || document.timing == .text ? .none : .all)
        .onChange(of: touchBegan) { _, began in if !began { simulation.clearTouch() } }
        .onChange(of: scenePhase, initial: true) { _, phase in motion.setActive(phase == .active) }
        .onDisappear { motion.setActive(false) }
        .accessibilityLabel("Space Gravity lyrics")
    }
}

@MainActor private final class GravityMotion {
    private let manager = CMMotionManager()
    weak var anchor: UIView?

    struct Sample {
        var force = SIMD2<Double>.zero
        var spin = 0.0
    }

    func setActive(_ active: Bool) {
        if active, manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive,
           Bundle.main.object(forInfoDictionaryKey: "NSMotionUsageDescription") != nil {
            manager.deviceMotionUpdateInterval = 1 / 60
            manager.startDeviceMotionUpdates(using: .xArbitraryZVertical)
        } else if !active, manager.isDeviceMotionActive {
            manager.stopDeviceMotionUpdates()
        }
    }

    var sample: Sample {
        guard manager.isDeviceMotionActive, let motion = manager.deviceMotion else { return Sample() }
        let acceleration = motion.userAcceleration
        let gravity = motion.gravity
        let x = gravity.x * 74 - acceleration.x * 540
        let y = gravity.y * 74 - acceleration.y * 540
        let force: SIMD2<Double>
        switch anchor?.window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: force = .init(y, x)
        case .landscapeRight: force = .init(-y, -x)
        case .portraitUpsideDown: force = .init(-x, y)
        default: force = .init(x, -y)
        }
        let spin = motion.rotationRate.z
        guard force.x.isFinite, force.y.isFinite, spin.isFinite else { return Sample() }
        return Sample(force: force.clamped(lowerBound: .init(repeating: -720), upperBound: .init(repeating: 720)),
                      spin: min(4, max(-4, spin)))
    }
}

private struct GravityWindow: UIViewRepresentable {
    let motion: GravityMotion

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        motion.anchor = view
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

@MainActor private final class GravitySimulation {
    struct Frame {
        var links = Path()
        var words = [VisibleWord]()
    }

    struct VisibleWord: Identifiable {
        let id: Int
        let text: String
        let fontSize: Double
        let position: CGPoint
        let angle: Double
        let opacity: Double
        let glow: Double
    }

    private struct Word {
        let id: Int
        let line: Int
        let text: String
        let from: TimeInterval
        let to: TimeInterval
        let lineStart: TimeInterval
        let backing: Bool
    }

    private struct Particle {
        let word: Word
        let born: TimeInterval
        var point: SIMD2<Double>
        var velocity: SIMD2<Double>
        var angle: Double
        var spin: Double
        var extent: SIMD2<Double>
        var fit: Double
        var retiring: TimeInterval?

        var rotatedExtent: SIMD2<Double> {
            let horizontal = abs(cos(angle))
            let vertical = abs(sin(angle))
            return .init(extent.x * horizontal + extent.y * vertical, extent.x * vertical + extent.y * horizontal)
        }
    }

    private var lines = [LyricLine]()
    private var words = [[Word]]()
    private var vocalEnds = [TimeInterval]()
    private var leadIndices = [Int]()
    private var particles = [Int: Particle]()
    private var drawOrder = [Int]()
    private var lastFrame: TimeInterval?
    private var lastPosition: TimeInterval?
    private var viewport = CGSize.zero
    private var touch: CGPoint?
    private var typography: Typography?

    private struct Typography: Equatable {
        let font: StageFont
        let scale: Double
        let letterCase: LyricWordCase
    }

    func step(_ document: LyricDocument, at time: TimeInterval, frame: TimeInterval, size: CGSize,
              settings: LyssnaSettings, motion: GravityMotion.Sample) -> Frame {
        guard size.width >= 24, size.height >= 28 else { return Frame() }
        let dt = min(1 / 24, max(0, frame - (lastFrame ?? frame)))
        let jumped = lastPosition.map { time < $0 - 0.1 || abs(time - $0) > 0.65 } ?? false
        if document.lines != lines { configure(document.lines) }
        let typography = Typography(font: settings.font, scale: settings.fontSize, letterCase: settings.wordCase)
        if jumped || viewport != size || self.typography != typography { particles.removeAll() }
        self.typography = typography
        viewport = size
        lastFrame = frame
        lastPosition = time

        let lead = leadIndices.last { lines[$0].start <= time && time < vocalEnds[$0] }
            ?? leadIndices.first { lines[$0].start > time }
            ?? leadIndices.last
        guard let lead else { return Frame() }
        let fontSize = min(35, max(15, size.width * 0.072)) * min(1.7, max(0.7, settings.fontSize))
        let limit = max(12, min(52, Int((size.width * size.height / 8_000 + 12) * settings.gravityDensity / 100)))
        let nearby = visibleWords(lead: lead, time: time, limit: limit)
        let desired = Set(nearby.map(\.id))
        for id in Array(particles.keys) {
            guard var particle = particles[id] else { continue }
            if desired.contains(id) {
                particle.retiring = nil
            } else if frame - (particle.retiring ?? frame) >= 0.7 {
                particles.removeValue(forKey: id)
                continue
            } else {
                particle.retiring = particle.retiring ?? frame
            }
            particles[id] = particle
        }

        for word in nearby where particles[word.id] == nil {
            let size = word.backing ? fontSize * 0.62 : fontSize
            let metrics = settings.font.wordSize(settings.wordCase.apply(word.text), size: size)
            particles[word.id] = makeParticle(word, frame: frame, width: metrics.width, height: metrics.height)
        }
        drawOrder = particles.keys.sorted()
        advance(dt: dt, time: frame, motion: motion)
        let rendered = drawOrder.compactMap { particles[$0] }.map {
            visibleWord($0, at: time, lead: lead, frame: frame, fontSize: fontSize, wordCase: settings.wordCase)
        }
        return Frame(links: settings.gravityLinks ? links(at: time, lead: lead) : Path(), words: rendered)
    }

    func moveTouch(to point: CGPoint) { touch = point }
    func clearTouch() { touch = nil }

    func endTouch(at point: CGPoint, predicted: CGPoint) {
        let throwVelocity = SIMD2<Double>(predicted.x - point.x, predicted.y - point.y) * 2.2
        for id in drawOrder {
            guard var particle = particles[id] else { continue }
            let distance = length(particle.point - .init(point.x, point.y))
            particle.velocity += throwVelocity * max(0, 1 - distance / 190)
            particles[id] = particle
        }
        clearTouch()
    }

    func timestamp(at point: CGPoint) -> TimeInterval? {
        drawOrder.reversed().compactMap { particles[$0] }.first { particle in
            let delta = simd_abs(particle.point - SIMD2<Double>(point.x, point.y))
            let outline = particle.rotatedExtent
            return particle.retiring == nil && delta.x <= outline.x + 8 && delta.y <= outline.y + 8
        }?.word.lineStart
    }

    private func configure(_ newLines: [LyricLine]) {
        particles.removeAll()
        lines = newLines
        vocalEnds = lines.map(\.vocalEnd)
        leadIndices = lines.indices.filter { !lines[$0].backing }
        if leadIndices.isEmpty { leadIndices = Array(lines.indices) }
        var next = 0
        words = lines.enumerated().map { index, line in
            var tokens = [(String, TimeInterval, TimeInterval)]()
            for part in line.words where part.hasTiming && !part.text.stripped.isEmpty {
                if let previous = tokens.last, part.text.first?.isWhitespace == false,
                   previous.0.last?.isWhitespace == false {
                    tokens[tokens.count - 1] = (previous.0 + part.text, previous.1, part.end)
                } else {
                    tokens.append((part.text, part.start, part.end))
                }
            }
            if tokens.isEmpty {
                let pieces = line.text.split(whereSeparator: \.isWhitespace)
                let step = max(0, line.end - line.start) / Double(max(1, pieces.count))
                tokens = pieces.enumerated().map { offset, text in
                    (String(text), line.start + step * Double(offset), line.start + step * Double(offset + 1))
                }
            }
            return tokens.map { token in
                defer { next += 1 }
                return Word(id: next, line: index, text: token.0.stripped, from: token.1, to: token.2,
                            lineStart: line.start, backing: line.backing)
            }
        }
    }

    private func visibleWords(lead: Int, time: Double, limit: Int) -> [Word] {
        let neighbors = lines.indices.filter { index in
            index != lead && ((lines[index].start <= time && time < vocalEnds[index])
                || abs(index - lead) <= 2)
        }
        let active = neighbors.filter { lines[$0].start <= time && time < vocalEnds[$0] }
        let idle = neighbors.filter { !active.contains($0) }.sorted { abs($0 - lead) < abs($1 - lead) }
        return Array(([lead] + active + idle).lazy.flatMap { self.words[$0] }.prefix(limit))
    }

    private func makeParticle(_ word: Word, frame: TimeInterval, width: Double, height: Double) -> Particle {
        let seed = Double(word.id)
        let x = 0.16 + fract(0.43 + seed * 0.618034) * 0.68
        let y = 0.13 + fract(0.33 + seed * 0.754878) * 0.74
        let radians = seed * 2.39996
        let fit = min(1, (viewport.width - 14) / max(1, width))
        let extent = SIMD2(width * fit * 0.5 + 4, max(8, height * fit * 0.53 + 2))
        return Particle(word: word, born: frame, point: .init(x * viewport.width, y * viewport.height),
                        velocity: .init(cos(radians) * 33, sin(radians) * 29), angle: sin(radians) * 0.14,
                        spin: sin(seed * 1.13) * 0.24, extent: extent, fit: fit)
    }

    private func advance(dt: TimeInterval, time: TimeInterval, motion: GravityMotion.Sample) {
        for id in drawOrder {
            guard var p = particles[id] else { continue }
            let rhythm = time * 0.75 + Double(id)
            var force = motion.force + SIMD2(cos(rhythm) * 10, sin(rhythm) * 10)
            if let touch {
                let delta = p.point - .init(touch.x, touch.y)
                let distance = length(delta)
                if distance > 0.1 && distance < 120 { force += delta / distance * (120 - distance) * 3.4 }
            }
            p.velocity = (p.velocity + force * dt) * exp(-0.58 * dt)
            let speed = length(p.velocity)
            if speed > 390 { p.velocity *= 390 / speed }
            p.point += p.velocity * dt
            p.angle += (p.spin + motion.spin * 0.43) * dt
            constrain(&p)
            particles[id] = p
        }
        for (start, first) in drawOrder.enumerated() {
            for second in drawOrder.dropFirst(start + 1) {
                guard var a = particles[first], var b = particles[second] else { continue }
                let overlap = a.rotatedExtent + b.rotatedExtent - simd_abs(a.point - b.point)
                guard overlap.x > 0, overlap.y > 0 else { continue }
                let axis = overlap.x < overlap.y ? 0 : 1
                let direction: Double = b.point[axis] >= a.point[axis] ? 1 : -1
                a.point[axis] -= direction * overlap[axis] * 0.47
                b.point[axis] += direction * overlap[axis] * 0.47
                let relative = (b.velocity[axis] - a.velocity[axis]) * direction
                if relative < 0 {
                    a.velocity[axis] += relative * direction * 0.87
                    b.velocity[axis] -= relative * direction * 0.87
                }
                constrain(&a)
                constrain(&b)
                particles[first] = a
                particles[second] = b
            }
        }
    }

    private func constrain(_ p: inout Particle) {
        let dimensions = SIMD2<Double>(viewport.width, viewport.height)
        let extent = p.rotatedExtent
        for axis in 0..<2 {
            let lo = min(dimensions[axis] / 2, extent[axis] + 3)
            let hi = dimensions[axis] - lo
            if p.point[axis] < lo { p.point[axis] = lo; p.velocity[axis] = abs(p.velocity[axis]) * 0.84 }
            if p.point[axis] > hi { p.point[axis] = hi; p.velocity[axis] = -abs(p.velocity[axis]) * 0.84 }
        }
    }

    private func links(at time: TimeInterval, lead: Int) -> Path {
        let sung = drawOrder.compactMap { particles[$0] }.filter {
            $0.retiring == nil && $0.word.line == lead && $0.word.from <= time
        }
        return Path { path in
            for (a, b) in zip(sung, sung.dropFirst()) {
                guard length(a.point - b.point) < min(viewport.width, viewport.height) * 0.8 else { continue }
                path.move(to: .init(x: a.point.x, y: a.point.y))
                path.addLine(to: .init(x: b.point.x, y: b.point.y))
            }
        }
    }

    private func visibleWord(_ particle: Particle, at time: TimeInterval, lead: Int, frame: TimeInterval,
                             fontSize: Double, wordCase: LyricWordCase) -> VisibleWord {
        let word = particle.word
        let active = word.from <= time && time < word.to
        let progress = word.to > word.from ? min(1, max(0, (time + 0.07 - word.from) / (word.to - word.from))) : 0
        let fadeIn = min(1, 0.42 + (frame - particle.born) * 4)
        let fadeOut = particle.retiring.map { max(0, 1 - (frame - $0) / 0.7) } ?? 1
        let emphasis = active ? 0.86 + progress * 0.14 : word.line == lead ? 0.76 : 0.43
        return VisibleWord(id: word.id, text: wordCase.apply(word.text),
                           fontSize: fontSize * (word.backing ? 0.62 : 1) * particle.fit,
                           position: CGPoint(x: particle.point.x, y: particle.point.y), angle: particle.angle,
                           opacity: fadeIn * fadeOut * emphasis, glow: active ? 0.27 : 0)
    }

    private func fract(_ number: Double) -> Double { number - floor(number) }
    private func length(_ vector: SIMD2<Double>) -> Double { hypot(vector.x, vector.y) }
}
