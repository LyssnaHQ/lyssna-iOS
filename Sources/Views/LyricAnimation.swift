import SwiftUI
import UIKit

struct OffscreenAnimationVisibility: ViewModifier {
    @Binding var visible: Bool
    @AppStorage(LyssnaPreferences.pauseOffscreenKey) private var enabled = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), enabled {
            content.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        } else {
            content.onAppear { visible = true }
        }
    }
}

struct LyricPlaybackTimeline<Content: View>: View {
    var playing: Bool
    var framesPerSecond = 60
    var animatesWhilePaused = false
    @ViewBuilder let content: (TimeInterval) -> Content
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @State private var settling = false
    @State private var clock = LyricFrameClock()

    var body: some View {
        let fps = reduceMotion ? 15 : min(60, max(15, framesPerSecond))
        let paused = !playing && !settling && (!animatesWhilePaused || reduceMotion)
        content(paused ? ProcessInfo.processInfo.systemUptime : clock.uptime)
        .background {
            LyricDisplayLink(clock: clock, framesPerSecond: fps, paused: paused)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .task(id: playing) {
            if playing {
                settling = !reduceMotion
            } else if settling {
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled { settling = false }
            }
        }
    }
}

@MainActor @Observable private final class LyricFrameClock {
    var uptime = ProcessInfo.processInfo.systemUptime
}

private struct LyricDisplayLink: UIViewRepresentable {
    let clock: LyricFrameClock
    let framesPerSecond: Int
    let paused: Bool

    func makeUIView(context: Context) -> ClockView { ClockView() }

    func updateUIView(_ view: ClockView, context: Context) {
        view.configure(clock: clock, framesPerSecond: framesPerSecond, paused: paused)
    }

    static func dismantleUIView(_ view: ClockView, coordinator: ()) { view.stop() }

    final class ClockView: UIView {
        private weak var clock: LyricFrameClock?
        private var displayLink: CADisplayLink?
        private var framesPerSecond = 60
        private var paused = true

        func configure(clock: LyricFrameClock, framesPerSecond: Int, paused: Bool) {
            self.clock = clock
            self.framesPerSecond = framesPerSecond
            self.paused = paused
            updateLink()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateLink()
        }

        private func updateLink() {
            guard window != nil, !paused else { stop(); return }
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
            displayLink?.preferredFramesPerSecond = framesPerSecond
        }

        @objc private func tick() { clock?.uptime = ProcessInfo.processInfo.systemUptime }

        func stop() {
            displayLink?.invalidate()
            displayLink = nil
        }
    }
}

struct LyricVoiceTint {
    private static let palette = Dictionary(uniqueKeysWithValues: Singer.defaults.compactMap { singer in
        LyssnaColor.rgb(of: LyssnaColor.singer(singer)).map { (singer, $0) }
    })
    private let singer: Singer
    private let namedVoices: LyricSectionVoices.Row?
    private let presence: Double
    private let showsGlow: Bool

    init?(line: LyricLine, end: TimeInterval, position: TimeInterval, reduceMotion: Bool, showsGlow: Bool,
          namedVoices: LyricSectionVoices.Row? = nil) {
        guard position >= line.start else { return nil }
        let presence = position < end ? 1 : reduceMotion ? 0 : 1 - (position - end) / 0.5
        guard presence > 0 else { return nil }
        self.singer = line.singer
        self.namedVoices = namedVoices
        self.presence = presence
        self.showsGlow = showsGlow
    }

    func ink(for wordSinger: Singer? = nil, strength: Double = 1) -> Color {
        let voice = wordSinger ?? singer
        let rgb = namedVoices?.color(for: wordSinger) ?? Self.palette[voice] ?? LyricSectionVoices.defaultColor(for: voice)
        let amount = presence * strength * 0.25
        func channel(_ shift: Int) -> Double { 1 - (1 - Double((rgb >> shift) & 255) / 255) * amount }
        return Color(red: channel(16), green: channel(8), blue: channel(0))
    }

    func glow(for wordSinger: Singer? = nil, edge: Double = 1) -> Color? {
        let strength = min(1, max(0, (edge + 0.15) / 0.55))
        guard showsGlow, strength > 0 else { return nil }
        let color = namedVoices?.color(for: wordSinger).map(LyssnaColor.rgb) ?? LyssnaColor.singer(wordSinger ?? singer)
        return color.opacity(presence * strength * 0.52)
    }
}

struct LyricLineFill: View {
    let text: String
    let font: Font
    let color: Color
    let progress: Double?
    let sungOpacity: Double
    let unsungOpacity: Double
    var feather = 0.2
    var voiceTint: LyricVoiceTint?

