import SwiftUI

struct CreatorAudioTimeline: View {
    let audio: EditorAudio
    let position: TimeInterval
    let offset: TimeInterval
    let spectrumStyle: CreatorSpectrumStyle?
    let beat: CreatorBeat?
    let subdivision: Int
    let seek: ((TimeInterval) -> Void)?
    let lanes: CreatorTimingLanes
    let selection: CreatorTimingLanes.Selection?
    let lyricOffset: TimeInterval
    let selectSegment: (CreatorTimingLanes.Selection) -> Void
    let previewSegment: (CreatorTimingLanes.Selection) -> Void
    let editSegment: (CreatorTimingLanes.Selection, CreatorTimingLanes.Edge, TimeInterval, Bool, Bool) -> Void

    @AppStorage("Lyssna.creator.spectrum.zoom") private var zoom = Zoom.track
    @AppStorage("Lyssna.creator.spectrum.voice") private var voice = false
    @AppStorage("Lyssna.creator.spectrum.follow") private var follow = true
    @AppStorage("Lyssna.creator.spectrum.center") private var centered = false
    @AppStorage("Lyssna.creator.spectrum.lyricLanes") private var showLanes = true
    @AppStorage("Lyssna.creator.spectrum.everyLine") private var showAllLines = true
    @AppStorage("Lyssna.creator.spectrum.snapEdits") private var snapEdits = false
    @AppStorage("Lyssna.creator.spectrum.linkEdges") private var linkEdges = true
    @State private var heldStart: TimeInterval?
    @State private var frozenWindow: ClosedRange<TimeInterval>?
    @State private var detail: Detail?

    private enum Zoom: String, CaseIterable, Identifiable {
        case track, wide, medium, close

        var id: Self { self }
        var seconds: TimeInterval? {
            switch self {
            case .track: nil
            case .wide: 30
            case .medium: 12
            case .close: 4
            }
        }
        var label: String { seconds.map { "\(Int($0)) seconds" } ?? "Entire recording" }
    }

    private struct Request: Equatable, Sendable {
        let source: URL
        let range: ClosedRange<TimeInterval>
        let voice: Bool
    }

    private struct Detail {
        let request: Request
        let audio: AudioAnalysis
    }

    private var length: TimeInterval { min(audio.duration, zoom.seconds ?? audio.duration) }
    private var viewport: ClosedRange<TimeInterval> {
        let duration = audio.duration
        if let frozenWindow { return frozenWindow }
        guard length > 0, length < duration else { return 0...duration }
        let page = floor(position / length) * length
        let desired = centered ? position - length / 2 : heldStart ?? page
        let start = min(max(0, desired), max(0, duration - length))
        return start...min(duration, start + length)
    }

    private var request: Request? {
        guard let source = audio.sourceURL, length > 0 else { return nil }
        let useVoice = voice && spectrumStyle != nil
        guard zoom != .track || useVoice else { return nil }
        let stride = length / 2
        let start = floor(viewport.lowerBound / stride) * stride
        let end = min(audio.duration, start + length + stride)
        return Request(source: source, range: start...end, voice: useVoice)
    }

