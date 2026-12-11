import SwiftUI

struct LyricReader: View {
    let document: LyricDocument
    let time: TimeInterval
    let settings: LyssnaSettings
    var frame = ProcessInfo.processInfo.systemUptime
    var reviewing = false
    var showsEndCredits = false
    var inCard = false
    var playback: Playback?
    var seek: ((TimeInterval) -> Void)?
    var reviewQuote: ReviewQuoteOptions?
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var viewportSpace
    @State private var following = true
    @State private var visibleLines = Set<UUID>()
    @State private var scrollView = ReaderScrollView()
    @State private var timing = ReaderTiming()
    @State private var atEnd = false
    private let glowBleed: CGFloat = 40
    private var rainbowFrame: TimeInterval? { !reviewing && settings.effects.contains(.rainbow) ? frame : nil }

    struct ReviewQuoteOptions {
        let lines: [UUID: LyricLine]
        let destinations: [ReviewQuoteDestination]
        let quote: (LyricLine, Int?, ReviewQuoteDestination) -> Void
    }

    var body: some View {
        if document.instrumental {
            LyssnaMessage("Instrumental", icon: "music.note", detail: "This track has no vocals.", rainbowFrame: rainbowFrame)
        } else {
            let timed = document.timing != .text
            let reading = timing.prepare(document.lines, timed: timed)
            let focusTime = time + (reviewing ? 0 : settings.followLead)
            let followsPlayback = timed && following && settings.follow
            let scrollSample = timing.followSample(for: reading.revision, position: time, focusTime: focusTime,
                                                   frame: frame, following: followsPlayback)
            let foreground = timed ? reading.activeLead(at: time) : nil
            let lead = timed ? reading.lead(at: focusTime) : nil
            let activeGap = timed && !reviewing ? reading.gaps.last {
                $0.includesAnimation(at: scrollSample.position)
            } : nil
            let scrollTarget: ReaderTarget? = if !followsPlayback {
                nil
            } else if let activeGap, scrollSample.position < activeGap.end {
                .countdown(activeGap.nextID)
            } else {
                reading.lead(at: scrollSample.focusTime).map { .lyric(reading.lines[$0].id) }
            }
            let canResume = timed && settings.follow && !following && reading.hasActiveLine(onScreen: visibleLines, at: time)
            let spacing = reviewing || inCard || settings.compactLyrics ? 14.0 : 23.0

            GeometryReader { bounds in
                let width = bounds.size.width
                let bleed = min(glowBleed, width * 0.22)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(reading.items) { item in
                                if let gap = item.gap {
                                    let line = reading.lines[item.index]
                                    let trailing = lyricTrails(singer: reading.alignmentSinger(for: line), duet: reading.duet, settings: settings)
                                    VStack(alignment: trailing ? .trailing : .leading, spacing: 5) {
                                        if !reviewing, settings.showSectionHeaders, let section = line.section, !section.isEmpty {
                                            LyricSectionHeading(title: section, font: settings.effectiveInterfaceFont, trailing: trailing,
                                                                names: settings.showSingerColors ? reading.voices.rows[line.id]?.heading : nil)
                                                .modifier(LyricRainbow(frame: rainbowFrame))
                                                .padding(.bottom, gap.nextID == activeGap?.nextID ? 0 : 5)
                                        }
                                        if gap.nextID == activeGap?.nextID {
                                            countdown(gap, at: scrollSample.position, trailing: trailing)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
                                    .allowsHitTesting(false)
                                    .id(item.id)
                                } else {
                                    let lineID = reading.lines[item.index].id
                                    lyricRow(item.index, reading: reading, foreground: foreground, lead: lead)
                                        .modifier(ReaderLineVisibility(viewport: viewportSpace, height: bounds.size.height) { visible in
                                            if visible { visibleLines.insert(lineID) }
                                            else { visibleLines.remove(lineID) }
                                        })
                                        .padding(.bottom, reading.spacing(after: item.index, normal: spacing))
                                        .id(item.id)
                                }
                            }
                            if showsEndCredits { endCredits }
                        }
                        .frame(width: max(0, width - 8), alignment: .topLeading)
                        .padding(.top, timed && !reviewing && !inCard ? min(92, max(28, bounds.size.height * 0.12)) : 12)
                        .padding(.bottom, 16)
                        .padding(.horizontal, 4 + bleed)
                        .background { ReaderScrollLimit(scrollView: scrollView).accessibilityHidden(true) }
                    }
                    .defaultScrollAnchor(.top)
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    .modifier(ReaderEndVisibility { atEnd = $0 })
                    .modifier(ManualLyricScroll {
                        if timed { following = false }
                    })
                    .mask { readerMask(timed: timed) }
                    .onChange(of: scrollSample, initial: true) { _, sample in timing.lastFollowSample = sample }
                    .onChange(of: scrollTarget, initial: true) { before, next in
                        guard let next else { return }
                        let jump = before.flatMap { reading.targetIndices[$0] }.map { old in
                            abs((reading.targetIndices[next] ?? old) - old) > 3
                        } ?? true
                        scroll(proxy, to: next, animated: before != next, gliding: jump)
                    }
                    .onChange(of: bounds.size) {
                        scroll(proxy, to: scrollTarget, animated: false)
                    }
                    .onChange(of: settings.follow) { _, enabled in
                        if enabled { following = true }
                    }
                    .task(id: canResume) {
                        if canResume, await scrollView.stayedIdle() {
                            following = true
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !following, settings.follow, settings.showFollowButton, timed {
                            Button {
                                following = true
                            } label: {
                                Label("Follow", systemImage: "location.fill")
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(LyssnaColor.panel, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 5)
                            .padding(.trailing, 5 + bleed)
                        }
                    }
                }
                .coordinateSpace(name: viewportSpace)
                .frame(width: width + 2 * bleed)
                .offset(x: -bleed)
            }
        }
    }

    @ViewBuilder private var endCredits: some View {
        let alignment = settings.creditAlignment(for: document)
        Group {
            switch settings.pinnedCreditMode {
            case .off:
                LyricCredits(document: document, interfaceFont: settings.effectiveInterfaceFont, alignment: alignment,
                             playback: playback, discordUsernames: settings.discordCreditUsernames, rainbowFrame: rainbowFrame)
            case .contributors:
                if !document.writers.isEmpty {
                    LyricWriters(names: document.writers, interfaceFont: settings.effectiveInterfaceFont, alignment: alignment, rainbowFrame: rainbowFrame)
                }
            case .full:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
    }

    @ViewBuilder private func readerMask(timed: Bool) -> some View {
        if !timed || reduceTransparency {
            Rectangle()
        } else {
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black, location: 0.035),
                                   .init(color: .black, location: 0.94),
                                   .init(color: atEnd ? .black : .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    private func countdown(_ gap: ReaderGap, at position: TimeInterval, trailing: Bool) -> some View {
        CountdownDots(gap: gap, time: position, frame: frame, simple: settings.simpleLyrics,
                      fontSize: settings.fontSize, inCard: inCard)
            .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
    }

    @ViewBuilder private func lyricRow(_ index: Int, reading: ReaderTiming.Prepared, foreground: Int?, lead: Int?) -> some View {
        let line = reading.lines[index]
        let end = reading.ends[index]
        let timed = document.timing != .text
        let singing = timed && line.start <= time && time < end
        let active = !timed || singing || (index == lead && time < line.start)
        let past = timed && end <= time
        let overlaps = settings.keepOverlaps && foreground.map { line.start < reading.ends[$0] && end > reading.lines[$0].start } == true
        let faded = past && !reviewing && settings.minimalLyrics && settings.follow && following && !overlaps
        let animation = if singing || (past && time < end + 1.2 && !reduceMotion) {
            LyricAnimationTime(position: time, frame: frame)
        } else {
            Optional<LyricAnimationTime>.none
        }
        let row = LyricRow(line: line, alignmentSinger: reading.alignmentSinger(for: line), end: end,
                           nextMarkerStart: reading.nextMarkerStarts[index],
                           time: animation, active: active, past: past, timed: timed,
                           duet: reading.duet, settings: settings, reviewing: reviewing,
                           inCard: inCard, estimated: document.estimated,
                           headingAboveCountdown: reading.targetIndices[.countdown(line.id)] != nil,
                           namedVoices: reading.voices.rows[line.id])
            .equatable()
            .modifier(LyricRainbow(frame: rainbowFrame))
        let distance = lead.map { abs(index - $0) } ?? 0
        let blur = !active && !past && !reviewing && !settings.compactLyrics && settings.follow && following
            ? min(4.465, Double(max(0, distance - 1))) * 0.625 * settings.activeMotion.blurStrength
            : 0
        Group {
            if let seek, timed {
                Button {
                    timing.lineSeekUntil = ProcessInfo.processInfo.systemUptime + 0.75
                    seek(line.start)
                } label: { row.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight, isEnabled: settings.showLyricHover)
                    .accessibilityLabel(Text(verbatim: line.text))
                    .accessibilityHint("Seek to \(clockText(line.start))")
                    .accessibilityAddTraits(active ? [.isSelected] : [])
            } else {
                row
            }
        }
        .contextMenu {
            if let reviewQuote, let original = reviewQuote.lines[line.id] {
                ReviewLyricQuoteActions(line: original, destinations: reviewQuote.destinations, quote: reviewQuote.quote)
            }
        }
        .blur(radius: blur)
        .opacity(faded ? 0.7 : 1)
    }

    private func scroll(_ proxy: ScrollViewProxy, to target: ReaderTarget?, animated: Bool = true, gliding: Bool = false) {
        guard let target else { return }
        let anchor: UnitPoint = switch target {
        case .countdown: UnitPoint(x: 0.5, y: inCard ? 0.27 : 0.38)
        case .lyric: inCard ? UnitPoint(x: 0.5, y: 0.30) : .center
        }
        let move = { proxy.scrollTo(target, anchor: anchor) }
        if reduceMotion || reviewing || !animated {
            move()
        } else if !settings.smoothScroll {
            withAnimation(.easeInOut(duration: 0.24), move)
        } else if gliding {
            withAnimation(.timingCurve(0.65, 0, 0.35, 1, duration: 0.7), move)
        } else {
            let motion = settings.activeMotion
            let spring = Animation.interpolatingSpring(mass: 1, stiffness: motion.scrollFrequency * motion.scrollFrequency,
                                                      damping: 2 * motion.scrollFrequency * motion.scrollDamping)
            withAnimation(spring, move)
        }
    }
}

@MainActor
private final class ReaderScrollView {
    weak var view: UIScrollView?

    private var moving: Bool {
        guard let view else { return false }
        return view.isTracking || view.isDragging || view.isDecelerating
    }

    func stayedIdle() async -> Bool {
        let delay = Duration.milliseconds(500)
        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: delay)
        var offset = view?.contentOffset
        do {
            while !Task.isCancelled {
                let now = clock.now
                let currentOffset = view?.contentOffset
                if moving || currentOffset != offset {
                    deadline = now.advanced(by: delay)
                    offset = currentOffset
                }
                if now >= deadline { return true }
                try await Task.sleep(for: min(.milliseconds(25), now.duration(to: deadline)))
            }
        } catch {
            return false
        }
        return false
    }
}

private struct ReaderScrollLimit: UIViewRepresentable {
    let scrollView: ReaderScrollView

    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) {
        view.scrollView = scrollView
        view.limitBounce()
    }

    final class Marker: UIView {
        weak var scrollView: ReaderScrollView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            limitBounce()
        }

        func limitBounce() {
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    scroll.bounces = false
                    scrollView?.view = scroll
                    return
                }
                parent = view.superview
            }
        }
    }
}