    var body: some View {
        let lyrics = Text(text).font(font)
        Group {
            if let progress {
                let edge = (1 + feather) * progress - feather
                let stops = [0, max(0, edge), min(1, edge + feather), 1].map { location in
                    let blend = min(1, max(0, (location - edge) / feather))
                    let opacity = sungOpacity + (unsungOpacity - sungOpacity) * blend
                    let ink = voiceTint?.ink(strength: 1 - blend) ?? color
                    return Gradient.Stop(color: ink.opacity(opacity), location: location)
                }
                lyrics.foregroundStyle(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
            } else {
                lyrics.foregroundStyle((voiceTint?.ink() ?? color).opacity(sungOpacity))
            }
        }
        .shadow(color: voiceTint?.glow(edge: progress ?? 1) ?? .clear, radius: 11)
    }
}

struct TimedLine: View {
    let words: [LyricWord]
    var time: LyricAnimationTime?
    let font: Font
    let em: CGFloat
    let accent: Color
    let alignment: HorizontalAlignment
    let highlight: Bool
    var style = LyricAnimatorStyle()
    var estimated = false
    var sung = false
    var markerRGB: Int?
    var nextMarkerStart: TimeInterval?
    var sungOpacity = 0.85
    var unsungOpacity = 0.5
    var lineLimit: Int?
    var voiceTint: LyricVoiceTint?
    var namedVoices: LyricSectionVoices.Row?
    @State private var layout = TimedLineLayout()

    var body: some View {
        let resolved = layout.prepare(words, estimated: estimated, legacy: style.legacy)
        let frames = layout.frames(at: time, style: style)
        Group {
            if #available(iOS 18.0, *) {
                layout.text(for: resolved)
                    .foregroundStyle(.white)
                    .textRenderer(WordSweep(content: resolved, frames: frames, time: time?.position,
                                            sung: sung, em: em, feather: style.feather, appleStyle: style.appleStyle, accent: accent,
                                            highlight: highlight, markerRGB: markerRGB, sungOpacity: sungOpacity,
                                            unsungOpacity: unsungOpacity, trailing: alignment == .trailing,
                                            markerWords: words, nextMarkerStart: nextMarkerStart,
                                            pen: layout.markerPen, frame: time?.frame,
                                            voiceTint: voiceTint, namedVoices: namedVoices))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                WordWrap(alignment: alignment) {
                    ForEach(resolved.groups, id: \.lowerBound) { indices in
                        HStack(spacing: 0) {
                            ForEach(indices, id: \.self) { index in
                                fallback(resolved.syllables[index], frame: frames[index])
                            }
                        }
                    }
                }
            }
        }
        .font(font)
        .lineLimit(lineLimit)
        .accessibilityHidden(true)
    }

    private func fallback(_ syllable: TimedSyllable, frame: LyricCueFrame?) -> some View {
        let motion = frame?.word ?? LyricMotionState(edge: syllable.edge(at: time?.position, sung: sung, appleStyle: style.appleStyle))
        let color = syllable.color(accent, namedVoices: namedVoices)
        let marker = markerRGB.map(LyssnaColor.rgb) ?? color
        return HStack(spacing: 0) {
            if !syllable.prefix.isEmpty { Text(verbatim: syllable.prefix).fixedSize() }
            if syllable.letters.isEmpty {
                fallbackPiece(syllable.text, motion: motion, marker: marker, singer: syllable.singer, letter: false)
            } else {
                HStack(spacing: 0) {
                    ForEach(syllable.letters.indices, id: \.self) { index in
                        let letter = frame?.letters[index] ?? LyricMotionState(edge: motion.edge)
                        fallbackPiece(syllable.letters[index], motion: letter, marker: marker, singer: syllable.singer, letter: true)
                    }
                }
                .scaleEffect(syllable.scales ? motion.scale : 1, anchor: .init(x: 0.5, y: 0.75))
                .offset(y: motion.lift * em)
            }
            if !syllable.suffix.isEmpty { Text(verbatim: syllable.suffix).fixedSize() }
        }
    }

