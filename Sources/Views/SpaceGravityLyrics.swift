import SwiftUI
import UIKit
import NaturalLanguage

/// Space Gravity uses the UIKit simulation and glyph renderer from Lyssna iOS legacy.
struct SpaceGravityLyrics: UIViewRepresentable {
    let document: LyricDocument
    let settings: LyssnaSettings
    let position: () -> TimeInterval
    var seek: ((TimeInterval) -> Void)?
    var interact: () -> Void = {}
    var spectrum: LyricSpectrumSurface? = nil

    func makeUIView(context: Context) -> KaraokeGravityField { KaraokeGravityField() }

    func updateUIView(_ view: KaraokeGravityField, context: Context) {
        view.position = position
        view.seekTo = seek
        view.interact = interact
        view.spectrum = spectrum
        view.configure(lines: document.lines, appearance: GravityAppearance(settings: settings))
    }

    static func dismantleUIView(_ view: KaraokeGravityField, coordinator: ()) { view.stop() }
}

struct SpaceGravityAnnotations: View {
    let document: LyricDocument
    let settings: LyssnaSettings
    let playback: Playback
    let offset: TimeInterval
    let rainbow: Bool

    var body: some View {
        let readings = settings.effects.contains(.romanization)
        let translations = settings.effects.contains(.translations)
        let annotated = document.lines.filter {
            (readings && !$0.romanization.isEmpty) || (translations && !$0.translation.isEmpty)
        }
        if !annotated.isEmpty {
            LyricPlaybackTimeline(playing: playback.playing, framesPerSecond: min(30, settings.animationFrameRate),
                                  animatesWhilePaused: rainbow) { frame in
                let position = playback.time(at: frame) - offset
                let active = annotated.filter { $0.start <= position && position < $0.vocalEnd }
                if !active.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(active) { line in
                            if readings, !line.romanization.isEmpty {
                                annotation(line.romanization, words: line.romanizedWords, at: position, label: "Romanization")
                            }
                            if translations, !line.translation.isEmpty {
                                annotation(line.translation, words: line.displayTranslationWords, at: position, label: "Translation")
                            }
                        }
                    }
                    .font(settings.effectiveInterfaceFont.styled(.callout, size: 16, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .modifier(LyricRainbow(frame: rainbow ? frame : nil))
                }
            }
        }
    }

    private func annotation(_ text: String, words: [LyricWord]?, at position: TimeInterval, label: String) -> some View {
        var styled = AttributedString(text)
        if let words, words.contains(where: \.hasTiming) {
            styled = AttributedString()
            for word in words {
                var segment = AttributedString(word.text)
                segment.foregroundColor = .white.opacity(word.hasTiming && position < word.start ? 0.55 : 1)
                styled += segment
            }
        }
        return Text(styled)
            .foregroundStyle(.white)
            .accessibilityLabel("\(label). \(text)")
    }
}

struct GravityAppearance: Equatable {
    enum Alignment { case automatic, leading, trailing }

    static let textScaleBaseline = 0.95
    let textScale: Double
    let textAlignment: Alignment
    let font: StageFont
    let flipDuet: Bool
    let showsLinks: Bool
    let highlighter: Bool
    let markerRGB: Int?
    let density: Double
    let linkWidth: Double
    let framesPerSecond: Int

    init(settings: LyssnaSettings) {
        textScale = settings.fontSize
        switch settings.lyricAlignment {
        case .natural: textAlignment = .automatic
        case .leading: textAlignment = .leading
        case .trailing: textAlignment = .trailing
        }
        font = settings.effectiveLyricFont
        flipDuet = settings.flipDuet
        highlighter = settings.effects.contains(.highlighter)
        showsLinks = highlighter && settings.gravityLinks
        markerRGB = settings.markerRGB
        density = settings.gravityDensity / 100
        linkWidth = settings.gravityLinkWidth / 100
        framesPerSecond = settings.animationFrameRate
    }
}

struct KaraokeSyllableDto: Equatable {
    var text: String
    var startMs: Int
    var endMs: Int
    var isPartOfWord: Bool
    var singer: Singer?
}

private func gravityMilliseconds(_ seconds: TimeInterval) -> Int {
    guard seconds.isFinite else { return 0 }
    return Int((min(360_000, max(-360_000, seconds)) * 1_000).rounded())
}

private struct KaraokeLineLayout {
    let words: [[KaraokeSyllableDto]]
    let startMs: Int
    let endMs: Int
    var isRTL = false
    var isInterlude = false
    var isOppositeAligned = false
    var isBackground = false
    var singer: Singer = .lead
    var namedVoices: LyricSectionVoices.Row?

