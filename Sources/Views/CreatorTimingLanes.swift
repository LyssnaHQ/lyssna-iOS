import SwiftUI

struct CreatorTimingLanes: Sendable {
    struct Selection: Equatable, Hashable, Sendable {
        let line: UUID
        let word: Int?
    }

    struct Segment: Sendable {
        let selection: Selection
        let start: TimeInterval
        let end: TimeInterval
        let text: String
        let singer: Singer
        let backing: Bool
        var lane = 0
    }

    enum Edge: Equatable {
        case start, move, end
    }

    private struct Row {
        let segments: [Segment]
        var start: TimeInterval { segments[0].start }
        var end: TimeInterval { segments.map(\.end).max() ?? start }
        var backing: Bool { segments[0].backing }
    }

    let segments: [Segment]
    let voices: LyricSectionVoices

    init(lines: [LyricLine] = []) {
        voices = LyricSectionVoices(lines)
        let rows: [Row] = lines.compactMap { line in
            let words = line.words.enumerated().compactMap { index, word -> Segment? in
                guard word.hasTiming else { return nil }
                return Segment(selection: Selection(line: line.id, word: index), start: word.start, end: word.end,
                               text: word.text.stripped, singer: word.singer ?? line.singer, backing: line.backing)
            }
            if !words.isEmpty {
                return Row(segments: words.sorted { $0.start < $1.start })
            }
            guard line.start.isFinite, line.end.isFinite, line.start >= 0, line.end > line.start else { return nil }
            return Row(segments: [Segment(selection: Selection(line: line.id, word: nil), start: line.start,
                                          end: line.end, text: line.text, singer: line.singer, backing: line.backing)])
        }.sorted { $0.start < $1.start }

        func intersects(_ left: Row, _ right: Row) -> Bool {
            left.segments.contains { one in
                right.segments.contains { $0.start < one.end && one.start < $0.end }
            }
        }

        var placed = [(row: Row, lane: Int)]()
        var output = [Segment]()
        for row in rows {
            guard !Task.isCancelled else { break }
            placed.removeAll { $0.row.end <= row.start }
            let overlapping = placed.filter { intersects($0.row, row) }
            let lower = row.backing ? (overlapping.filter { !$0.row.backing }.map(\.lane).max() ?? 0) + 1 : 0
            let reserved = Set(overlapping.map(\.lane))
            var lane = lower
            while reserved.contains(lane) { lane += 1 }
            placed.append((row, lane))
            output.append(contentsOf: row.segments.map {
                var segment = $0
                segment.lane = lane
                return segment
            })
        }
        segments = output
    }
}

struct CreatorTimingLaneView: View {
    let lanes: CreatorTimingLanes
    let selection: CreatorTimingLanes.Selection?
    let group: Set<CreatorTimingLanes.Selection>?
    let timeSpan: ClosedRange<TimeInterval>
    let offset: TimeInterval
    let showAll: Bool
    let canEdit: Bool
    let select: (CreatorTimingLanes.Selection) -> Void
    let audition: ((CreatorTimingLanes.Selection) -> Void)?
    let freeze: (Bool) -> Void
    let edit: (CreatorTimingLanes.Selection, CreatorTimingLanes.Edge, TimeInterval) -> Void

    @GestureState private var drag: Drag?
    @State private var plotWidth: CGFloat = 0
    private let rowHeight: CGFloat = 26

    private struct Drag {
        let edge: CreatorTimingLanes.Edge
        let shift: TimeInterval
    }

    private var visible: [CreatorTimingLanes.Segment] {
        lanes.segments.filter {
            (showAll || $0.selection.line == selection?.line) &&
                $0.end + offset > timeSpan.lowerBound && $0.start + offset < timeSpan.upperBound
        }
    }

    var body: some View {
        let segments = visible
        let selected = segments.first { $0.selection == selection }
        if !segments.isEmpty {
            VStack(spacing: 0) {
                strip(segments, selected: selected)
                if let selected, canEdit, group == nil {
                    HStack {
                        handle("Start", symbol: "arrow.left.to.line", edge: .start, segment: selected)
                        if selected.selection.word != nil {
                            Spacer(minLength: 0)
                            handle("Move", symbol: "arrow.left.and.right", edge: .move, segment: selected)
                        }
                        Spacer(minLength: 0)
                        handle("End", symbol: "arrow.right.to.line", edge: .end, segment: selected)
                    }
                    .font(.caption.weight(.medium))
                }
            }
            .onChange(of: drag != nil) { _, active in freeze(active) }
        }
    }