    private func fallbackPiece(_ value: String, motion: LyricMotionState, marker: Color, singer: Singer?, letter: Bool) -> some View {
        let text = Text(verbatim: value).fixedSize()
        let edge = motion.edge
        let strength = style.appleStyle ? motion.glow : motion.glow * (letter ? 1.85 : 0.35)
        let blur = style.appleStyle ? em * 0.14 : 4 + motion.glow * (letter ? 12 : 2)
        let width = min(1, max(0, edge + style.feather))
        let ink = voiceTint?.ink(for: singer) ?? .white
        return text.foregroundStyle(edge >= 1 ? ink.opacity(sungOpacity) : Color.white.opacity(unsungOpacity))
            .overlay {
                if edge > -style.feather, edge < 1 || highlight {
                    GeometryReader { bounds in
                        if highlight {
                            text.foregroundStyle(LyssnaColor.markerInk(for: markerRGB))
                                .background(marker, in: RoundedRectangle(cornerRadius: 3))
                                .frame(width: width * bounds.size.width, height: bounds.size.height, alignment: .leading)
                                .clipped()
                        } else {
                            let stops = [0, max(0, edge), width, 1].map { point in
                                let alpha = 1 - min(1, max(0, (point - edge) / style.feather))
                                return Gradient.Stop(color: ink.opacity(alpha), location: point)
                            }
                            LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
                                .mask { text }
                                .opacity((sungOpacity - unsungOpacity) / max(0.001, 1 - unsungOpacity))
                        }
                    }
                }
            }
            .shadow(color: highlight ? .clear : voiceTint?.glow(for: singer, edge: edge) ?? .clear, radius: 11)
            .shadow(color: .white.opacity(min(1, max(0, strength))), radius: strength > 0.005 ? blur : 0)
            .scaleEffect(motion.scale, anchor: .init(x: 0.5, y: 0.75))
            .offset(y: motion.lift * em)
    }
}

private struct TimedSyllable {
    var cue: LyricMotionCue
    var singer: Singer?
    var prefix = ""
    var text: String
    var suffix = ""
    var letters = [String]()
    var joinedBefore = false
    var joinedAfter = false
    var scales = true

    func edge(at time: TimeInterval?, sung: Bool, appleStyle: Bool) -> Double {
        let finished = time.map { $0 >= (appleStyle ? cue.end : cue.motionEnd) } ?? sung
        return cue.valid && finished ? 1 : appleStyle ? -0.36 : -0.2
    }

    func color(_ accent: Color, namedVoices: LyricSectionVoices.Row?) -> Color {
        namedVoices?.color(for: singer).map(LyssnaColor.rgb) ?? singer.map(LyssnaColor.singer) ?? accent
    }
}

private struct TimedLineContent {
    var syllables: [TimedSyllable]
    var cues: [LyricMotionCue]
    var groups: [Range<Int>]
}

private final class TimedLineLayout {
    let markerPen = HighlighterPen()
    private var key: Key?
    private var content: TimedLineContent?
    private var tagged: Text?
    private let animator = LyricLineAnimator()
    private var animating = false

    private struct Key: Equatable {
        var words: [LyricWord]
        var estimated: Bool
        var legacy: Bool
    }

    func prepare(_ words: [LyricWord], estimated: Bool, legacy: Bool) -> TimedLineContent {
        let key = Key(words: words, estimated: estimated, legacy: legacy)
        if key == self.key, let content { return content }

        var syllables = [TimedSyllable]()
        var starts = [Int]()
        for (index, word) in words.enumerated() {
            let raw = word.text
            let prefix = String(raw.prefix(while: \.isWhitespace))
            let remaining = raw.dropFirst(prefix.count)
            let suffix = String(remaining.reversed().prefix(while: \.isWhitespace).reversed())
            let text = String(remaining.dropLast(suffix.count))
            let held = !estimated && word.end - word.start >= 1 && !text.isEmpty && text.count <= 32
                && !text.contains(where: \.isWhitespace)
                && !text.unicodeScalars.contains(where: { (0x0590...0x08ff).contains($0.value) })
            let letters = held ? text.map(String.init) : []
            let joinedBefore = index > 0 && prefix.isEmpty && syllables[index - 1].suffix.isEmpty
            if !joinedBefore { starts.append(index) }
            if joinedBefore {
                syllables[index - 1].joinedAfter = true
                syllables[index - 1].scales = legacy
            }
            syllables.append(TimedSyllable(cue: LyricMotionCue(start: word.start, end: word.end, letters: letters.count),
                                           singer: word.singer, prefix: prefix, text: text, suffix: suffix,
                                           letters: letters, joinedBefore: joinedBefore, scales: legacy || !joinedBefore || index == words.count - 1))
        }

        let groups = zip(starts, starts.dropFirst() + [syllables.count]).map { start, end in start..<end }
        for group in groups {
            let timed = syllables[group].lazy.map(\.cue).filter(\.valid)
            guard let first = timed.map(\.start).min(), let last = timed.map(\.end).max() else { continue }
            for index in group where syllables[index].cue.letters > 0 { syllables[index].cue.rippleRange = first...last }
        }
        let content = TimedLineContent(syllables: syllables, cues: syllables.map(\.cue), groups: groups)
        self.key = key
        self.content = content
        tagged = nil
        animator.reset()
        return content
    }