private struct ReaderLineVisibility: ViewModifier {
    let viewport: Namespace.ID
    let height: CGFloat
    let change: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self) { geometry in
            let row = geometry.frame(in: .named(viewport))
            let visible = min(height, row.maxY) - max(0, row.minY)
            return row.height > 0 && visible >= min(15, row.height * 0.5)
        } action: { visible in
            change(visible)
        }
        .onDisappear { change(false) }
    }
}

private struct ReaderEndVisibility: ViewModifier {
    let change: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 18
            } action: { _, atEnd in change(atEnd) }
        } else {
            content
        }
    }
}

private enum ReaderTarget: Hashable {
    case lyric(UUID)
    case countdown(UUID)
}

private struct ReaderGap {
    let start: TimeInterval
    let end: TimeInterval
    let nextID: UUID

    var exit: TimeInterval { end - 0.5 }
    func includesAnimation(at time: TimeInterval) -> Bool { start <= time && time < exit + 0.6 }
}

private final class ReaderTiming {
    struct FollowSample: Equatable {
        let revision: Int
        let position: TimeInterval
        let focusTime: TimeInterval
    }

    struct Item: Identifiable {
        let id: ReaderTarget
        let index: Int
        var gap: ReaderGap?
    }

    struct Prepared {
        let revision: Int
        var lines: [LyricLine]
        var ends: [TimeInterval]
        var nextMarkerStarts: [TimeInterval?]
        var items: [Item]
        var gaps: [ReaderGap]
        var targetIndices: [ReaderTarget: Int]
        var leadSingers: [UUID: Singer]
        var voices: LyricSectionVoices
        var duet: Bool
        var timed: Bool

