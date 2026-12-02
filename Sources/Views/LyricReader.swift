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
            GeometryReader { bounds in
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: reviewing || settings.compactLyrics ? 14 : 23) {
                            if document.timing != .text {
                                Color.clear.frame(height: max(14, bounds.size.height * 0.19))
                            }
                            ForEach(document.lines) { line in
                                lyricRow(line).id(line.id)
                            }
                            if document.timing != .text {
                                Color.clear.frame(height: max(32, bounds.size.height * 0.42))
                            }
                        }
                        .padding(.vertical, 12)
                        .padding(.horizontal, 4)
                    }
                    .defaultScrollAnchor(.top)
                    .scrollIndicators(.hidden)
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
                    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in
                        if document.timing != .text { following = false }
                    })
                    .onChange(of: lead?.id, initial: true) { _, _ in
                        if following && settings.follow { scroll(reader) }
                    }
                    .onChange(of: settings.follow) { _, enabled in
                        if enabled {
                            following = true
                            scroll(reader)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !following, settings.follow, document.timing != .text {
                            Button {
                                following = true
                                scroll(reader)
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
                           !document.lines.contains(where: { !$0.backing && $0.contains(time) }) {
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
    }

    @ViewBuilder private func lyricRow(_ line: LyricLine) -> some View {
        let active = document.timing == .text || line.contains(time)
        let row = LyricRow(line: line, time: time, active: active, timed: document.timing != .text,
                           duet: document.lines.contains { $0.singer == .duet && !$0.backing },
                           settings: settings, reviewing: reviewing)
        if let seek, document.timing != .text {
            Button { seek(line.start) } label: { row }
                .buttonStyle(.plain)
                .accessibilityHint("Seek to \(clockText(line.start))")
                .accessibilityAddTraits(active ? [.isSelected] : [])
        } else {
            row
        }
    }

    private func scroll(_ reader: ScrollViewProxy) {
        guard let id = lead?.id else { return }
        if reduceMotion || reviewing {
            reader.scrollTo(id, anchor: .center)
        } else {
            let response = 0.22 + min(max(settings.motion.response, 0), 1) * 0.55
            let damping = 0.5 + min(max(settings.motion.damping, 0), 1) * 0.5
            withAnimation(.spring(response: response, dampingFraction: damping)) {
                reader.scrollTo(id, anchor: .center)
            }
        }
    }
}

private struct LyricRow: View {
    let line: LyricLine
    let time: TimeInterval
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
        .system(size: size * min(max(settings.fontSize, 0.7), 1.7) * (line.backing ? 0.66 : 1),
                weight: line.backing ? .medium : .bold, design: reviewing ? .default : settings.font.design)
    }

    private var accent: Color { reviewing ? .white : LyssnaColor.singer(line.singer) }
    private var reading: String { line.romanization.isEmpty ? generatedReading : line.romanization }

    var body: some View {
        VStack(alignment: alignment, spacing: 5) {
            if let section = line.section, !section.isEmpty {
                Text(section)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if !line.words.isEmpty, timed, active {
                TimedLine(words: line.words, time: time, font: font, accent: accent, alignment: alignment,
                          highlight: !reviewing && settings.effects.contains(.highlighter),
                          lift: reduceMotion || reviewing ? 0 : settings.motion.lift, wordCase: wordCase)
            } else {
                Text(wordCase.apply(line.text))
                    .font(font)
                    .foregroundStyle(active ? LyssnaColor.paper : LyssnaColor.paper.opacity(line.backing ? 0.38 : 0.50))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settings.effects.contains(.romanization), !reading.isEmpty {
                if active, timed, let words = line.romanizedWords, !words.isEmpty {
                    TimedLine(words: words, time: time, font: .callout.weight(.semibold), accent: accent,
                              alignment: alignment, highlight: false, lift: 0)
                } else {
                    Text(reading)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(accent.opacity(active ? 0.88 : 0.44))
                }
            }
            if settings.effects.contains(.translations), !line.translation.isEmpty {
                Text(line.translation)
                    .font(.callout)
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

private struct TimedLine: View {
    let words: [LyricWord]
    let time: TimeInterval
    let font: Font
    let accent: Color
    let alignment: HorizontalAlignment
    let highlight: Bool
    let lift: Double
    var wordCase: LyricWordCase = .original

    var body: some View {
        WordWrap(alignment: alignment) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                HStack(spacing: 0) {
                    ForEach(Array(group.enumerated()), id: \.offset) { _, word in
                        fragment(word)
                    }
                }
            }
        }
        .font(font)
        .accessibilityHidden(true)
    }

    private var groups: [[LyricWord]] {
        words.reduce(into: [[LyricWord]]()) { groups, word in
            if groups.isEmpty || word.text.first?.isWhitespace == true { groups.append([word]) }
            else { groups[groups.count - 1].append(word) }
        }
    }

    private func fragment(_ word: LyricWord) -> some View {
        let progress = min(max((time - word.start) / max(0.015, word.end - word.start), 0), 1)
        let tint = word.singer.map(LyssnaColor.singer) ?? accent
        let text = wordCase.apply(word.text)
        return Text(text)
            .foregroundStyle(LyssnaColor.paper.opacity(0.58))
            .fixedSize()
            .overlay {
                GeometryReader { size in
                    Text(text)
                        .foregroundStyle(highlight ? LyssnaColor.ink : tint)
                        .fixedSize()
                        .background(highlight ? tint : .clear)
                        .frame(width: size.size.width * progress, height: size.size.height, alignment: .leading)
                        .clipped()
                }
            }
            .offset(y: -sin(progress * .pi) * min(max(lift, 0), 1) * 6)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(document.estimated ? "\(document.source.title) · Estimated word timing" : "\(document.source.title) · \(document.timing.title)")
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
                if !document.writers.isEmpty { Text("Written by \(document.writers.joined(separator: ", "))").font(.caption) }
            }
        }
        .foregroundStyle(LyssnaColor.paper.opacity(0.78))
        .tint(LyssnaColor.mint)
    }
}