    func frames(at time: LyricAnimationTime?, style: LyricAnimatorStyle) -> [Int: LyricCueFrame] {
        guard let time, let content else {
            if animating {
                animator.reset()
                animating = false
            }
            return [:]
        }
        animating = true
        return animator.frames(for: content.cues, time: time, style: style)
    }

    @available(iOS 18.0, *)
    func text(for content: TimedLineContent) -> Text {
        if let tagged { return tagged }
        var line = Text(verbatim: "")
        for (index, syllable) in content.syllables.enumerated() {
            if !syllable.prefix.isEmpty {
                let space = Text(verbatim: syllable.prefix)
                line = Text("\(line)\(space)")
            }
            if syllable.letters.isEmpty {
                let ink = Text(verbatim: syllable.text).customAttribute(CueAttribute(word: index, letter: nil))
                line = Text("\(line)\(ink)")
            } else {
                for (letter, value) in syllable.letters.enumerated() {
                    let ink = Text(verbatim: value).customAttribute(CueAttribute(word: index, letter: letter))
                    line = Text("\(line)\(ink)")
                }
            }
            if !syllable.suffix.isEmpty {
                let space = Text(verbatim: syllable.suffix)
                line = Text("\(line)\(space)")
            }
        }
        tagged = line
        return line
    }
}

@available(iOS 18.0, *)
private struct CueAttribute: TextAttribute, Hashable {
    var word: Int
    var letter: Int?
}

@available(iOS 18.0, *)
private struct WordSweep: TextRenderer {
    let content: TimedLineContent
    let frames: [Int: LyricCueFrame]
    let time: TimeInterval?
    let sung: Bool
    let em: CGFloat
    let feather: Double
    let appleStyle: Bool
    let accent: Color
    let highlight: Bool
    let markerRGB: Int?
    let sungOpacity: Double
    let unsungOpacity: Double
    let trailing: Bool
    let markerWords: [LyricWord]
    let nextMarkerStart: TimeInterval?
    let pen: HighlighterPen
    let frame: TimeInterval?
    let voiceTint: LyricVoiceTint?
    let namedVoices: LyricSectionVoices.Row?

    var displayPadding: EdgeInsets {
        let glow = max(21, em * 0.85)
        let edge = highlight ? em * 0.6 : 3
        return EdgeInsets(top: glow, leading: edge, bottom: glow, trailing: edge)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if highlight {
            drawMarker(layout, in: context)
            return
        }
        if time == nil {
            context.opacity *= sung ? sungOpacity : unsungOpacity
            for line in layout { context.draw(line) }
            return
        }

        var widths = [CueAttribute: CGFloat]()
        for line in layout {
            for run in line {
                if let cue = run[CueAttribute.self] {
                    widths[cue, default: 0] += run.typographicBounds.rect.width
                }
            }
        }

        var consumed = [CueAttribute: CGFloat]()
        for line in layout {
            var boundsByWord = [Int: CGRect]()
            for run in line {
                if let cue = run[CueAttribute.self] {
                    let bounds = run.typographicBounds.rect
                    boundsByWord[cue.word] = boundsByWord[cue.word].map { $0.union(bounds) } ?? bounds
                }
            }
            for run in line {
                guard let cue = run[CueAttribute.self], let wordBounds = boundsByWord[cue.word] else {
                    context.draw(run)
                    continue
                }
                let bounds = run.typographicBounds.rect
                let advance = consumed[cue, default: 0]
                consumed[cue] = advance + bounds.width
                draw(run, with: cue, wordBounds: wordBounds, advance: advance,
                     width: widths[cue] ?? bounds.width, in: context)
            }
        }
    }