        func alignmentSinger(for line: LyricLine) -> Singer {
            line.backingFor.flatMap { leadSingers[$0] } ?? line.singer
        }

        func spacing(after index: Int, normal: CGFloat) -> CGFloat {
            guard lines.indices.contains(index + 1) else { return 12 }
            let next = lines[index + 1]
            if next.backingFor == lines[index].id ||
                (next.backingFor != nil && next.backingFor == lines[index].backingFor) { return 6 }
            return normal
        }

        func activeLead(at time: TimeInterval) -> Int? {
            lines.indices.last { !lines[$0].backing && lines[$0].start <= time && time < ends[$0] }
        }

        func hasActiveLine(onScreen visibleLines: Set<UUID>, at time: TimeInterval) -> Bool {
            visibleLines.contains { id in
                guard let index = targetIndices[.lyric(id)] else { return false }
                return lines[index].start <= time && time < ends[index]
            }
        }

        func lead(at time: TimeInterval) -> Int? {
            activeLead(at: time)
                ?? lines.indices.last { !lines[$0].backing && lines[$0].start <= time }
                ?? lines.indices.first { !lines[$0].backing }
                ?? lines.indices.first
        }
    }

    private var current: Prepared?
    var lastFollowSample: FollowSample?
    var lineSeekUntil: TimeInterval = 0

