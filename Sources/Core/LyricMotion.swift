import Foundation

enum LyricAnimatorPreset: String, Codable, CaseIterable, Identifiable {
    case lyssna = "Lyssna"
    case appleStyle = "AppleStyle"
    case legacy = "Legacy"
    case bouncy = "Bouncy"
    case custom = "Custom"

    var id: Self { self }

    var title: String {
        switch self {
        case .lyssna: return "Lyssna (Default)"
        case .appleStyle: return "Apple Music Style"
        case .legacy: return "Lyssna (Legacy)"
        case .bouncy: return "Bouncy Lyrics"
        case .custom: return "Custom"
        }
    }

    func values(custom: MotionPreset) -> MotionPreset {
        switch self {
        case .lyssna, .appleStyle: return MotionPreset()
        case .legacy: return MotionPreset(wordPeakScale: 1.075)
        case .bouncy:
            return MotionPreset(wordPeakScale: 1.2, letterPeakScale: 1.5, verticalStrength: 15,
                                scaleFrequency: 4, scaleDamping: 0.28, verticalFrequency: 4, verticalDamping: 0.28)
        case .custom: return custom
        }
    }
}

struct MotionPreset: Codable, Equatable {
    var wordPeakScale = 1.0505
    var letterPeakScale = 1.175
    var verticalStrength = 1.0
    var glowStrength = 1.0
    var blurStrength = 1.0
    var scaleFrequency = 0.88
    var scaleDamping = 0.64
    var verticalFrequency = 1.45
    var verticalDamping = 0.4
    var glowFrequency = 1.18
    var glowDamping = 0.56
    var scrollFrequency = 7.0
    var scrollDamping = 1.0
}

enum MotionParameter: String, CaseIterable, Identifiable {
    case wordPeakScale, letterPeakScale, verticalStrength, glowStrength, blurStrength
    case scaleFrequency, scaleDamping, verticalFrequency, verticalDamping, glowFrequency, glowDamping
    case scrollFrequency, scrollDamping

    var id: Self { self }
    var key: WritableKeyPath<MotionPreset, Double> {
        switch self {
        case .wordPeakScale: return \.wordPeakScale
        case .letterPeakScale: return \.letterPeakScale
        case .verticalStrength: return \.verticalStrength
        case .glowStrength: return \.glowStrength
        case .blurStrength: return \.blurStrength
        case .scaleFrequency: return \.scaleFrequency
        case .scaleDamping: return \.scaleDamping
        case .verticalFrequency: return \.verticalFrequency
        case .verticalDamping: return \.verticalDamping
        case .glowFrequency: return \.glowFrequency
        case .glowDamping: return \.glowDamping
        case .scrollFrequency: return \.scrollFrequency
        case .scrollDamping: return \.scrollDamping
        }
    }

    var title: String {
        switch self {
        case .wordPeakScale: return "Word peak scale"
        case .letterPeakScale: return "Emphasis peak scale"
        case .verticalStrength: return "Vertical motion"
        case .glowStrength: return "Glow"
        case .blurStrength: return "Inactive line blur"
        case .scaleFrequency: return "Scale frequency"
        case .scaleDamping: return "Scale damping"
        case .verticalFrequency: return "Vertical frequency"
        case .verticalDamping: return "Vertical damping"
        case .glowFrequency: return "Glow frequency"
        case .glowDamping: return "Glow damping"
        case .scrollFrequency: return "Scroll speed"
        case .scrollDamping: return "Scroll damping"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .wordPeakScale, .letterPeakScale: return 0.5...2
        case .verticalStrength: return 0...15
        case .glowStrength, .blurStrength: return 0...3
        case .scaleFrequency, .verticalFrequency, .glowFrequency: return 0.1...10
        case .scrollFrequency: return 2...20
        case .scaleDamping, .verticalDamping, .glowDamping, .scrollDamping: return 0.05...2
        }
    }

    static let desktop = allCases.filter { $0 != .scrollFrequency && $0 != .scrollDamping }
}