    private func strip(_ segments: [CreatorTimingLanes.Segment], selected: CreatorTimingLanes.Segment?) -> some View {
        let firstLane = showAll ? 0 : segments.first?.lane ?? 0
        let lastLane = max(firstLane, segments.map(\.lane).max() ?? 0)
        let height = CGFloat(min(5, lastLane - firstLane + 1)) * rowHeight
        return GeometryReader { bounds in
            Canvas { context, size in
                for segment in segments {
                    let active = group?.contains(segment.selection) ?? (segment.selection == selected?.selection)
                    let shift = active ? drag?.shift ?? 0 : 0
                    let start = segment.start + (active && drag?.edge != .end ? shift : 0)
                    let end = segment.end + (active && drag?.edge != .start ? shift : 0)
                    let x = max(0, point(at: start, width: size.width))
                    let right = min(size.width, point(at: end, width: size.width))
                    let y = CGFloat(min(4, segment.lane - firstLane)) * rowHeight
                    let area = CGRect(x: x, y: y + 1, width: max(0, right - x), height: rowHeight - 3)
                    guard area.width > 0 else { continue }
                    let tint = lanes.voices.rows[segment.selection.line]?.color(for: segment.singer).map(LyssnaColor.rgb)
                        ?? LyssnaColor.singer(segment.singer)
                    let shape = Path(roundedRect: area, cornerRadius: 4)
                    context.fill(shape, with: .color(tint.opacity(active ? 0.8 : segment.backing ? 0.18 : 0.32)))
                    if active { context.stroke(shape, with: .color(tint), lineWidth: 1) }
                    if area.width > 22 {
                        let text = Text(segment.text).font(.caption2).foregroundColor(active ? LyssnaColor.ink : .white)
                        var clipped = context
                        clipped.clip(to: shape)
                        clipped.draw(text, in: area.insetBy(dx: 3, dy: 2))
                    }
                }
            }
            .contentShape(.rect)
            .gesture(laneTap(segments, firstLane: firstLane, width: bounds.size.width))
            .onChange(of: bounds.size.width, initial: true) { _, width in plotWidth = width }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private func laneTap(_ segments: [CreatorTimingLanes.Segment], firstLane: Int, width: CGFloat) -> some Gesture {
        SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { value in
            guard width > 0 else { return }
            let location: CGPoint
            let preview: Bool
            switch value {
            case .first(let event):
                location = event.location
                preview = group == nil
            case .second(let event):
                location = event.location
                preview = false
            }
            let time = timeSpan.lowerBound + location.x / width * span - offset
            let lane = Int(location.y / rowHeight) + firstLane
            guard let hit = segments.last(where: {
                min($0.lane, firstLane + 4) == lane && $0.start <= time && time < $0.end
            }) else { return }
            if preview, let audition { audition(hit.selection) }
            else { select(hit.selection) }
        }
    }

    private func handle(_ label: String, symbol: String, edge: CreatorTimingLanes.Edge,
                        segment: CreatorTimingLanes.Segment) -> some View {
        Label(label, systemImage: symbol)
            .frame(minWidth: 44, minHeight: 36)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 2)
                .updating($drag) { value, state, _ in
                    state = Drag(edge: edge, shift: seconds(value.translation.width))
                }
                .onEnded { value in
                    edit(segment.selection, edge, seconds(value.translation.width))
                })
            .accessibilityLabel("\(label) timing for \(segment.text)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: edit(segment.selection, edge, 0.025)
                case .decrement: edit(segment.selection, edge, -0.025)
                @unknown default: break
                }
            }
    }

    private var span: TimeInterval { max(0.001, timeSpan.upperBound - timeSpan.lowerBound) }

    private func point(at time: TimeInterval, width: CGFloat) -> CGFloat {
        (time + offset - timeSpan.lowerBound) * width / span
    }

    private func seconds(_ distance: CGFloat) -> TimeInterval {
        guard plotWidth > 0 else { return 0 }
        return distance * span / plotWidth
    }
}