    static func prepare(_ lines: [LyricLine], flipDuet: Bool) -> [Self] {
        let duet = lines.contains { !$0.backing && $0.singer == .duet }
        let singers = Dictionary(lines.map { ($0.id, $0.singer) }, uniquingKeysWith: { first, _ in first })
        let voices = LyricSectionVoices(lines)
        var result = [Self]()
        var priorEnd = 0
        for line in lines {
            let start = gravityMilliseconds(line.start)
            let end = max(start + 1, gravityMilliseconds(line.vocalEnd))
            if !line.backing && start - priorEnd >= 2_500 {
                result.append(Self(words: [], startMs: priorEnd, endMs: start, isInterlude: true))
            }
            let singer = line.backingFor.flatMap { singers[$0] } ?? line.singer
            let right = strongRightToLeft(line.text)
            result.append(Self(words: groups(line, start: start, end: end),
                               startMs: start, endMs: end, isRTL: right,
                               isOppositeAligned: (singer == .duet) != (flipDuet && duet), isBackground: line.backing,
                               singer: line.singer, namedVoices: voices.rows[line.id]))
            priorEnd = max(priorEnd, end)
        }
        return result
    }

    private static func groups(_ line: LyricLine, start: Int, end: Int) -> [[KaraokeSyllableDto]] {
        var words = [[KaraokeSyllableDto]]()
        var separated = true
        for part in line.words {
            let text = part.text.stripped
            if text.isEmpty {
                if part.text.contains(where: \.isWhitespace) { separated = true }
                continue
            }
            let from = gravityMilliseconds(part.start)
            let to = part.hasTiming ? gravityMilliseconds(part.end) : from
            let syllable = KaraokeSyllableDto(text: text, startMs: from, endMs: to, isPartOfWord: false, singer: part.singer)
            if separated || part.text.first?.isWhitespace == true {
                words.append([syllable])
            } else {
                let group = words.count - 1
                words[group][words[group].count - 1].isPartOfWord = true
                words[group].append(syllable)
            }
            separated = part.text.last?.isWhitespace == true
        }
        if !words.isEmpty { return words }
        return [[KaraokeSyllableDto(text: line.text, startMs: start, endMs: end, isPartOfWord: false)]]
    }

    private static func strongRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
            switch scalar.value {
            case 0x0590...0x08ff, 0xfb1d...0xfdff, 0xfe70...0xfeff, 0x10ec0...0x10eff: return true
            default: return false
            }
        }
        return false
    }
}

// Legacy simulation, Core Motion, and glyph animation adapted from Spicy Lyrics. See bundled notices.
final class KaraokeGravityField: UIView, UIGestureRecognizerDelegate {
    private struct Word {
        let id: Int
        let line: Int
        let parent: Int
        let ordinal: Int?
        let syllables: [KaraokeSyllableDto]
        let startMs: Int
        let endMs: Int
        let dot: Bool
        let previous: Int?
        let marker: UIColor?
    }
    private enum Role: Equatable { case current, next, previous }
    private final class Body {
        let word: Word
        let canvas: KaraokeTextCanvas
        let plan: KaraokeTextPlan
        let seed: UInt32
        let speedMultiplier: CGFloat
        var position: CGPoint
        var velocity: CGVector
        var angle: CGFloat = 0
        var spin: CGFloat
        var scale: CGFloat = 1
        var radius: CGFloat
        var bounces = 0
        var flingUntil: TimeInterval = 0
        var role: Role?
        var roleOpacity: CGFloat = 0
        let born: TimeInterval
        var exiting: TimeInterval?

        init(word: Word, canvas: KaraokeTextCanvas, plan: KaraokeTextPlan, seed: UInt32,
             multiplier: CGFloat, position: CGPoint, born: TimeInterval) {
            self.word = word; self.canvas = canvas; self.plan = plan; self.seed = seed
            speedMultiplier = multiplier; self.position = position; self.born = born
            let direction = gravityRandom(seed &+ 4) * .pi * 2
            let speed = (4.4 + gravityRandom(seed &+ 3) * 5.6) * multiplier
            velocity = CGVector(dx: cos(direction) * speed, dy: sin(direction) * speed)
            spin = (gravityRandom(seed &+ 2) * 2 - 1) * 19 * .pi / 180
            radius = plan.collisionRadius
        }
    }