extension MotionPreset {
    init(from decoder: any Decoder) throws {
        self.init()
        let fields = try decoder.container(keyedBy: Key.self)
        for parameter in MotionParameter.allCases {
            if let value = try fields.decodeIfPresent(Double.self, forKey: Key(parameter.rawValue)) {
                self[keyPath: parameter.key] = value
            }
        }
        if !fields.contains(Key("verticalStrength")), let lift = try fields.decodeIfPresent(Double.self, forKey: Key("lift")) {
            verticalStrength = lift / 0.55
        }
        if !fields.contains(Key("scrollFrequency")), let response = try fields.decodeIfPresent(Double.self, forKey: Key("response")) {
            scrollFrequency = 7 * (0.22 + 0.55 * 0.44) / (0.22 + 0.55 * max(0, min(1, response)))
        }
        if !fields.contains(Key("scrollDamping")), let damping = try fields.decodeIfPresent(Double.self, forKey: Key("damping")), damping != 0.78 {
            scrollDamping = 0.5 + 0.5 * damping
        }
        normalize()
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        for parameter in MotionParameter.allCases {
            try fields.encode(self[keyPath: parameter.key], forKey: Key(parameter.rawValue))
        }
    }

    mutating func normalize() {
        let defaults = MotionPreset()
        for parameter in MotionParameter.allCases {
            let value = self[keyPath: parameter.key]
            self[keyPath: parameter.key] = value.isFinite
                ? min(parameter.range.upperBound, max(parameter.range.lowerBound, value))
                : defaults[keyPath: parameter.key]
        }
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { return nil }
    }
}

struct LyricMotionState: Equatable {
    var scale = 1.0
    var lift = 0.0
    var glow = 0.0
    var edge = -0.2
}

struct LyricMotionCue: Equatable {
    var start: TimeInterval
    var end: TimeInterval
    var letters = 0
    var rippleRange: ClosedRange<TimeInterval>?

    var valid: Bool { start.isFinite && end.isFinite && start >= 0 && end > start }
    var motionEnd: TimeInterval { letters > 0 ? end - 0.25 : end }

    static func progress(_ time: TimeInterval, start: TimeInterval, end: TimeInterval) -> Double {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return 0 }
        return min(1, max(0, (time - start) / (end - start)))
    }
}

struct LyricCueFrame {
    var word: LyricMotionState
    var letters: [LyricMotionState]
}

struct LyricAnimationTime: Equatable {
    let position: TimeInterval
    let frame: TimeInterval
}

struct LyricAnimatorStyle: Equatable {
    var values = MotionPreset()
    var legacy = false
    var appleStyle = false
    var simple = false
    var reduceMotion = false
    var strength = 1.0

    var feather: Double { appleStyle ? 0.36 : simple ? 0.3 : 0.2 }
}

/// Playback state for one displayed line. Only sung and settling cues allocate
/// springs. Text layout and playback time stay outside the physics.
final class LyricLineAnimator {
    private var style: LyricAnimatorStyle?
    private var curves: Curves?
    private var previous: LyricAnimationTime?
    private var springs = [Int: CueSprings]()
    private var lastFrames = [Int: LyricCueFrame]()

    func reset() {
        previous = nil
        springs.removeAll(keepingCapacity: true)
        lastFrames.removeAll(keepingCapacity: true)
    }

    func frames(for cues: [LyricMotionCue], time: LyricAnimationTime, style: LyricAnimatorStyle) -> [Int: LyricCueFrame] {
        if style != self.style {
            self.style = style
            curves = style.appleStyle ? nil : Curves(style.values)
            reset()
        }
        if let previous, time.position < previous.position - 0.04 ||
            abs(time.position - previous.position) > 0.25 + max(0, time.frame - previous.frame) * 1.5 {
            reset()
        }
        if previous == time { return lastFrames }
        let seconds = min(0.1, max(0, time.frame - (previous?.frame ?? time.frame - 1 / 60)))
        previous = time
        if style.appleStyle {
            var visible = [Int: LyricCueFrame]()
            for (index, cue) in cues.enumerated() where cue.valid && cue.start <= time.position && time.position < cue.end {
                visible[index] = appleFrame(for: cue, position: time.position, style: style)
            }
            lastFrames = visible
            return visible
        }
        guard let curves else { return [:] }

        let current = time.position + (style.simple ? 0 : 0.09)
        var visible = [Int: LyricCueFrame]()
        for (index, cue) in cues.enumerated() where cue.valid {
            // A newly reached cue begins at rest. Retain its springs through
            // the tail so pauses and the following word don't snap it flat.
            guard current >= cue.start - 0.08, current <= cue.motionEnd + 1.2 else {
                springs[index] = nil
                continue
            }
            let at = LyricMotionCue.progress(current, start: cue.start, end: cue.motionEnd)
            let edge = at >= 1 ? 1 : (style.simple ? -0.5 : -0.2) + 1.2 * at
            let goal = style.simple
                ? LyricMotionState(lift: 0.01 - 0.043 * at, edge: edge)
                : LyricMotionState(scale: curves.scale(at), lift: curves.lift(at), glow: curves.glow(at), edge: edge)
            var state = springs[index] ?? CueSprings(letters: cue.letters)
            let word = state.word.advance(goal, seconds: seconds, style: style)
            let letters = letterFrames(for: cue, at: at, curves: curves, seconds: seconds, style: style, state: &state)
            visible[index] = LyricCueFrame(word: word, letters: letters)
            if !style.reduceMotion { springs[index] = state }
        }
        lastFrames = visible
        return visible
    }

