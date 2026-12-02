import SwiftUI

struct LyricReader: View {
    let document: LyricDocument
    let time: TimeInterval
    let settings: LyssnaSettings
    var reviewing = false
    var seek: ((TimeInterval) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var following = true
    @State private var scrollPosition: UUID?

    private var lead: LyricLine? {
        guard document.timing != .text else { return nil }
        let focus = time + (reviewing ? 0 : settings.followLead)
        return document.lines.last { !$0.backing && $0.contains(focus) }
            ?? document.lines.last { !$0.backing && $0.start <= focus }
            ?? document.lines.first { !$0.backing }
            ?? document.lines.first
    }

    private var nextLine: LyricLine? {
        guard document.timing != .text else { return nil }
        return document.lines.first { !$0.backing && $0.start > time }
    }

    var body: some View {
        if document.instrumental {
            ContentUnavailableView("Instrumental", systemImage: "music.note", description: Text("This track has no vocals."))
        } else {
            let duet = document.lines.contains { $0.singer == .duet && !$0.backing }
            let foreground = document.lines.last { !$0.backing && $0.contains(time) }
            GeometryReader { bounds in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: reviewing || settings.compactLyrics ? 14 : 23) {
                        ForEach(document.lines) { line in
                            lyricRow(line, duet: duet, foreground: foreground)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.top, document.timing == .text ? 12 : max(14, bounds.size.height * 0.23))
                    .padding(.bottom, document.timing == .text ? 12 : max(32, bounds.size.height * 0.49))
                    .padding(.horizontal, 4)
                }
                .defaultScrollAnchor(.top)
                .scrollPosition(id: $scrollPosition, anchor: .center)
                .scrollIndicators(.hidden)
                .modifier(ManualLyricScroll {
                    if document.timing != .text { following = false }
                })
                .mask {
                    if document.timing == .text || reduceTransparency {
                        Rectangle()
                    } else {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black, location: 0.035),
                                               .init(color: .black, location: 0.94),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }
                .onChange(of: lead?.id, initial: true) { before, next in
                    if following && settings.follow { scroll(to: next, animated: before != next) }
                }
                .onChange(of: settings.follow) { _, enabled in
                    if enabled {
                        following = true
                        scroll(to: lead?.id)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !following, settings.follow, document.timing != .text {
                        Button {
                            following = true
                            scroll(to: lead?.id)
                        } label: {
                            Label("Follow", systemImage: "location.fill")
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .glassSurface(settings.glass, active: true)
                        }
                        .buttonStyle(.plain)
                        .padding(5)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if document.timing != .text, time >= 0, let nextLine,
                       nextLine.start - time >= 1, nextLine.start - time <= 5,
                       foreground == nil {
                        ProgressView(value: max(0, 1 - (nextLine.start - time) / 5))
                            .tint(LyssnaColor.mint)
                            .frame(width: 44)
                            .padding(6)
                            .accessibilityLabel("Next line in \(Int(ceil(nextLine.start - time))) seconds")
                    }
                }
            }
        }
    }

    @ViewBuilder private func lyricRow(_ line: LyricLine, duet: Bool, foreground: LyricLine?) -> some View {
        let timed = document.timing != .text
        let active = !timed || line.contains(time)
        let overlaps = settings.keepOverlaps && foreground.map { line.start < $0.end && line.end > $0.start } == true
        let faded = timed && !reviewing && settings.minimalLyrics && settings.follow && following
            && line.end <= time && !overlaps
        let row = LyricRow(line: line, time: timed && active ? time : nil, active: active, timed: timed,
                           duet: duet, settings: settings, reviewing: reviewing)
            .equatable()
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
        .opacity(faded ? 0 : 1)
        .allowsHitTesting(!faded)
        .accessibilityHidden(faded)
    }

    private func scroll(to id: UUID?, animated: Bool = true) {
        if reduceMotion || reviewing || !animated {
            scrollPosition = id
        } else if !settings.smoothScroll {
            withAnimation(.easeInOut(duration: 0.24)) { scrollPosition = id }
        } else {
            let response = 0.22 + min(max(settings.motion.response, 0), 1) * 0.55
            let damping = 0.5 + min(max(settings.motion.damping, 0), 1) * 0.5
            withAnimation(.spring(response: response, dampingFraction: damping)) {
                scrollPosition = id
            }
        }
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
    let time: TimeInterval?
    let active: Bool
    let timed: Bool
    let duet: Bool
    let settings: LyssnaSettings
    let reviewing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 36
    @State private var generatedReading = ""

    private var trailing: Bool {
        switch settings.lyricAlignment {
        case .leading: return false
        case .trailing: return true
        case .natural: return (line.singer == .duet) != (settings.flipDuet && duet)
        }
    }
    private var alignment: HorizontalAlignment { trailing ? .trailing : .leading }
    private var wordCase: LyricWordCase { reviewing ? .original : settings.wordCase }
    private var font: Font {
        let points = size * min(max(settings.fontSize, 0.7), 1.7) * (line.backing ? 0.66 : 1)
        return (reviewing ? StageFont.inter : settings.font).sized(points, weight: line.backing ? .medium : .bold)
    }

    private var accent: Color { reviewing ? .white : LyssnaColor.singer(line.singer) }
    private var reading: String { line.romanization.isEmpty ? generatedReading : line.romanization }
    private var soft: Bool { !reviewing && settings.simpleLyrics }
    private var rest: Double { active ? 0.58 : (line.backing ? 0.38 : (soft ? 0.38 : 0.50)) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.time == rhs.time && lhs.active == rhs.active && lhs.timed == rhs.timed
            && lhs.duet == rhs.duet && lhs.settings == rhs.settings && lhs.reviewing == rhs.reviewing
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 5) {
            if let section = line.section, !section.isEmpty {
                Text(section)
                    .font(settings.interfaceFont.styled(.caption, size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if !line.words.isEmpty, timed {
                TimedLine(words: line.words, time: time, font: font, accent: accent, alignment: alignment,
                          highlight: !reviewing && settings.effects.contains(.highlighter),
                          lift: reduceMotion || reviewing ? 0 : settings.motion.lift * (soft ? 0.33 : 1),
                          wordCase: wordCase, markerRGB: settings.highlighterRGB, idleOpacity: rest)
            } else {
                Text(wordCase.apply(line.text))
                    .font(font)
                    .foregroundStyle(active ? LyssnaColor.paper : LyssnaColor.paper.opacity(rest))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settings.effects.contains(.romanization), !reading.isEmpty {
                if timed, let words = line.romanizedWords, !words.isEmpty {
                    TimedLine(words: words, time: time, font: settings.interfaceFont.styled(.callout, size: 16, weight: .semibold), accent: accent,
                              alignment: alignment, highlight: false, lift: 0, idleOpacity: active ? 0.72 : 0.44)
                } else {
                    Text(reading)
                        .font(settings.interfaceFont.styled(.callout, size: 16, weight: .semibold))
                        .foregroundStyle(accent.opacity(active ? 0.88 : 0.44))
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
        .padding(.horizontal, line.backing ? 12 : 0)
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

struct TimedLine: View {
    let words: [LyricWord]
    let time: TimeInterval?
    let font: Font
    let accent: Color
    let alignment: HorizontalAlignment
    let highlight: Bool
    let lift: Double
    var wordCase: LyricWordCase = .original
    var markerRGB: Int?
    var idleOpacity = 0.58
    var lineLimit: Int?

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                TimedText(words: words, time: time, accent: accent, highlight: highlight, lift: lift,
                          wordCase: wordCase, markerRGB: markerRGB, idleOpacity: idleOpacity)
            } else {
                groupedText
            }
        }
        .font(font)
        .lineLimit(lineLimit)
        .accessibilityHidden(true)
    }

    private var groupedText: some View {
        WordWrap(alignment: alignment) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                HStack(spacing: 0) {
                    ForEach(Array(group.enumerated()), id: \.offset) { _, word in
                        fragment(word)
                    }
                }
            }
        }
    }

    private var groups: [[LyricWord]] {
        words.reduce(into: [[LyricWord]]()) { groups, word in
            if groups.isEmpty || word.text.first?.isWhitespace == true { groups.append([word]) }
            else { groups[groups.count - 1].append(word) }
        }
    }

    private func fragment(_ word: LyricWord) -> some View {
        let progress = time.map { wordProgress($0, start: word.start, end: word.end) } ?? 0
        let tint = word.singer.map(LyssnaColor.singer) ?? accent
        let marker = markerRGB.map(LyssnaColor.rgb) ?? tint
        let text = wordCase.apply(word.text)
        return Text(text)
            .foregroundStyle(LyssnaColor.paper.opacity(idleOpacity))
            .fixedSize()
            .overlay {
                GeometryReader { size in
                    Text(text)
                        .foregroundStyle(highlight ? LyssnaColor.markerInk(for: markerRGB) : tint)
                        .fixedSize()
                        .background(highlight ? marker : .clear)
                        .frame(width: size.size.width * progress, height: size.size.height, alignment: .leading)
                        .clipped()
                }
            }
            .offset(y: -sin(progress * .pi) * min(max(lift, 0), 1) * 6)
    }
}

private func wordProgress(_ time: TimeInterval, start: TimeInterval, end: TimeInterval) -> Double {
    guard start.isFinite, end.isFinite, start >= 0, end > start else { return 0 }
    return min(max((time - start) / max(0.015, end - start), 0), 1)
}

@available(iOS 18.0, *)
private struct TimedWordAttribute: TextAttribute {
    let index: Int
    let start: TimeInterval
    let end: TimeInterval
    let singer: Singer?
}

@available(iOS 18.0, *)
private struct TimedText: View {
    let words: [LyricWord]
    let time: TimeInterval?
    let accent: Color
    let highlight: Bool
    let lift: Double
    let wordCase: LyricWordCase
    let markerRGB: Int?
    let idleOpacity: Double

    var body: some View {
        let text = words.enumerated().reduce(Text(verbatim: "")) { text, item in
            let (index, word) = item
            let cue = TimedWordAttribute(index: index, start: word.start, end: word.end, singer: word.singer)
            let piece = Text(verbatim: wordCase.apply(word.text)).customAttribute(cue)
            return Text("\(text)\(piece)")
        }
        text.foregroundStyle(.white)
            .textRenderer(WordSweep(time: time, accent: accent, highlight: highlight, lift: lift,
                                    markerRGB: markerRGB, idleOpacity: idleOpacity))
            .fixedSize(horizontal: false, vertical: true)
    }
}

@available(iOS 18.0, *)
private struct WordSweep: TextRenderer {
    let time: TimeInterval?
    let accent: Color
    let highlight: Bool
    let lift: Double
    let markerRGB: Int?
    let idleOpacity: Double

    var displayPadding: EdgeInsets { EdgeInsets(top: 6, leading: 0, bottom: 0, trailing: 0) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // A word can span several font or bidi runs. Carry its cumulative advance so
        // the sweep traverses each part in reading order.
        var widths = [Int: CGFloat]()
        for line in layout {
            for run in line {
                if let cue = run[TimedWordAttribute.self] {
                    widths[cue.index, default: 0] += run.typographicBounds.rect.width
                }
            }
        }
        var leading = [Int: CGFloat]()
        for line in layout {
            for run in line {
                var muted = context
                muted.opacity = idleOpacity
                guard let time, let cue = run[TimedWordAttribute.self] else {
                    muted.draw(run)
                    continue
                }
                let fullProgress = wordProgress(time, start: cue.start, end: cue.end)
                let bounds = run.typographicBounds.rect
                let consumed = leading[cue.index, default: 0]
                leading[cue.index] = consumed + bounds.width
                let width = min(bounds.width, max(0, (widths[cue.index] ?? bounds.width) * fullProgress - consumed))
                let rise = sin(fullProgress * .pi) * min(max(lift, 0), 1) * 6
                muted.translateBy(x: 0, y: -rise)
                muted.draw(run)
                guard width > 0 else { continue }

                let tint = cue.singer.map(LyssnaColor.singer) ?? accent
                let x = run.layoutDirection == .rightToLeft ? bounds.maxX - width : bounds.minX
                let clip = CGRect(x: x, y: bounds.minY - 3, width: width, height: bounds.height + 6)
                var fill = context
                fill.translateBy(x: 0, y: -rise)
                fill.clip(to: Path(clip))
                if highlight {
                    let marker = markerRGB.map(LyssnaColor.rgb) ?? tint
                    fill.fill(Path(roundedRect: bounds, cornerRadius: 3), with: .color(marker))
                }
                fill.addFilter(.colorMultiply(highlight ? LyssnaColor.markerInk(for: markerRGB) : tint))
                fill.draw(run)
            }
        }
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

struct LyricCredits: View {
    let document: LyricDocument
    var showsDetails = true
    var showsWriters = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(document.source.title) · \(document.timingTitle)")
                .font(.caption.weight(.semibold))
            if let credit = document.credit, !credit.isEmpty {
                Text(credit).font(.caption)
            }
            ForEach(document.creditLinks ?? []) { link in
                Link(destination: link.url) {
                    Label(link.role.map { "\($0) · \(link.name)" } ?? link.name, systemImage: "arrow.up.right")
                        .font(.caption)
                }
            }
            if showsDetails {
                if !document.contributors.isEmpty { Text(document.contributors.joined(separator: " · ")).font(.caption) }
                if showsWriters, !document.writers.isEmpty {
                    Text("Written by \(document.writers.joined(separator: ", "))").font(.caption)
                }
            }
        }
        .foregroundStyle(LyssnaColor.paper.opacity(0.78))
        .tint(LyssnaColor.mint)
    }
}
