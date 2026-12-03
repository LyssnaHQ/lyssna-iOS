import SwiftUI

struct LyricReader: View {
    let document: LyricDocument
    let time: TimeInterval
    let settings: LyssnaSettings
    var frame = ProcessInfo.processInfo.systemUptime
    var reviewing = false
    var showsEndCredits = false
    var seek: ((TimeInterval) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var following = true
    @State private var timing = ReaderTiming()
    @State private var atEnd = false
    @ScaledMetric(relativeTo: .largeTitle) private var captionSize = 36.0
    private let glowBleed: CGFloat = 40

    var body: some View {
        if document.instrumental {
            LyssnaMessage("Instrumental", icon: "music.note", detail: "This track has no vocals.")
        } else {
            let timed = document.timing != .text
            let reading = timing.prepare(document.lines, timed: timed)
            let focusTime = time + (reviewing ? 0 : settings.followLead)
            let foreground = timed ? reading.activeLead(at: time) : nil
            let lead = timed ? reading.lead(at: focusTime) : nil
            let gap = timed && !reviewing ? reading.gaps.last { $0.appears(at: focusTime) } : nil
            let destination = gap.map { ReaderTarget.interlude($0.nextID) } ?? lead.map { ReaderTarget.lyric(reading.lines[$0].id) }
            let spacing = reviewing || settings.compactLyrics ? 14.0 : 23.0
            let gapHeight = max(spacing, captionSize * min(max(settings.fontSize, 0.7), 1.7) * 0.7)

            GeometryReader { bounds in
                let width = bounds.size.width
                let bleed = min(glowBleed, width * 0.22)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(reading.items) { item in
                                VStack(alignment: .leading, spacing: 0) {
                                    if let gap = item.gap {
                                        ZStack {
                                            Color.clear
                                            countdown(gap)
                                        }
                                        .frame(height: reviewing ? 0 : gapHeight)
                                        .allowsHitTesting(false)
                                    } else {
                                        lyricRow(item.index, reading: reading, foreground: foreground, lead: lead)
                                            .padding(.bottom, reading.spacing(after: item.index, normal: spacing))
                                    }
                                }
                                .id(item.id)
                            }
                            if showsEndCredits { endCredits }
                        }
                        .frame(width: max(0, width - 8), alignment: .topLeading)
                        .padding(.top, timed ? max(14, bounds.size.height * 0.28) : 12)
                        .padding(.bottom, 16)
                        .padding(.horizontal, 4 + bleed)
                        .background { ReaderScrollLimit().accessibilityHidden(true) }
                    }
                    .defaultScrollAnchor(.top)
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    .modifier(ReaderEndVisibility { atEnd = $0 })
                    .modifier(ManualLyricScroll {
                        if timed { following = false }
                    })
                    .mask { readerMask(timed: timed) }
                    .onChange(of: destination, initial: true) { before, next in
                        guard following && settings.follow, let next else { return }
                        let jump = before.flatMap { reading.targetIndices[$0] }.map { old in
                            abs((reading.targetIndices[next] ?? old) - old) > 3
                        } ?? false
                        scroll(proxy, to: next, animated: before != next, gliding: jump)
                    }
                    .onChange(of: bounds.size) {
                        if following && settings.follow { scroll(proxy, to: destination, animated: false) }
                    }
                    .onChange(of: settings.follow) { _, enabled in
                        if enabled {
                            following = true
                            scroll(proxy, to: destination, gliding: true)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !following, settings.follow, timed {
                            Button {
                                following = true
                                scroll(proxy, to: destination, gliding: true)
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
                LyricCredits(document: document, interfaceFont: settings.interfaceFont, alignment: alignment)
            case .contributors:
                if !document.writers.isEmpty {
                    LyricWriters(names: document.writers, interfaceFont: settings.interfaceFont, alignment: alignment)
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

    @ViewBuilder private func countdown(_ gap: ReaderGap) -> some View {
        if gap.appears(at: time), !reviewing {
            let trailing = settings.lyricAlignment == .trailing ||
                (settings.lyricAlignment == .natural && ((gap.singer == .duet) != settings.flipDuet))
            CountdownDots(gap: gap, time: time, simple: settings.simpleLyrics, fontSize: settings.fontSize)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        }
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
                           time: animation, active: active, past: past, timed: timed,
                           duet: reading.duet, settings: settings, reviewing: reviewing, estimated: document.estimated)
            .equatable()
        let distance = lead.map { abs(index - $0) } ?? 0
        let blur = !active && !past && !reviewing && !settings.compactLyrics && settings.follow && following
            ? min(4.465, Double(max(0, distance - 1))) * 0.625 * settings.activeMotion.blurStrength
            : 0
        Group {
            if let seek, timed {
                Button { seek(line.start) } label: { row }
                    .buttonStyle(.plain)
                    .accessibilityHint("Seek to \(clockText(line.start))")
                    .accessibilityAddTraits(active ? [.isSelected] : [])
            } else {
                row
            }
        }
        .blur(radius: blur)
        .opacity(faded ? 0.7 : 1)
    }

    private func scroll(_ proxy: ScrollViewProxy, to target: ReaderTarget?, animated: Bool = true, gliding: Bool = false) {
        guard let target else { return }
        let move = { proxy.scrollTo(target, anchor: .center) }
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

private struct ReaderScrollLimit: UIViewRepresentable {
    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) { view.limitBounce() }

    final class Marker: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            limitBounce()
        }

        func limitBounce() {
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    scroll.bounces = false
                    return
                }
                parent = view.superview
            }
        }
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
    case interlude(UUID)
}

private struct ReaderGap {
    let start: TimeInterval
    let end: TimeInterval
    let nextID: UUID
    let singer: Singer

    func appears(at time: TimeInterval) -> Bool { time >= start && time < end - 0.5 }
}

private final class ReaderTiming {
    struct Item: Identifiable {
        let id: ReaderTarget
        let index: Int
        var gap: ReaderGap?
    }

    struct Prepared {
        var lines: [LyricLine]
        var ends: [TimeInterval]
        var items: [Item]
        var gaps: [ReaderGap]
        var targetIndices: [ReaderTarget: Int]
        var leadSingers: [UUID: Singer]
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

        func lead(at time: TimeInterval) -> Int? {
            activeLead(at: time)
                ?? lines.indices.last { !lines[$0].backing && lines[$0].start <= time }
                ?? lines.indices.first { !lines[$0].backing }
                ?? lines.indices.first
        }
    }

    private var current: Prepared?

    func prepare(_ lines: [LyricLine], timed: Bool) -> Prepared {
        if let current, current.lines == lines, current.timed == timed { return current }
        let ends = lines.map(\.vocalEnd)
        var items = [Item]()
        var gaps = [ReaderGap]()
        var targets = [ReaderTarget: Int]()
        var priorEnd = 0.0
        for (index, line) in lines.enumerated() {
            if timed && !line.backing && line.start - priorEnd >= 2.5 {
                let gap = ReaderGap(start: priorEnd, end: line.start, nextID: line.id, singer: line.singer)
                let id = ReaderTarget.interlude(gap.nextID)
                gaps.append(gap)
                items.append(Item(id: id, index: index, gap: gap))
                targets[id] = index
            }
            let id = ReaderTarget.lyric(line.id)
            items.append(Item(id: id, index: index))
            targets[id] = index
            priorEnd = max(priorEnd, ends[index])
        }
        let leadSingers = Dictionary(lines.filter { !$0.backing }.map { ($0.id, $0.singer) }, uniquingKeysWith: { first, _ in first })
        let prepared = Prepared(lines: lines, ends: ends, items: items, gaps: gaps, targetIndices: targets, leadSingers: leadSingers,
                                duet: lines.contains { $0.singer == .duet && !$0.backing }, timed: timed)
        current = prepared
        return prepared
    }
}

private struct CountdownDots: View {
    let gap: ReaderGap
    let time: TimeInterval
    let simple: Bool
    let fontSize: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var captionSize = 36.0

    var body: some View {
        let em = captionSize * min(max(fontSize, 0.7), 1.7)
        let fraction = (time - gap.start) / max(0.01, gap.end - gap.start - 0.55)
        HStack(spacing: em * 0.13) {
            ForEach(0..<3) { index in
                let phase = min(1, max(0, fraction * 3 - Double(index)))
                let glow = min(1, phase / 0.6)
                let swell = reduceMotion || simple ? 1 : 0.75 + phase / 4 + sin(phase * .pi) * 0.12
                Circle()
                    .fill(.white.opacity(0.35 + 0.65 * glow))
                    .frame(width: em * 0.31, height: em * 0.31)
                    .scaleEffect(swell)
                    .offset(y: reduceMotion || simple ? 0 : -sin(phase * .pi) * em * 0.08)
                    .shadow(color: .white.opacity(simple || reduceMotion ? 0 : glow * 0.6), radius: 4 + glow * 6)
            }
        }
        .frame(height: em)
        .accessibilityLabel("Next line in \(Int(ceil(gap.end - time))) seconds")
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
private struct LyricRow: View, Equatable {
    let line: LyricLine
    let alignmentSinger: Singer
    let end: TimeInterval
    let time: LyricAnimationTime?
    let active: Bool
    let past: Bool
    let timed: Bool
    let duet: Bool
    let settings: LyssnaSettings
    let reviewing: Bool
    let estimated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 36
    @State private var generatedReading = ""

    private var trailing: Bool {
        switch settings.lyricAlignment {
        case .leading: return false
        case .trailing: return true
        case .natural: return (alignmentSinger == .duet) != (settings.flipDuet && duet)
        }
    }
    private var alignment: HorizontalAlignment { trailing ? .trailing : .leading }
    private var wordCase: LyricWordCase { reviewing ? .original : settings.wordCase }
    private var points: CGFloat { size * min(max(settings.fontSize, 0.7), 1.7) * (line.backing ? 0.58 : 1) }
    private var font: Font { (reviewing ? .inter : settings.font).sized(points, weight: line.backing ? .semibold : .bold) }

    private var accent: Color { reviewing ? .white : LyssnaColor.singer(line.singer) }
    private var reading: String { line.romanization.isEmpty ? generatedReading : line.romanization }
    private var style: LyricAnimatorStyle {
        LyricAnimatorStyle(values: reviewing ? MotionPreset() : settings.activeMotion,
                            legacy: !reviewing && settings.animatorPreset == .legacy,
                            simple: !reviewing && settings.simpleLyrics, reduceMotion: reduceMotion || reviewing)
    }
    private var readingStyle: LyricAnimatorStyle {
        var reading = style
        reading.strength = 0.35
        return reading
    }
    private var sung: Double { line.backing ? 0.6 : style.simple ? 1 : 0.85 }
    private var unsung: Double { line.backing || style.simple ? 0.3 : 0.5 }
    private var opacity: Double { active ? 1 : style.simple ? (past ? 0.35 : 0.45) : (past ? 0.497 : 0.51) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.alignmentSinger == rhs.alignmentSinger
            && lhs.end == rhs.end && lhs.time == rhs.time && lhs.active == rhs.active
            && lhs.past == rhs.past && lhs.timed == rhs.timed && lhs.duet == rhs.duet
            && lhs.settings == rhs.settings && lhs.reviewing == rhs.reviewing && lhs.estimated == rhs.estimated
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 5) {
            if settings.showSectionHeaders, let section = line.section, !section.isEmpty {
                Text(section)
                    .font(settings.interfaceFont.styled(.caption, size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if !line.words.isEmpty, timed {
                TimedLine(words: line.words, time: time, font: font, em: points, accent: accent, alignment: alignment,
                          highlight: !reviewing && settings.effects.contains(.highlighter),
                          style: style, estimated: estimated, sung: past, wordCase: wordCase,
                          markerRGB: settings.markerRGB, sungOpacity: sung, unsungOpacity: unsung)
            } else {
                let progress = timed && !style.simple && active ? LyricMotionCue.progress(
                    time?.position ?? line.start, start: line.start, end: end
                ) : nil
                LyricLineFill(text: wordCase.apply(line.text), font: font, color: .white, progress: progress,
                              sungOpacity: active || past ? sung : unsung, unsungOpacity: unsung)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settings.effects.contains(.romanization), !reading.isEmpty {
                if timed, let words = line.romanizedWords, !words.isEmpty {
                    TimedLine(words: words, time: time, font: settings.interfaceFont.styled(.callout, size: 16, weight: .semibold),
                              em: 16, accent: accent, alignment: alignment, highlight: false,
                              style: readingStyle, estimated: estimated, sung: past)
                } else {
                    Text(reading)
                        .font(settings.interfaceFont.styled(.callout, size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(active ? 0.80 : 0.44))
                }
            }
            if settings.effects.contains(.translations), !line.translation.isEmpty {
                Text(line.translation)
                    .font(settings.interfaceFont.styled(.callout, size: 16))
                    .foregroundStyle(LyssnaColor.paper.opacity(active ? 0.82 : 0.43))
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
        .task(id: settings.effects.contains(.romanization)) {
            if settings.effects.contains(.romanization), line.romanization.isEmpty,
               let value = line.text.applyingTransform(.toLatin, reverse: false), value != line.text {
                generatedReading = value
            }
        }
    }

    private var accessibilityText: String {
        var parts = [line.backing ? "Backing vocals" : "", line.singer == .lead ? "" : line.singer.title, line.text]
        if settings.effects.contains(.romanization) { parts.append(reading) }
        if settings.effects.contains(.translations) { parts.append(line.translation) }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }
}