    var body: some View {
        let view = viewport
        let request = request
        let visibleDetail = detail.flatMap { detail in
            detail.request.source == request?.source && detail.request.voice == request?.voice &&
                detail.request.range.overlaps(view) ? detail : nil
        }
        VStack(spacing: 4) {
            if let analysis = visibleDetail?.audio ?? audio.waveform {
                let range = visibleDetail?.request.range ?? (0...audio.duration)
                if showLanes {
                    CreatorTimingLaneView(lanes: lanes, selection: selection, timeSpan: shifted(view),
                                          offset: lyricOffset, showAll: showAllLines, canEdit: seek != nil,
                                          select: selectSegment, freeze: { frozenWindow = $0 ? view : nil }) { target, edge, delta in
                        editSegment(target, edge, delta, snapEdits, linkEdges)
                    }
                }
                EditorWaveform(analysis: analysis, spectrumStyle: spectrumStyle,
                               progress: (position - view.lowerBound) / max(0.001, length),
                               beat: beat, timeSpan: shifted(view), dataSpan: shifted(range), subdivision: subdivision)
                    .overlay {
                        GeometryReader { bounds in
                            Color.clear
                                .contentShape(.rect)
                                .gesture(SpatialTapGesture().onEnded { event in
                                    guard let seek, bounds.size.width > 0 else { return }
                                    let fraction = min(1, max(0, event.location.x / bounds.size.width))
                                    seek(view.lowerBound + length * fraction + offset)
                                })
                        }
                        .accessibilityHidden(true)
                    }
                    .accessibilityValue("\(clockText(view.lowerBound + offset)) to \(clockText(view.upperBound + offset))")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: seek?(position + offset + 0.25)
                        case .decrement: seek?(position + offset - 0.25)
                        @unknown default: break
                        }
                    }
            }
            HStack {
                Button("Previous audio window", systemImage: "chevron.left") { browse(-length) }
                    .labelStyle(.iconOnly)
                    .disabled(view.lowerBound <= 0 || (centered && seek == nil))
                Spacer()
                Text("\(clockText(view.lowerBound + offset)) – \(clockText(view.upperBound + offset))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Next audio window", systemImage: "chevron.right") { browse(length) }
                    .labelStyle(.iconOnly)
                    .disabled(view.upperBound >= audio.duration || (centered && seek == nil))
                Menu("Audio view", systemImage: "waveform") {
                    Picker("Zoom", selection: $zoom) {
                        ForEach(Zoom.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Follow playback", isOn: $follow)
                    Toggle("Center playhead", isOn: $centered)
                    if spectrumStyle != nil { Toggle("Voice view", isOn: $voice) }
                    Section("Lyric timing") {
                        if let selection, lanes.segments.contains(where: { $0.selection == selection }) {
                            Button(audio.previewing ? "Stop preview" : "Preview selection", systemImage: "headphones") {
                                if audio.previewing { audio.pause() }
                                else { previewSegment(selection) }
                            }
                            .disabled(seek == nil)
                        }
                        Toggle("Show lyric lanes", isOn: $showLanes)
                        if showLanes {
                            Toggle("Show every line", isOn: $showAllLines)
                            Toggle("Snap timing edits", isOn: $snapEdits)
                            Toggle("Link touching boundaries", isOn: $linkEdges)
                        }
                    }
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .onAppear { if !follow { heldStart = viewport.lowerBound } }
        .onChange(of: follow) { _, enabled in
            heldStart = enabled ? nil : (heldStart ?? viewport.lowerBound)
            if !enabled { centered = false }
        }
        .onChange(of: centered) { _, enabled in
            if enabled { follow = true }
        }
        .onChange(of: zoom) { _, _ in
            heldStart = follow ? nil : viewport.lowerBound
        }
        .onChange(of: audio.sourceVersion) { _, _ in
            detail = nil
            frozenWindow = nil
            heldStart = follow ? nil : viewport.lowerBound
        }
        .task(id: request) {
            guard let request, detail?.request != request else { return }
            let render = Task.detached(priority: .userInitiated) {
                AudioAnalysis.read(request.source, range: request.range, voice: request.voice)
            }
            let analysis = await withTaskCancellationHandler {
                await render.value
            } onCancel: {
                render.cancel()
            }
            if !Task.isCancelled, let analysis { detail = Detail(request: request, audio: analysis) }
        }
    }

    private func shifted(_ range: ClosedRange<TimeInterval>) -> ClosedRange<TimeInterval> {
        (range.lowerBound + offset)...(range.upperBound + offset)
    }

    private func browse(_ shift: TimeInterval) {
        if centered {
            seek?(position + offset + shift)
        } else {
            heldStart = min(max(0, viewport.lowerBound + shift), max(0, audio.duration - length))
            follow = false
        }
    }
}