    private var layouts = [KaraokeLineLayout]()
    private var options = GravityAppearance(settings: LyssnaSettings())
    private var inputLines = [LyricLine]()
    var position: () -> TimeInterval = { 0 }
    var seekTo: ((TimeInterval) -> Void)?
    var interact: () -> Void = {}
    weak var spectrum: LyricSpectrumSurface?
    private var trails = [Int: GravityInkTrail]()
    private var trailLayers = [Int: CAShapeLayer]()
    private var words = [Word]()
    private var leadLines = [Int]()
    private var bodies = [Int: Body]()
    private var linePositions = [Int: [Int: CGPoint]]()
    private var selection = ""
    private var lastSize = CGSize.zero
    private var lastStamp: TimeInterval?
    private var lastReducedMotion: Bool?
    private var staticLayoutDirty = true
    private var displayLink: CADisplayLink?
    private var observers = [NSObjectProtocol]()
    private var fontSize: CGFloat {
        1.3 * CGFloat(GravityAppearance.textScaleBaseline * options.textScale) * min(36, max(28, bounds.width * 0.075))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(revealControls))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
        observers = [
            NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.stop() },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.start() }
        ]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        displayLink?.invalidate()
        KaraokeSpaceMotion.shared.stop(for: self)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    @objc private func revealControls() { interact() }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is KaraokeTextCanvas)
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else { start() }
    }
    private func start() {
        guard displayLink == nil, window != nil, UIApplication.shared.applicationState == .active else { return }
        let relay = KaraokeGravityTick(owner: self)
        let link = CADisplayLink(target: relay, selector: #selector(KaraokeGravityTick.tick(_:)))
        link.preferredFramesPerSecond = options.framesPerSecond
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastStamp = nil
    }
    func stop() {
        displayLink?.invalidate(); displayLink = nil
        lastStamp = nil
        KaraokeSpaceMotion.shared.stop(for: self)
    }

    func configure(lines: [LyricLine], appearance: GravityAppearance) {
        guard inputLines != lines || options != appearance else { return }
        inputLines = lines
        options = appearance
        displayLink?.preferredFramesPerSecond = appearance.framesPerSecond
        layouts = KaraokeLineLayout.prepare(lines, flipDuet: options.flipDuet)
        for body in bodies.values { body.canvas.removeFromSuperview() }
        bodies.removeAll()
        updateTrailLayers(keeping: [])
        accessibilityElements = nil
        linePositions.removeAll()
        words.removeAll()
        leadLines.removeAll()
        selection = ""
        var ordinal = 0, parent = 0
        var previousLead: Int?
        let fixedMarker = options.markerRGB.map { UIColor(LyssnaColor.rgb($0)) }
        for (index, line) in layouts.enumerated() {
            var previousBacking: Int?
            if line.isInterlude { previousLead = nil }
            if !line.isBackground && !line.isInterlude { parent = index; leadLines.append(index) }
            let entities: [[KaraokeSyllableDto]]
            if line.isInterlude {
                entities = [(0..<3).map { dot in
                    let duration = max(1, line.endMs - line.startMs)
                    return KaraokeSyllableDto(text: "●", startMs: line.startMs + duration * dot / 3,
                                              endMs: line.startMs + duration * (dot + 1) / 3, isPartOfWord: false)
                }]
            } else {
                entities = line.words.flatMap { gravityWords($0) }
            }
            for syllables in entities where !syllables.isEmpty {
                let lead = !line.isBackground && !line.isInterlude
                let start = syllables.first?.startMs ?? line.startMs
                let end = max(start + 1, syllables.last?.endMs ?? line.endMs)
                let id = words.count
                let singer = syllables.first?.singer ?? line.singer
                let marker: UIColor? = if options.highlighter && !line.isInterlude {
                    fixedMarker ?? line.namedVoices?.color(for: singer).map { UIColor(LyssnaColor.rgb($0)) }
                        ?? UIColor(LyssnaColor.singer(singer))
                } else {
                    nil
                }
                words.append(Word(id: id, line: index, parent: parent, ordinal: lead ? ordinal : nil,
                                  syllables: syllables, startMs: start, endMs: end, dot: line.isInterlude,
                                  previous: lead ? previousLead : previousBacking, marker: marker))
                if lead {
                    ordinal += 1
                    previousLead = id
                } else if line.isBackground {
                    previousBacking = id
                }
            }
        }
        staticLayoutDirty = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1, bounds.size != lastSize else { return }
        if lastSize.width > 1 && abs(lastSize.width - bounds.width) < 0.5 {
            for body in bodies.values {
                body.position.x *= bounds.width / lastSize.width
                body.position.y *= bounds.height / max(1, lastSize.height)
                constrain(body)
            }
        } else {
            for body in bodies.values { body.canvas.removeFromSuperview() }
            bodies.removeAll()
        }
        lastSize = bounds.size
        linePositions.removeAll()
        selection = ""
        staticLayoutDirty = true
    }

    fileprivate func advance(_ stamp: TimeInterval) {
        guard let window, bounds.width > 1, bounds.height > 1, !words.isEmpty,
              convert(bounds, to: window).intersects(window.bounds),
              UIApplication.shared.applicationState == .active else {
            KaraokeSpaceMotion.shared.stop(for: self); lastStamp = nil
            return
        }
        var ancestor: UIView? = self
        while let current = ancestor {
            if current.isHidden || current.alpha <= 0.01 {
                KaraokeSpaceMotion.shared.stop(for: self); lastStamp = nil
                return
            }
            ancestor = current.superview
        }
        let delta = CGFloat(min(0.1, max(0, stamp - (lastStamp ?? stamp))))
        lastStamp = stamp
        let currentMs = gravityMilliseconds(position())
        let reduced = UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning
        if lastReducedMotion != reduced {
            selection = ""; staticLayoutDirty = true; lastReducedMotion = reduced
            accessibilityElements = nil
        }
        select(at: currentMs, now: stamp, reduced: reduced)
        let active = bodies.values.filter { $0.exiting == nil }
        if reduced {
            KaraokeSpaceMotion.shared.stop(for: self)
            if staticLayoutDirty { arrangeStatic(active); staticLayoutDirty = false }
        } else {
            KaraokeSpaceMotion.shared.start(for: self)
            let sample = KaraokeSpaceMotion.shared.sample(for: self, delta: delta)
            for body in active {
                let radial = CGVector(dx: body.position.x - bounds.midX, dy: body.position.y - bounds.midY)
                let distance = max(48, hypot(radial.dx, radial.dy))
                body.velocity.dx += sample.impulse.dx + radial.dx / distance * sample.depthImpulse
                body.velocity.dy += sample.impulse.dy + radial.dy / distance * sample.depthImpulse
                if hypot(sample.impulse.dx, sample.impulse.dy) + abs(sample.depthImpulse) > 20 {
                    body.flingUntil = stamp + 3
                }
            }
            var remaining = delta
            while remaining > 0 {
                let step = min(0.05, remaining)
                remaining -= step
                separate(active, delta: step)
                for body in active {
                    body.velocity.dx += sample.acceleration.dx * 900 * 1.1 * step
                    body.velocity.dy += sample.acceleration.dy * 900 * 1.1 * step
                    let radial = CGVector(dx: body.position.x - bounds.midX, dy: body.position.y - bounds.midY)
                    let distance = max(48, hypot(radial.dx, radial.dy))
                    body.velocity.dx += radial.dx / distance * sample.depth * 600 * step
                    body.velocity.dy += radial.dy / distance * sample.depth * 600 * step
                    body.spin += sample.spin * 1.4 * step
                    let speed = hypot(body.velocity.dx, body.velocity.dy)
                    let maximum: CGFloat = 16 * body.speedMultiplier
                    if speed > maximum {
                        let drag: CGFloat = body.flingUntil > stamp ? 0.16 : 0.6
                        let next = min(1800, maximum + (speed - maximum) * exp(-drag * step))
                        body.velocity.dx *= next / speed; body.velocity.dy *= next / speed
                    }
                    body.velocity.dy -= 0.4 * max(0, (body.position.y / bounds.height - 0.45) / 0.55) * step
                    body.position.x += body.velocity.dx * step
                    body.position.y += body.velocity.dy * step
                    body.spin = min(4, max(-4, body.spin * exp(-0.18 * step)))
                    body.angle = (body.angle + body.spin * step).truncatingRemainder(dividingBy: .pi * 2)
                    constrain(body)
                }
            }
            if delta > 0, let frame = spectrum?.frame(in: self, at: stamp) {
                for body in active where body.born < stamp { collide(body, with: frame) }
            }
        }
        var expired = [Int]()
        let linked = updateLinks(active, leadTime: currentMs, delta: delta)
        for body in bodies.values {
            let role = role(for: body.word, at: currentMs)
            if body.role != role {
                body.role = role
                if role == .current { bringSubviewToFront(body.canvas) }
            }
            let target: CGFloat = role == .current ? 1 : (role == .next ? 0.34 : 0.22)
            body.roleOpacity += (target - body.roleOpacity) * min(1, delta / 0.18)
            let presence: CGFloat
            if let exiting = body.exiting {
                presence = max(0, 1 - CGFloat((stamp - exiting) / 0.18))
                if presence == 0 { expired.append(body.word.id) }
            } else {
                presence = reduced ? 1 : min(1, CGFloat((stamp - body.born) / 0.18))
            }
            body.canvas.alpha = body.roleOpacity * presence
            body.canvas.center = body.position
            body.canvas.transform = CGAffineTransform(rotationAngle: reduced ? 0 : body.angle).scaledBy(x: body.scale, y: body.scale)
            body.canvas.update(plan: body.plan, currentMs: currentMs, active: role == .current,
                               marker: body.word.marker, connected: linked.contains(body.word.id),
                               onSeek: { [weak self, start = body.word.startMs] in
                self?.seek(start)
            })
        }
        for id in expired { bodies.removeValue(forKey: id)?.canvas.removeFromSuperview() }
    }

    private func updateLinks(_ active: [Body], leadTime: Int, delta: TimeInterval) -> Set<Int> {
        guard options.showsLinks else {
            updateTrailLayers(keeping: [])
            return []
        }
        let destinations = active.filter {
            !$0.word.dot && $0.word.previous != nil &&
                leadTime >= $0.word.startMs - 708 && leadTime < $0.word.startMs + 2_280
        }.sorted { $0.word.startMs < $1.word.startMs }
        var retained = Set<Int>()
        var connected = Set<Int>()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for destination in destinations.suffix(10) {
            guard let id = destination.word.previous, let origin = bodies[id], origin.exiting == nil else { continue }
            let first = inkPose(origin), second = inkPose(destination)
            let now = Double(leadTime) / 1_000
            let start = Double(origin.word.startMs) / 1_000
            let next = Double(destination.word.startMs) / 1_000
            var trail = trails[id] ?? GravityInkTrail(from: first, to: second, start: start,
                                                      end: Double(origin.word.endMs) / 1_000, next: next)
            guard now > trail.begin else { continue }
            let reveal = HighlighterTiming.smooth((now - trail.begin) / max(0.001, trail.finish - trail.begin))
            let trimStart = max(trail.finish, start + 2.280)
            let trim = HighlighterTiming.smooth((now - trimStart) / max(0.001, max(trail.finish, next) + 2.280 - trimStart))
            guard trim < 1 else { continue }
            let path = trail.path(from: first, to: second, delta: delta, reveal: reveal, trim: trim, seed: origin.seed)
            let stroke = trailLayers[id] ?? CAShapeLayer()
            if stroke.superlayer == nil {
                layer.insertSublayer(stroke, at: 0)
                trailLayers[id] = stroke
            }
            stroke.fillColor = nil
            stroke.frame = bounds
            stroke.strokeColor = origin.word.marker?.withAlphaComponent(0.64).cgColor
            stroke.path = path.cgPath
            stroke.lineWidth = min(first.width, second.width) * options.linkWidth
            stroke.lineJoin = .round
            trails[id] = trail
            retained.insert(id)
            if reveal >= trail.wordAt { connected.insert(destination.word.id) }
        }
        updateTrailLayers(keeping: retained)
        return connected
    }

    private func updateTrailLayers(keeping retained: Set<Int>) {
        for id in Array(trailLayers.keys) where !retained.contains(id) {
            trailLayers.removeValue(forKey: id)?.removeFromSuperlayer()
            trails.removeValue(forKey: id)
        }
    }

    private func inkPose(_ body: Body) -> GravityInkTrail.Pose {
        let ink = body.plan.inkBounds
        let inset = min(ink.width * 0.25, body.plan.fontSize * 0.14)
        let cosAngle = cos(body.angle), sinAngle = sin(body.angle)
        func project(_ x: CGFloat) -> CGPoint {
            let dx = (x - body.plan.layoutWidth / 2) * body.scale
            let dy = (ink.midY - body.plan.height / 2) * body.scale
            return CGPoint(x: body.position.x + dx * cosAngle - dy * sinAngle,
                           y: body.position.y + dx * sinAngle + dy * cosAngle)
        }
        return .init(entry: project(body.plan.rtl ? ink.maxX - inset : ink.minX + inset),
                     exit: project(body.plan.rtl ? ink.minX + inset : ink.maxX - inset),
                     angle: body.angle + (body.plan.rtl ? .pi : 0), width: max(2, ink.height * body.scale * 0.84))
    }

    private func role(for word: Word, at position: Int) -> Role {
        if word.dot { return .current }
        let line = layouts[word.line]
        let start = line.isBackground ? word.startMs : line.startMs
        let end = line.isBackground ? word.endMs : line.endMs
        return position < start ? .next : (position < end ? .current : .previous)
    }

    private func select(at position: Int, now: TimeInterval, reduced: Bool) {
        let leadWords = words.filter { $0.ordinal != nil }
        let line = leadLines.last(where: { layouts[$0].startMs <= position && position < layouts[$0].endMs })
            ?? leadLines.first(where: { layouts[$0].startMs > position }) ?? leadLines.last
        let anchorWords = leadWords.filter { $0.line == line }
        let anchor = anchorWords.first(where: { position >= $0.startMs && position < $0.endMs })
            ?? anchorWords.first(where: { $0.startMs > position }) ?? anchorWords.last
        let count = min(leadWords.count, min(120, max(12, Int(ceil(bounds.width * bounds.height / 33_334 * options.density)))))
        let first = max(0, min((anchor?.ordinal ?? 0) - (max(1, count) - 1) / 2, leadWords.count - count))
        let dots = words.filter { $0.dot && position >= layouts[$0.line].startMs && position < layouts[$0.line].endMs }
        let key = "\(line ?? -1):\(anchor?.id ?? -1):\(count):\(dots.first?.id ?? -1):\(reduced)"
        guard key != selection else { return }
        selection = key
        var leads = leadWords.filter { word in
            word.line == line || (!reduced && word.ordinal.map { $0 >= first && $0 < first + count } == true)
        }
        // Bound native views and pairwise physics even for malformed song-long lyric lines.
        if leads.count > 120 {
            let center = anchor?.ordinal ?? 0
            leads = Array(leads.sorted { abs(($0.ordinal ?? 0) - center) < abs(($1.ordinal ?? 0) - center) }.prefix(120))
                .sorted { $0.id < $1.id }
        }
        let parents = Set(leads.map { $0.line })
        let backing = words.filter { layouts[$0.line].isBackground && parents.contains($0.parent) }
            .sorted { abs($0.startMs - position) < abs($1.startMs - position) }
        let selected = leads + Array(backing.prefix(max(0, 160 - leads.count - dots.count))) + dots
        let wanted = Set(selected.map { $0.id })
        for body in bodies.values {
            if wanted.contains(body.word.id) { body.exiting = nil; body.canvas.isUserInteractionEnabled = !body.word.dot && seekTo != nil }
            else if body.exiting == nil { body.exiting = now; body.canvas.isUserInteractionEnabled = false }
        }
        for word in selected where bodies[word.id] == nil { spawn(word, now: now) }
        staticLayoutDirty = true
    }

    private func spawn(_ word: Word, now: TimeInterval) {
        let line = layouts[word.line]
        let text = word.syllables.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: word.dot ? " " : "")
        let font = fontSize * (word.dot ? 0.5 : (line.isBackground ? 0.72 : 1))
        let width = min(max(1, bounds.width - 36), ceil((text as NSString).size(withAttributes: [.font: options.font.nativeBold(size: font)]).width) + font * 0.3 + 4)
        let color: UIColor = line.isOppositeAligned ? UIColor(red: 1, green: 140.0 / 255, blue: 168.0 / 255, alpha: 1) : .white
        let plan = KaraokeTextPlan(words: word.dot ? word.syllables.map { [$0] } : [word.syllables], width: width, fontSize: font,
                                   alignment: .leading, rtl: line.isRTL, font: options.font, inkColor: color, isInterlude: word.dot)
        let canvas = KaraokeTextCanvas(frame: CGRect(origin: .zero, size: plan.drawingSize))
        canvas.alpha = 0
        canvas.isUserInteractionEnabled = !word.dot
        if word.dot { canvas.isAccessibilityElement = false }
        addSubview(canvas)
        let starts = Array(Set(words.filter { $0.line == word.line }.map { $0.startMs })).sorted()
        let wpm = starts.count > 1 ? CGFloat(starts.count - 1) * 60_000 / CGFloat(max(1, starts.last! - starts[0])) : 0
        let multiplier = 1 + min(1, max(0, (wpm - 60) / 120)) * 0.75
        let seed = gravityHash("\(line.startMs):\(line.endMs):\(text):\(word.id)")
        let natural = naturalPosition(for: word)
        let position = CGPoint(x: natural.x + (gravityRandom(seed &+ 5) * 2 - 1) * width * 1.35,
                               y: natural.y + (gravityRandom(seed &+ 6) * 2 - 1) * plan.height * 1.35)
        let body = Body(word: word, canvas: canvas, plan: plan, seed: seed, multiplier: multiplier, position: position, born: now)
        bodies[word.id] = body
        constrain(body)
    }

    private func naturalPosition(for word: Word) -> CGPoint {
        if let cached = linePositions[word.line]?[word.id] { return cached }
        let line = layouts[word.line]
        let font = fontSize * (word.dot ? 0.5 : (line.isBackground ? 0.72 : 1))
        let nativeFont = options.font.nativeBold(size: font)
        var rows = [[(id: Int, size: CGSize)]]()
        var row = [(id: Int, size: CGSize)]()
        var rowWidth: CGFloat = 0
        for item in words where item.line == word.line {
            let text = item.syllables.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: item.dot ? " " : "")
            let measured = (text as NSString).size(withAttributes: [.font: nativeFont])
            let size = CGSize(width: min(max(1, bounds.width - 36), ceil(measured.width) + font * 0.3 + 4),
                              height: ceil(nativeFont.lineHeight) + 2)
            if !row.isEmpty, rowWidth + size.width > bounds.width - 36 {
                rows.append(row); row.removeAll(); rowWidth = 0
            }
            row.append((item.id, size)); rowWidth += size.width + 6
        }
        if !row.isEmpty { rows.append(row) }
        let height = rows.reduce(CGFloat.zero) { $0 + ($1.map { $0.size.height }.max() ?? 0) + 12 } - 12
        var y = max(18, (bounds.height - height) / 2)
        var positions = [Int: CGPoint]()
        for row in rows {
            let width = row.reduce(CGFloat.zero) { $0 + $1.size.width } + CGFloat(max(0, row.count - 1)) * 6
            let rowHeight = row.map { $0.size.height }.max() ?? 0
            let rightAligned: Bool
            switch options.textAlignment {
            case .automatic: rightAligned = line.isRTL != line.isOppositeAligned
            case .trailing: rightAligned = !line.isRTL
            case .leading: rightAligned = line.isRTL
            }
            let center = word.dot
            var x: CGFloat = center ? (bounds.width - width) / 2 : (rightAligned ? bounds.width - 18 - width : 18)
            for item in (line.isRTL ? Array(row.reversed()) : row) {
                positions[item.id] = CGPoint(x: x + item.size.width / 2, y: y + rowHeight / 2)
                x += item.size.width + 6
            }
            y += rowHeight + 12
        }
        linePositions[word.line] = positions
        return positions[word.id] ?? CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private func seek(_ milliseconds: Int) {
        seekTo?(Double(milliseconds) / 1_000)
        interact()
    }

    private func separate(_ active: [Body], delta: CGFloat) {
        for index in active.indices {
            for otherIndex in 0..<index {
                let body = active[index], other = active[otherIndex]
                let dx = body.position.x - other.position.x
                let dy = body.position.y - other.position.y
                let distance = max(0.001, hypot(dx, dy))
                let influence = body.radius * body.scale + other.radius * other.scale + 10
                guard distance < influence else { continue }
                let nudge = (influence - distance) / influence * 5 * delta
                body.velocity.dx += dx / distance * nudge; body.velocity.dy += dy / distance * nudge
                other.velocity.dx -= dx / distance * nudge; other.velocity.dy -= dy / distance * nudge
            }
        }
    }

    private func collide(_ body: Body, with frame: LyricSpectrumFrame) {
        let ink = body.plan.inkBounds
            .offsetBy(dx: -body.plan.layoutWidth / 2, dy: -body.plan.height / 2)
            .applying(CGAffineTransform(scaleX: body.scale, y: body.scale))
        guard let contact = frame.contact(center: body.position, ink: ink, angle: body.angle) else { return }
        let approach = max(0, body.velocity.dy + contact.rise)
        let launch = min(360, 62 + approach * 0.52 + contact.depth * 0.5)
        body.position.y -= contact.depth + 0.5
        body.velocity.dy = min(body.velocity.dy, -launch)
        body.velocity.dx += contact.offset * launch * 0.38
        let spin = body.spin + contact.offset * launch * 0.45 * .pi / 180
        let limit: CGFloat = 138 * .pi / 180
        body.spin = min(limit, max(-limit, spin))
        constrain(body)
    }

    private func constrain(_ body: Body) {
        let maximumRadius = max(1, min(bounds.width, bounds.height) * 0.5 - 18)
        body.scale = min(1, maximumRadius / max(1, body.radius))
        let radius = body.radius * body.scale
        guard body.position.x.isFinite, body.position.y.isFinite, body.velocity.dx.isFinite,
              body.velocity.dy.isFinite, body.angle.isFinite, body.spin.isFinite else {
            body.position = CGPoint(x: bounds.midX, y: bounds.midY)
            body.velocity = .zero; body.angle = 0; body.spin = 0
            return
        }
        let left = 18 + radius, right = max(left, bounds.width - 18 - radius)
        let top = 18 + radius, bottom = max(top, bounds.height - 18 - radius)
        if right - left < 1 { body.position.x = (left + right) / 2; body.velocity.dx = 0 }
        else if body.position.x < left { body.position.x = left; bounce(body, horizontal: true, direction: 1) }
        else if body.position.x > right { body.position.x = right; bounce(body, horizontal: true, direction: -1) }
        if bottom - top < 1 { body.position.y = (top + bottom) / 2; body.velocity.dy = 0 }
        else if body.position.y < top { body.position.y = top; bounce(body, horizontal: false, direction: 1) }
        else if body.position.y > bottom { body.position.y = bottom; bounce(body, horizontal: false, direction: -1) }
    }

    private func bounce(_ body: Body, horizontal: Bool, direction: CGFloat) {
        let velocity = horizontal ? body.velocity.dx : body.velocity.dy
        guard velocity * direction < 0 else { return }
        let strength = 0.82 + pow(gravityRandom(body.seed &+ UInt32(truncatingIfNeeded: body.bounces)), 2) * (2.4 - 0.82)
        body.bounces &+= 1
        let flick = body.flingUntil > (lastStamp ?? 0)
        let rebound = direction * 0.2 * (flick ? min(1800, abs(velocity) * 0.985)
            : min(16 * 2.4 * body.speedMultiplier, abs(velocity) * strength))
        if horizontal { body.velocity.dx = rebound } else { body.velocity.dy = rebound }
    }

    private func arrangeStatic(_ active: [Body]) {
        let ordered = active.sorted { $0.word.id < $1.word.id }
        accessibilityElements = ordered.filter { !$0.word.dot }.map { $0.canvas }
        var x: CGFloat = 18, y: CGFloat = 18, rowHeight: CGFloat = 0
        for body in ordered {
            let width = body.plan.layoutWidth * body.scale, height = body.plan.height * body.scale
            if x + width > bounds.width - 18 && x > 18 { x = 18; y += rowHeight + 12; rowHeight = 0 }
            body.position = CGPoint(x: x + width / 2, y: y + height / 2)
            body.angle = 0
            body.canvas.isAccessibilityElement = !body.word.dot
            x += width + 6; rowHeight = max(rowHeight, height)
        }
    }
}