    private struct MarkerStretch {
        var word: Int
        var from: CGFloat
        var to: CGFloat
    }

    private struct MarkerLane {
        var bounds: CGRect
        var rtl: Bool
        var distance: CGFloat
        var stretches: [MarkerStretch]
    }

    private func drawMarker(_ layout: Text.Layout, in context: GraphicsContext) {
        let timestamp = time ?? (sung ? .infinity : -.infinity)
        var length: CGFloat = 0
        var lanes = [MarkerLane]()
        for line in layout {
            var words = [Int: CGRect]()
            var direction: Bool?
            for run in line {
                guard let index = run[CueAttribute.self]?.word else { continue }
                let box = run.typographicBounds.rect
                direction = direction ?? (run.layoutDirection == .rightToLeft)
                words[index] = words[index].map { $0.union(box) } ?? box
            }
            guard let bounds = words.values.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }),
                  bounds.width > 0 else { continue }
            let rtl = direction == true
            let stretches = words.sorted { $0.key < $1.key }.map { word, box in
                let start = rtl ? bounds.maxX - box.maxX : box.minX - bounds.minX
                return MarkerStretch(word: word, from: start, to: start + box.width)
            }
            lanes.append(MarkerLane(bounds: bounds, rtl: rtl, distance: length, stretches: stretches))
            length += bounds.width
        }

        let target = markerDistance(lanes, at: timestamp)
        let distance = pen.advance(to: target, length: length, em: em, frame: frame)
        let tipLane = lanes.lastIndex { distance > $0.distance + 0.5 }
        for (index, lane) in lanes.enumerated() {
            let reveal = min(lane.bounds.width, max(0, distance - lane.distance))
            guard reveal > 0.5 else { break }
            paintMarker(lane, reveal: reveal, at: timestamp, hasTip: index == tipLane, in: context)
        }