    func followSample(for revision: Int, position: TimeInterval, focusTime: TimeInterval,
                      frame: TimeInterval, following: Bool) -> FollowSample {
        if following, let lastFollowSample, lastFollowSample.revision == revision, frame >= lineSeekUntil {
            let rewind = lastFollowSample.position - position
            // Keep the scroll target while word animation follows the actual playback clock.
            if rewind > 0, rewind <= 1.5 { return lastFollowSample }
        }
        return FollowSample(revision: revision, position: position, focusTime: focusTime)
    }

    func prepare(_ lines: [LyricLine], timed: Bool) -> Prepared {
        if let current, current.lines == lines, current.timed == timed { return current }
        let ends = lines.map(\.vocalEnd)
        var nextMarkerStarts = [TimeInterval?](repeating: nil, count: lines.count)
        var nextLead: TimeInterval?
        var nextBacking: TimeInterval?
        for index in lines.indices.reversed() {
            let line = lines[index]
            let start = line.words.first?.start ?? line.start
            if line.backing {
                nextMarkerStarts[index] = nextBacking
                nextBacking = start
            } else {
                nextMarkerStarts[index] = nextLead
                nextLead = start
            }
        }
        var items = [Item]()
        var gaps = [ReaderGap]()
        var targets = [ReaderTarget: Int]()
        var priorEnd = 0.0
        for (index, line) in lines.enumerated() {
            if timed && !line.backing && line.start - priorEnd >= 2.5 {
                let pause = ReaderGap(start: priorEnd, end: line.start, nextID: line.id)
                let id = ReaderTarget.countdown(line.id)
                gaps.append(pause)
                items.append(Item(id: id, index: index, gap: pause))
                targets[id] = index
            }
            let id = ReaderTarget.lyric(line.id)
            items.append(Item(id: id, index: index))
            targets[id] = index
            priorEnd = max(priorEnd, ends[index])
        }
        let leadSingers = Dictionary(lines.filter { !$0.backing }.map { ($0.id, $0.singer) }, uniquingKeysWith: { first, _ in first })
        let prepared = Prepared(revision: (current?.revision ?? 0) &+ 1, lines: lines, ends: ends,
                                nextMarkerStarts: nextMarkerStarts, items: items,
                                gaps: gaps, targetIndices: targets, leadSingers: leadSingers,
                                voices: LyricSectionVoices(lines),
                                duet: lines.contains { $0.singer == .duet && !$0.backing }, timed: timed)
        current = prepared
        return prepared
    }
}