@available(iOS 15.0, *)
private final class KaraokeGravityTick: NSObject {
    weak var owner: KaraokeGravityField?
    init(owner: KaraokeGravityField) { self.owner = owner; super.init() }
    @objc func tick(_ link: CADisplayLink) { owner?.advance(link.timestamp) }
}

private func gravityHash(_ value: String) -> UInt32 {
    var result: UInt32 = 2_166_136_261
    for character in value.utf16 { result = (result ^ UInt32(character)) &* 16_777_619 }
    return result
}

private func gravityRandom(_ seed: UInt32) -> CGFloat {
    var value = seed &+ 0x6D2B79F5
    value = (value ^ (value >> 15)) &* (value | 1)
    value ^= value &+ ((value ^ (value >> 7)) &* (value | 61))
    return CGFloat(value ^ (value >> 14)) / 4_294_967_296
}

/// Preserve authored words; segment unsplit line/CJK text using native word boundaries.
/// Retain punctuation and map each split back to its original syllable timing.
private func gravityWords(_ word: [KaraokeSyllableDto]) -> [[KaraokeSyllableDto]] {
    let text = word.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined()
    guard !text.isEmpty else { return [] }
    let cjk = text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
    let dashes = CharacterSet(charactersIn: "-‐‑‒–—―")
    let hasDash = text.rangeOfCharacter(from: dashes) != nil
    let tokenize = cjk || text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
    guard tokenize || hasDash else { return [word] }
    var boundaries = Set([0, text.utf16.count])
    if tokenize {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        for range in tokenizer.tokens(for: text.startIndex..<text.endIndex).dropFirst() {
            boundaries.insert(NSRange(text.startIndex..<range.lowerBound, in: text).length)
        }
    }
    if hasDash {
        // Match the fork's authored boundaries without changing their original timestamps.
        var offset = 0
        for index in word.indices {
            let part = word[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            offset += part.utf16.count
            guard index + 1 < word.count else { continue }
            let next = word[index + 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.unicodeScalars.last.map({ dashes.contains($0) }) == true ||
                next.unicodeScalars.first.map({ dashes.contains($0) }) == true { boundaries.insert(offset) }
        }
        // Untimed providers can put a whole Oh-oh-oh phrase in one syllable.
        if let separator = try? NSRegularExpression(pattern: #"(?<=[\p{L}\p{N}])[-‐‑‒–—―]+(?=[\p{L}\p{N}])"#) {
            for match in separator.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) {
                boundaries.insert(NSMaxRange(match.range))
            }
        }
    }
    if cjk, boundaries.count == 2, text.count > 1 {
        for index in text.indices.dropFirst() { boundaries.insert(NSRange(text.startIndex..<index, in: text).length) }
    }
    let cuts = boundaries.sorted()
    guard cuts.count > 2 else { return [word] }
    var source = [(range: NSRange, syllable: KaraokeSyllableDto)]()
    var offset = 0
    for syllable in word {
        let length = syllable.text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
        source.append((NSRange(location: offset, length: length), syllable))
        offset += length
    }
    var result = [[KaraokeSyllableDto]]()
    for index in 0..<(cuts.count - 1) {
        let range = NSRange(location: cuts[index], length: cuts[index + 1] - cuts[index])
        var parts = [KaraokeSyllableDto]()
        for item in source {
            let overlap = NSIntersectionRange(range, item.range)
            guard overlap.length > 0, let slice = Range(overlap, in: text) else { continue }
            let fragment = String(text[slice]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fragment.isEmpty else { continue }
            let duration = max(1, item.syllable.endMs - item.syllable.startMs)
            let start = item.syllable.startMs + duration * (overlap.location - item.range.location) / max(1, item.range.length)
            let end = item.syllable.startMs + duration * (NSMaxRange(overlap) - item.range.location) / max(1, item.range.length)
            parts.append(KaraokeSyllableDto(text: fragment, startMs: start, endMs: max(start + 1, end),
                                           isPartOfWord: true, singer: item.syllable.singer))
        }
        if !parts.isEmpty { parts[parts.count - 1].isPartOfWord = false; result.append(parts) }
    }
    return result.isEmpty ? [word] : result
}