    private func appleFrame(for cue: LyricMotionCue, position: TimeInterval, style: LyricAnimatorStyle) -> LyricCueFrame {
        let elapsed = position - cue.start
        let duration = max(0.001, cue.end - cue.start)
        let motionStrength = style.reduceMotion ? 0 : style.strength
        func highlight(_ progress: Double, glow: Double) -> LyricMotionState {
            let coverage = min(1, max(0, progress))
            let halo = glow * motionStrength * smoothRamp(coverage * 3) * smoothRamp((1 - coverage) * 3)
            return LyricMotionState(glow: halo, edge: (1 + style.feather) * coverage - style.feather)
        }
        let word = highlight(elapsed / duration, glow: 0.18)
        guard cue.letters > 0 else { return LyricCueFrame(word: word, letters: []) }
        let group = cue.rippleRange ?? cue.start...cue.end
        let envelope = smoothRamp((position - group.lowerBound) / 0.12) * smoothRamp((group.upperBound - position) / 0.12)
        let letterDuration = duration / Double(cue.letters)
        let letters = (0..<cue.letters).map { index in
            let start = Double(index) * letterDuration
            var letter = highlight((elapsed - start) / letterDuration, glow: 0.24)
            let distance = abs(elapsed - start - 0.5 * letterDuration)
            let wave = 1 - smoothRamp(distance / max(0.11, letterDuration * 0.8))
            letter.lift = -0.016 * wave * envelope * motionStrength
            return letter
        }
        return LyricCueFrame(word: word, letters: letters)
    }

    private func smoothRamp(_ value: Double) -> Double {
        let phase = min(1, max(0, value))
        return phase * phase * (3 - 2 * phase)
    }

    private func letterFrames(for cue: LyricMotionCue, at progress: Double, curves: Curves, seconds: TimeInterval,
                              style: LyricAnimatorStyle, state: inout CueSprings) -> [LyricMotionState] {
        guard cue.letters > 0 else { return [] }
        let slot = progress * Double(cue.letters)
        let current = min(cue.letters - 1, Int(slot))
        let within = slot - Double(current)
        return (0..<cue.letters).map { index in
            let edge: Double
            if progress >= 1 || index < current { edge = 1 }
            else if index > current { edge = style.simple ? -0.5 : -0.2 }
            else { edge = style.simple ? -0.5 + 1.2 * within : -0.2 + 1.2 * sin(within * .pi / 2) }

            var goal = LyricMotionState(edge: edge)
            if !style.simple, progress > 0, progress < 1, index <= current {
                let distance = Double(current - index)
                let falloff = 1 / (1 + pow(distance, 2.8))
                goal.scale += (curves.letterScale(within) - 1) * falloff
                goal.lift = curves.letterLift(within) * 2 * falloff
                goal.glow = curves.glow(within) / (1 + 0.9 * distance)
            }
            return state.letters[index].advance(goal, seconds: seconds, style: style, settling: progress >= 1)
        }
    }

    private struct CueSprings {
        var word = Springs(lift: Spring(position: 0.01))
        var letters: [Springs]
        init(letters: Int) { self.letters = Array(repeating: Springs(), count: letters) }
    }

    private struct Springs {
        var scale = Spring(position: 1)
        var lift = Spring(position: 0)
        var glow = Spring(position: 0)