private struct CountdownDots: View {
    let gap: ReaderGap
    let time: TimeInterval
    let frame: TimeInterval
    let simple: Bool
    let fontSize: Double
    let inCard: Bool
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var captionSize = 36.0
    @State private var motion = CountdownDotMotion()

    var body: some View {
        let em = captionSize * (inCard ? 0.68 : 1) * min(max(fontSize, 0.7), 1.7)
        let still = reduceMotion || simple
        let rowHeight = em * 1.7 * CountdownDotMotion.rowProgress(time: time, start: gap.start, exit: gap.exit, snap: still)
        let groupScale = CountdownDotMotion.groupScale(time: time, start: gap.start, exit: gap.exit, snap: still)
        let dots = motion.dots(time: time, frame: frame, start: gap.start, end: gap.end, snap: still)
        HStack(spacing: em * 0.50) {
            ForEach(dots.indices, id: \.self) { index in
                let dot = dots[index]
                Circle()
                    .fill(.white.opacity(dot.opacity))
                    .frame(width: em * 0.34, height: em * 0.34)
                    .scaleEffect(dot.scale)
                    .offset(y: -dot.lift * em)
                    .shadow(color: .white.opacity(still ? 0 : dot.glow * 0.9), radius: 4 + dot.glow * 6)
            }
        }
        .scaleEffect(groupScale)
        .opacity(min(1, max(0, (time - gap.start) / 0.3)))
        .padding(.horizontal, em * 0.28)
        .frame(height: rowHeight)
        .accessibilityLabel("Instrumental break")
        .accessibilityHidden(time >= gap.exit)
    }
}

private struct ManualLyricScroll: ViewModifier {
    let onScroll: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { onScroll() }
            }
        } else {
            content.simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in onScroll() })
        }
    }
}
private func lyricTrails(singer: Singer, duet: Bool, settings: LyssnaSettings) -> Bool {
    switch settings.lyricAlignment {
    case .leading: return false
    case .trailing: return true
    case .natural: return (singer == .duet) != (settings.flipDuet && duet)
    }
}

struct LyricSectionHeading: View {
    let title: String
    let font: StageFont
    let trailing: Bool
    let names: [LyricSectionVoices.Name]?

