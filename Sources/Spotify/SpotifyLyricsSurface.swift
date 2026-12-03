import SwiftUI
import UIKit

@MainActor
final class SpotifyLyricsMount: UIView {
    let hosting: UIHostingController<SpotifyLyricsSurface>
    private var obscured = [ObjectIdentifier: OriginalSubview]()
    private var ready = false
    private let compact: Bool

    @MainActor private final class OriginalSubview {
        weak var view: UIView?
        let alpha: CGFloat
        let accessibilityHidden: Bool

        init(_ view: UIView) {
            self.view = view
            alpha = view.alpha
            accessibilityHidden = view.accessibilityElementsHidden
        }

        func restore() {
            if view?.alpha == 0 { view?.alpha = alpha }
            view?.accessibilityElementsHidden = accessibilityHidden
        }
    }

    init(session: LyssnaSession, compact: Bool, open: @escaping () -> Void) {
        self.compact = compact
        hosting = UIHostingController(rootView: SpotifyLyricsSurface(session: session, compact: compact, open: open))
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        hosting.overrideUserInterfaceStyle = .dark
        hosting.view.backgroundColor = .clear
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        hosting.rootView.visibilityChanged = { [weak self] ready in
            self?.updateVisibility(ready)
        }
        addSubview(hosting.view)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func place(in host: UIView, controller: UIViewController) {
        if hosting.parent !== controller {
            if hosting.parent != nil {
                hosting.willMove(toParent: nil)
                hosting.removeFromParent()
            }
            controller.addChild(hosting)
            hosting.didMove(toParent: controller)
        }
        let bounds = host.bounds
        if compact {
            // Keep the active line on Spotify's baseline and make room for one neighbor on either side.
            frame = bounds.insetBy(dx: 0, dy: min(0, (bounds.height - 70) / 2))
        } else {
            frame = bounds
        }
        if hosting.view.frame != self.bounds { hosting.view.frame = self.bounds }
        if host.subviews.last !== self { host.bringSubviewToFront(self) }
        updateVisibility(ready)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            updateVisibility(false)
            hosting.willMove(toParent: nil)
            hosting.removeFromParent()
        }
    }

    private func updateVisibility(_ value: Bool) {
        ready = value
        isUserInteractionEnabled = value && !compact
        accessibilityElementsHidden = !value
        guard ready, let host = superview else {
            for entry in obscured.values { entry.restore() }
            obscured.removeAll()
            return
        }
        for view in host.subviews where view !== self {
            let id = ObjectIdentifier(view)
            if obscured[id]?.view !== view { obscured[id] = OriginalSubview(view) }
            view.alpha = 0
            view.accessibilityElementsHidden = true
        }
        obscured = obscured.filter { $0.value.view != nil }
    }
}

struct SpotifyLyricsSurface: View {
    let session: LyssnaSession
    let compact: Bool
    let open: () -> Void
    var visibilityChanged: (Bool) -> Void = { _ in }
    @ObservedObject private var preferences: LyssnaPreferences

    init(session: LyssnaSession, compact: Bool, open: @escaping () -> Void) {
        self.session = session
        self.compact = compact
        self.open = open
        _preferences = ObservedObject(wrappedValue: session.preferences)
    }

    var body: some View {
        let settings = preferences.values
        let request = session.request
        let lyrics = session.lyricsForDisplay(settings)
        let ready = lyrics.map { !$0.instrumental && !$0.lines.isEmpty && (!compact || $0.timing != .text) } ?? false
        Group {
            if ready, let lyrics {
                let offset = session.offset + lyrics.offset
                if compact {
                    LyricPlaybackTimeline(playing: session.playback.playing) { frame in
                        SpotifyCaption(lyrics: lyrics, time: session.playback.time(at: frame) - offset,
                                       frame: frame, settings: settings)
                    }
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Lyrics")
                                .font(settings.interfaceFont.styled(.headline, size: 17, weight: .bold))
                            Spacer()
                            Button(action: open) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Open Lyssna Lyrics")
                        }
                        .padding(.leading, 3)
                        LyricPlaybackTimeline(playing: session.playback.playing) { frame in
                            LyricReader(document: lyrics, time: session.playback.time(at: frame) - offset, settings: settings,
                                        frame: frame, reviewing: session.reviewingLyrics(settings),
                                        showsEndCredits: true, seek: { _ = session.playback.seek($0 + offset) })
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(LyssnaColor.panel, in: RoundedRectangle(cornerRadius: 16))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
            } else {
                Color.clear
            }
        }
        .id(request.song?.uri)
        .task(id: request) { await session.load(request) }
        .onChange(of: ready, initial: true) { _, ready in visibilityChanged(ready) }
        .onAppear { visibilityChanged(ready) }
    }
}

private struct SpotifyCaption: View {
    let lyrics: LyricDocument
    let time: TimeInterval
    let frame: TimeInterval
    let settings: LyssnaSettings

    var body: some View {
        let lines = lyrics.lines.filter { !$0.backing }
        let index = lines.lastIndex { $0.start <= time } ?? 0
        if lines.indices.contains(index) {
            let line = lines[index]
            let marker = settings.effects.contains(.highlighter)
            let words = marker ? HighlighterTiming.words(for: line, endingAt: line.vocalEnd) : line.words
            let font = settings.font.styled(.headline, size: 18, weight: .bold)
            VStack(alignment: .leading, spacing: 2) {
                neighbor(lines.indices.contains(index - 1) ? lines[index - 1] : nil)
                if words.isEmpty {
                    Text(verbatim: settings.wordCase.apply(line.text))
                        .font(font)
                        .lineLimit(1)
                } else {
                    TimedLine(words: words, time: .init(position: time, frame: frame), font: font,
                              em: 18, accent: LyssnaColor.mint, alignment: .leading, highlight: marker,
                              style: LyricAnimatorStyle(values: settings.activeMotion, simple: settings.simpleLyrics),
                              estimated: lyrics.estimated, wordCase: settings.wordCase,
                              markerRGB: settings.markerRGB, unsungOpacity: 0.68, lineLimit: 1)
                        .accessibilityLabel(line.text)
                }
                neighbor(lines.indices.contains(index + 1) ? lines[index + 1] : nil)
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.text)
        }
    }

    private func neighbor(_ line: LyricLine?) -> some View {
        Text(verbatim: line.map { settings.wordCase.apply($0.text) } ?? " ")
            .font(settings.font.styled(.caption, size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.32))
            .lineLimit(1)
            .accessibilityHidden(true)
    }
}