        for line in layout {
            for run in line {
                guard let index = run[CueAttribute.self]?.word else { continue }
                let syllable = content.syllables[index]
                let motion = frames[index]?.word
                let word = markerWords[index]
                let started = timestamp >= word.start
                var text = context
                text.opacity *= time != nil || started ? 1 : unsungOpacity
                if let motion { text.translateBy(x: 0, y: motion.lift * em) }
                let bounds = run.typographicBounds.rect
                let tint = markerRGB.map(LyssnaColor.rgb) ?? syllable.color(accent, namedVoices: namedVoices)
                if started {
                    let progress = HighlighterTiming.progress(at: timestamp, start: word.start, end: word.end)
                    let width = bounds.width * progress
                    if penEnd(for: index) < word.end, time != nil, progress > 0, progress < 1 {
                        let rtl = run.layoutDirection == .rightToLeft
                        let sync = CGRect(x: rtl ? bounds.maxX - width : bounds.minX,
                                          y: bounds.minY + bounds.height * 0.09,
                                          width: width, height: bounds.height * 0.82)
                        text.fill(Path(roundedRect: sync, cornerRadius: em * 0.08), with: .color(tint.opacity(0.22)))
                    }
                    text.addFilter(.colorMultiply(.white.mix(with: tint, by: 0.10)))
                }
                text.draw(run)
            }
        }
    }

    private func penEnd(for index: Int) -> TimeInterval {
        let word = markerWords[index]
        let next = markerWords.indices.contains(index + 1) ? markerWords[index + 1].start : nextMarkerStart
        return HighlighterTiming.strokeEnd(start: word.start, end: word.end, following: next)
    }

    private func markerDistance(_ lanes: [MarkerLane], at timestamp: TimeInterval) -> CGFloat {
        var reached: CGFloat = 0
        var previousEnd: TimeInterval?
        for lane in lanes {
            for piece in lane.stretches {
                let start = markerWords[piece.word].start
                let end = penEnd(for: piece.word)
                let left = lane.distance + piece.from
                if timestamp < start {
                    guard let previousEnd, left > reached else { return reached }
                    let depart = max(previousEnd, start - min(0.11, 0.02 + (left - reached) * 0.002))
                    let across = HighlighterTiming.progress(at: timestamp, start: depart, end: start)
                    return reached + (left - reached) * HighlighterTiming.smooth(across)
                }
                if timestamp < end {
                    let fraction = HighlighterTiming.progress(at: timestamp, start: start, end: end)
                    return left + (piece.to - piece.from) * fraction
                }
                reached = max(reached, lane.distance + piece.to)
                previousEnd = end
            }
        }
        return reached
    }

    private func paintMarker(_ lane: MarkerLane, reveal: CGFloat, at timestamp: TimeInterval,
                             hasTip: Bool, in context: GraphicsContext) {
        let bounds = lane.bounds
        let width = bounds.width
        let height = bounds.height * 0.84
        let ramp = em * 0.5
        let opening = em * 0.16 * min(1, reveal / ramp)
        let tail = em * 0.10 * max(0, min(1, (reveal - width + ramp) / ramp))
        let inkWidth = opening + reveal + tail
        func box(from start: CGFloat, width: CGFloat) -> CGRect {
            let x = lane.rtl ? bounds.maxX - start - width : bounds.minX + start
            return CGRect(x: x, y: bounds.minY, width: width, height: height)
        }
        let band = box(from: -opening, width: inkWidth)
        let outline = HighlighterBand.path(in: band, em: em, rtl: lane.rtl)
        let direction = lane.rtl ? -1.0 : 1.0
        let from = CGPoint(x: lane.rtl ? bounds.maxX : bounds.minX, y: band.midY)
        let to = CGPoint(x: from.x + direction * width, y: band.midY)
        var stops = [Gradient.Stop]()
        for stretch in lane.stretches {
            let word = markerWords[stretch.word]
            let color = markerRGB.map(LyssnaColor.rgb) ?? content.syllables[stretch.word].color(accent, namedVoices: namedVoices)
            let duration = penEnd(for: stretch.word) - word.start
            let widthEm = (stretch.to - stretch.from) / em
            let soak = 1 - exp(-max(0, timestamp - word.start) / 0.7)
            let depth = HighlighterTiming.depth(widthEm: widthEm, duration: duration) * soak
            let strength = HighlighterTiming.alpha(widthEm: widthEm, duration: duration)
            let shaded = color.mix(with: .black, by: depth).opacity(strength)
            stops.append(.init(color: shaded, location: (stretch.from + stretch.to) / (2 * width)))
        }
        stops.sort { $0.location < $1.location }
        context.fill(outline, with: .linearGradient(Gradient(stops: stops), startPoint: from, endPoint: to))
        var edges = context
        edges.clip(to: outline)
        edges.stroke(outline, with: .color(.black.opacity(0.18)), lineWidth: em * 0.07)
        if hasTip, time != nil,
           let stretch = lane.stretches.last(where: { $0.from < reveal }) {
            let nibWidth = min(em * 0.42, inkWidth)
            let nib = box(from: reveal + tail - nibWidth * 0.28, width: nibWidth)
            let tint = markerRGB.map(LyssnaColor.rgb) ?? content.syllables[stretch.word].color(accent, namedVoices: namedVoices)
            let done = max(0, timestamp - markerWords[stretch.word].end)
            context.fill(HighlighterBand.path(in: nib, em: em, rtl: lane.rtl),
                         with: .color(tint.opacity(0.88 * max(0, 1 - done / 0.3))))
        }
    }

    private func draw(_ run: Text.Layout.Run, with cue: CueAttribute, wordBounds: CGRect, advance: CGFloat,
                      width: CGFloat, in context: GraphicsContext) {
        let syllable = content.syllables[cue.word]
        let frame = frames[cue.word]
        let word = frame?.word ?? LyricMotionState(edge: syllable.edge(at: time, sung: sung, appleStyle: appleStyle))
        let motion = cue.letter.flatMap { frame?.letters[$0] } ?? word
        let bounds = run.typographicBounds.rect
        guard bounds.width > 0, bounds.height > 0 else { return }
        let rtl = run.layoutDirection == .rightToLeft
        var transformed = context
        let start = rtl ? wordBounds.maxX : wordBounds.minX
        let end = rtl ? wordBounds.minX : wordBounds.maxX
        let atStart = cue.word == 0 && !trailing
        let atEnd = cue.word == content.syllables.count - 1 && trailing
        let pivot = syllable.joinedAfter || atEnd ? end : syllable.joinedBefore || atStart ? start : wordBounds.midX

        transformed.translateBy(x: 0, y: word.lift * em)
        if syllable.scales { scale(&transformed, around: pivot, bounds: wordBounds, amount: word.scale) }
        if cue.letter != nil {
            transformed.translateBy(x: 0, y: motion.lift * em)
            if syllable.scales { scale(&transformed, around: bounds.midX, bounds: bounds, amount: motion.scale) }
        }

        let edge = motion.edge
        let full = edge >= 1
        let incoming = edge <= -feather
        let ink = voiceTint?.ink(for: syllable.singer) ?? .white
        if let glow = voiceTint?.glow(for: syllable.singer, edge: edge) {
            var halo = transformed
            halo.addFilter(.shadow(color: glow, radius: 11, options: .shadowOnly))
            halo.draw(run)
        }
        if incoming || full || width <= 0 {
            transformed.opacity *= full ? sungOpacity : unsungOpacity
            drawInk(run, ink: full ? ink : .white, motion: motion, letter: cue.letter != nil, in: transformed)
        } else {
            let bleed = em * 0.35
            let fix = (max(0, edge - 0.95) - max(0, -0.15 - edge)) * 20 * (bleed + width * 0.2)
            let from = width * edge + fix - advance
            let to = from + width * feather
            let base = rtl ? bounds.maxX : bounds.minX
            if motion.glow > 0.005 {
                drawHalo(run, motion: motion, letter: cue.letter != nil, in: transformed)
            }
            transformed.clipToLayer { mask in mask.draw(run) }
            transformed.fill(Path(bounds.insetBy(dx: -bleed, dy: -em * 0.5)),
                             with: .linearGradient(Gradient(colors: [ink.opacity(sungOpacity), .white.opacity(unsungOpacity)]),
                                                   startPoint: CGPoint(x: base + (rtl ? -from : from), y: bounds.midY),
                                                   endPoint: CGPoint(x: base + (rtl ? -to : to), y: bounds.midY)))
        }
    }

    private func drawInk(_ run: Text.Layout.Run, ink: Color, motion: LyricMotionState,
                         letter: Bool, in context: GraphicsContext) {
        if motion.glow > 0.005 { drawHalo(run, motion: motion, letter: letter, in: context) }
        var foreground = context
        foreground.addFilter(.colorMultiply(ink))
        foreground.draw(run)
    }

    private func drawHalo(_ run: Text.Layout.Run, motion: LyricMotionState, letter: Bool,
                          in context: GraphicsContext) {
        var halo = context
        let opacity = min(1, appleStyle ? motion.glow : motion.glow * (letter ? 1.85 : 0.35))
        let radius = appleStyle ? em * 0.14 : 4 + motion.glow * (letter ? 12 : 2)
        halo.addFilter(.shadow(color: .white.opacity(opacity), radius: radius, options: .shadowOnly))
        halo.draw(run)
    }

    private func scale(_ context: inout GraphicsContext, around pivot: CGFloat, bounds: CGRect, amount: Double) {
        if abs(amount - 1) <= 0.0003 { return }
        let baseline = bounds.minY + bounds.height * 0.75
        context.translateBy(x: pivot, y: baseline)
        context.scaleBy(x: amount, y: amount)
        context.translateBy(x: -pivot, y: -baseline)
    }
}
private struct WordWrap: Layout {
    var alignment: HorizontalAlignment

    private struct Row {
        var indices = [Int]()
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func measure(_ subviews: Subviews, width: CGFloat) -> (rows: [Row], sizes: [CGSize]) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var rows = [Row()]
        for (index, size) in sizes.enumerated() {
            if rows[rows.count - 1].width + size.width > width && !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            rows[rows.count - 1].indices.append(index)
            rows[rows.count - 1].width += size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return (rows, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let layout = measure(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? layout.rows.map(\.width).max() ?? 0,
                      height: layout.rows.reduce(0) { $0 + $1.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = measure(subviews, width: bounds.width)
        var y = bounds.minY
        for row in layout.rows {
            var x = alignment == .trailing ? max(bounds.minX, bounds.maxX - row.width) : bounds.minX
            for index in row.indices {
                let size = layout.sizes[index]
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width
            }
            y += row.height
        }
    }
}