    var body: some View {
        Text(Self.styledTitle(title, names: names))
            .font(font.styled(.caption, size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(trailing ? .trailing : .leading)
            .accessibilityAddTraits(.isHeader)
    }

    static func styledTitle(_ title: String, names: [LyricSectionVoices.Name]?) -> AttributedString {
        guard let names, !names.isEmpty else { return AttributedString(title) }
        var heading = AttributedString(CreatorLyricText.sectionFields(title).name + " · ")
        for name in names {
            heading += AttributedString(name.separator)
            var colored = AttributedString(name.text)
            colored.foregroundColor = LyssnaColor.rgb(name.rgb)
            heading += colored
        }
        return heading
    }
}

private struct LyricRow: View, Equatable {
    let line: LyricLine
    let alignmentSinger: Singer
    let end: TimeInterval
    let nextMarkerStart: TimeInterval?
    let time: LyricAnimationTime?
    let active: Bool
    let past: Bool
    let timed: Bool
    let duet: Bool
    let settings: LyssnaSettings
    let reviewing: Bool
    let inCard: Bool
    let estimated: Bool
    let headingAboveCountdown: Bool
    let namedVoices: LyricSectionVoices.Row?
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 36

    private var trailing: Bool { lyricTrails(singer: alignmentSinger, duet: duet, settings: settings) }
    private var alignment: HorizontalAlignment { trailing ? .trailing : .leading }
    private var points: CGFloat { size * (inCard ? 0.68 : 1) * min(max(settings.fontSize, 0.7), 1.7) * (line.backing ? 0.58 : 1) }
    private var font: Font { (reviewing ? .inter : settings.effectiveLyricFont).sized(points, weight: line.backing ? .semibold : .bold) }

    private var accent: Color { reviewing || settings.showSingerColors ? LyssnaColor.singer(line.singer) : .white }
    private var voiceTint: LyricVoiceTint? {
        guard timed, reviewing || settings.showSingerColors, let time else { return nil }
        return LyricVoiceTint(line: line, end: end, position: time.position, reduceMotion: style.reduceMotion,
                              showsGlow: !style.simple && !style.reduceMotion && !settings.effects.contains(.rainbow),
                              namedVoices: namedVoices)
    }
    private var reading: String { line.romanization }
    private var style: LyricAnimatorStyle {
        LyricAnimatorStyle(values: reviewing ? MotionPreset() : settings.activeMotion,
                            legacy: !reviewing && settings.animatorPreset == .legacy,
                            appleStyle: timed && !reviewing && settings.usesAppleStyleMotion,
                            simple: !reviewing && settings.simpleLyrics, reduceMotion: reduceMotion || reviewing)
    }
    private var readingStyle: LyricAnimatorStyle {
        var reading = style
        reading.strength = 0.35
        return reading
    }
    private var sung: Double { line.backing ? 0.6 : style.simple || style.appleStyle ? 1 : 0.85 }
    private var unsung: Double { line.backing || style.simple ? 0.3 : style.appleStyle ? 0.42 : 0.5 }
    private var opacity: Double { active ? 1 : style.simple ? (past ? 0.35 : 0.45) : (past ? 0.497 : 0.51) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.alignmentSinger == rhs.alignmentSinger
            && lhs.end == rhs.end && lhs.nextMarkerStart == rhs.nextMarkerStart && lhs.time == rhs.time && lhs.active == rhs.active
            && lhs.past == rhs.past && lhs.timed == rhs.timed && lhs.duet == rhs.duet
            && lhs.settings == rhs.settings && lhs.reviewing == rhs.reviewing && lhs.inCard == rhs.inCard && lhs.estimated == rhs.estimated
            && lhs.headingAboveCountdown == rhs.headingAboveCountdown && lhs.namedVoices == rhs.namedVoices
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 5) {
            if reviewing {
                ReviewVocalLabels(line: line)
            } else if !headingAboveCountdown, settings.showSectionHeaders, let section = line.section, !section.isEmpty {
                LyricSectionHeading(title: section, font: settings.effectiveInterfaceFont, trailing: trailing,
                                    names: settings.showSingerColors ? namedVoices?.heading : nil)
            }
            let marker = timed && !reviewing && settings.effects.contains(.highlighter)
            if timed, !line.words.isEmpty || marker {
                TimedLine(words: marker ? HighlighterTiming.words(for: line, endingAt: end) : line.words,
                          time: time, font: font, em: points, accent: accent, alignment: alignment, highlight: marker,
                          style: style, estimated: estimated, sung: past,
                          markerRGB: settings.markerRGB, nextMarkerStart: nextMarkerStart,
                          sungOpacity: sung, unsungOpacity: unsung,
                          voiceTint: marker ? nil : voiceTint, namedVoices: namedVoices)
            } else {
                let progress = timed && !style.simple && active ? LyricMotionCue.progress(
                    time?.position ?? line.start, start: line.start, end: end
                ) : nil
                LyricLineFill(text: line.text, font: font, color: .white, progress: progress,
                              sungOpacity: active || past ? sung : unsung, unsungOpacity: unsung,
                              feather: style.feather, voiceTint: voiceTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settings.effects.contains(.romanization), !reading.isEmpty {
                if timed, let words = line.romanizedWords, !words.isEmpty {
                    TimedLine(words: words, time: time, font: settings.effectiveInterfaceFont.styled(.callout, size: 16, weight: .semibold),
                              em: 16, accent: accent, alignment: alignment, highlight: false,
                              style: readingStyle, estimated: estimated, sung: past)
                } else {
                    Text(reading)
                        .font(settings.effectiveInterfaceFont.styled(.callout, size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(active ? 0.80 : 0.44))
                }
            }
            if settings.effects.contains(.translations), !line.translation.isEmpty {
                if timed, let words = line.displayTranslationWords, !words.isEmpty {
                    TimedLine(words: words, time: time, font: settings.effectiveInterfaceFont.styled(.callout, size: 16),
                              em: 16, accent: accent, alignment: alignment, highlight: false,
                              style: readingStyle, estimated: LyricWording.authoredTranslationWords(for: line) == nil, sung: past)
                } else {
                    Text(line.translation)
                        .font(settings.effectiveInterfaceFont.styled(.callout, size: 16))
                        .foregroundStyle(LyssnaColor.paper.opacity(active ? 0.82 : 0.43))
                }
            }
        }
        .multilineTextAlignment(trailing ? .trailing : .leading)
        .padding(trailing ? .leading : .trailing, duet && !settings.wideDuet ? 28 : 0)
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        .opacity(opacity)
        .animation(reduceMotion ? nil : .timingCurve(0.61, 1, 0.88, 1, duration: 0.4), value: opacity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [line.backing ? "Backing vocals" : "", line.singer == .lead ? "" : line.singer.title, line.text]
        if settings.effects.contains(.romanization) { parts.append(reading) }
        if settings.effects.contains(.translations) { parts.append(line.translation) }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

struct ReviewVocalLabels: View {
    let line: LyricLine
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        let singers = Set([line.singer] + line.words.compactMap(\.singer)).sorted { $0.index < $1.index }
        if line.section?.isEmpty == false || line.backing || singers.contains(where: { $0 != .lead }) {
            HStack(spacing: 6) {
                if let section = line.section, !section.isEmpty { Text(section).foregroundStyle(.secondary) }
                if line.backing { Text("Backing vocals").foregroundStyle(.secondary) }
                ForEach(singers) { singer in
                    Text(singer.title).foregroundStyle(LyssnaColor.singer(singer))
                }
            }
            .font(font.styled(.caption, size: 12, weight: .semibold))
            .accessibilityElement(children: .combine)
        }
    }
}