        mutating func advance(_ goal: LyricMotionState, seconds: TimeInterval, style: LyricAnimatorStyle,
                              settling: Bool = false) -> LyricMotionState {
            let animate = !style.reduceMotion && style.strength > 0
            guard animate else { return LyricMotionState(edge: goal.edge) }
            let values = style.values
            let scaleDamping = settling ? max(1, values.scaleDamping) : values.scaleDamping
            let verticalDamping = settling ? max(1, values.verticalDamping) : values.verticalDamping
            let dt = seconds * style.strength
            scale.advance(to: goal.scale, dt: dt, hertz: values.scaleFrequency, damping: scaleDamping)
            lift.advance(to: goal.lift, dt: dt, hertz: values.verticalFrequency, damping: verticalDamping)
            glow.advance(to: goal.glow, dt: dt, hertz: values.glowFrequency, damping: values.glowDamping)
            return LyricMotionState(scale: 1 + (scale.position - 1) * style.strength,
                                    lift: lift.position * style.strength,
                                    glow: max(0, glow.position) * style.strength, edge: goal.edge)
        }
    }

    /// Analytic damped oscillator as used by Lyssna Desktop and Fraktality/spr.
    private struct Spring {
        var position: Double
        var velocity = 0.0

        mutating func advance(to goal: Double, dt: TimeInterval, hertz: Double, damping: Double) {
            let frequency = hertz * 2 * Double.pi
            let offset = position - goal
            let speed = velocity
            if abs(damping - 1) < 0.0001 {
                let decay = exp(-frequency * dt)
                let combined = speed + frequency * offset
                position = goal + (offset + combined * dt) * decay
                velocity = (speed - frequency * combined * dt) * decay
            } else if damping < 1 {
                let damped = frequency * sqrt(1 - damping * damping)
                let rate = frequency * damping
                let phase = sin(damped * dt) / damped
                let cosine = cos(damped * dt)
                let decay = exp(-rate * dt)
                position = goal + (offset * cosine + (speed + offset * rate) * phase) * decay
                velocity = (speed * cosine - (speed * rate + offset * frequency * frequency) * phase) * decay
            } else {
                let root = sqrt(damping * damping - 1)
                let slow = -frequency * (damping - root)
                let fast = -frequency * (damping + root)
                let slowPart = (speed - offset * fast) / (slow - fast) * exp(slow * dt)
                let fastPart = (offset - (speed - offset * fast) / (slow - fast)) * exp(fast * dt)
                position = goal + slowPart + fastPart
                velocity = slow * slowPart + fast * fastPart
            }
        }
    }

    private struct Curves {
        let scale: Spline
        let letterScale: Spline
        let lift: Spline
        let letterLift = Spline([(0, 0), (0.9, -1.0 / 56), (1, 0)])
        let glow: Spline

        init(_ values: MotionPreset) {
            scale = Spline([(0, 1), (0.7, values.wordPeakScale), (1, 1)])
            letterScale = Spline([(0, 1), (0.7, values.letterPeakScale), (1, 1)])
            lift = Spline([(0, 0.01), (0.9, -values.verticalStrength / 60), (1, 0)])
            glow = Spline([(0, 0), (0.15, values.glowStrength), (0.6, values.glowStrength), (1, 0)])
        }
    }

    private struct Spline {
        var points: [(x: Double, y: Double)]
        var curvature: [Double]

        init(_ points: [(Double, Double)]) {
            self.points = points
            curvature = Array(repeating: 0, count: points.count)
            var upper = curvature
            for index in 1..<(points.count - 1) {
                let left = points[index].0 - points[index - 1].0
                let right = points[index + 1].0 - points[index].0
                let divisor = 2 * (left + right) - left * upper[index - 1]
                let delta = (points[index + 1].1 - points[index].1) / right
                    - (points[index].1 - points[index - 1].1) / left
                upper[index] = right / divisor
                curvature[index] = (6 * delta - left * curvature[index - 1]) / divisor
            }
            for index in (1..<(points.count - 1)).reversed() {
                curvature[index] -= upper[index] * curvature[index + 1]
            }
        }

        func callAsFunction(_ position: Double) -> Double {
            if position <= 0 { return points[0].y }
            let end = points.count - 1
            if position >= 1 { return points[end].y }
            let next = points.indices.dropFirst().first { position <= points[$0].x } ?? end
            let a = points[next - 1], b = points[next]
            let width = b.x - a.x
            let t = (position - a.x) / width
            let left = 1 - t
            let bend = ((left * left * left - left) * curvature[next - 1] + (t * t * t - t) * curvature[next])
            return left * a.y + t * b.y + bend * width * width / 6
        }
    }
}
