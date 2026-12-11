import SwiftUI
import UIKit

@MainActor
final class SpotifyLyricsMount: UIView {
    private let hosting: UIHostingController<SpotifyLyricsSurface>
    private let compact: Bool
    private var replacing: Bool
    private weak var nativeView: UIView?
    private let nativeLifetime = NativeLifetime()
    private var obscured = [ObjectIdentifier: OriginalSubview]()
    private var backgrounds = [ObjectIdentifier: OriginalBackground]()

    private final class Visibility {
        weak var mount: SpotifyLyricsMount?
    }

    private final class NativeLifetime: UIView {
        weak var mount: SpotifyLyricsMount?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { mount?.detach() }
        }
    }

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

    @MainActor private final class OriginalBackground {
        weak var view: UIView?
        let color: UIColor?
        let configuration: UIBackgroundConfiguration?

        init(_ view: UIView) {
            self.view = view
            color = view.backgroundColor
            configuration = (view as? UICollectionViewCell)?.backgroundConfiguration
        }

        func restore() {
            if let cell = view as? UICollectionViewCell, cell.backgroundConfiguration == nil {
                cell.backgroundConfiguration = configuration
            }
            if view?.backgroundColor == .clear { view?.backgroundColor = color }
        }
    }

    init(session: LyssnaSession, compact: Bool, open: @escaping () -> Void) {
        self.compact = compact
        replacing = compact || SpotifyLyricsSurface.replacesCard(session, settings: session.preferences.values)
        let visibility = Visibility()
        hosting = UIHostingController(rootView: SpotifyLyricsSurface(session: session, compact: compact, open: open) { visible in
            visibility.mount?.setReplacing(visible)
        })
        super.init(frame: .zero)
        visibility.mount = self
        backgroundColor = .clear
        isUserInteractionEnabled = !compact && replacing
        autoresizingMask = compact ? [] : [.flexibleWidth, .flexibleHeight]
        nativeLifetime.isUserInteractionEnabled = false
        hosting.overrideUserInterfaceStyle = .dark
        hosting.view.backgroundColor = .clear
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(hosting.view)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func place(replacing native: UIView, in container: UIView, controller: UIViewController) {
        let cardCell = compact ? nil : enclosingCell(for: native)
        let nativeBounds = native.convert(native.bounds, to: container)
        let rect: CGRect
        if compact {
            rect = nativeBounds.insetBy(dx: 0, dy: min(0, (nativeBounds.height - 76) / 2))
        } else if let cardCell, cardCell.contentView === container {
            rect = CGRect(x: nativeBounds.minX, y: min(nativeBounds.minY, container.bounds.minY),
                          width: nativeBounds.width, height: max(nativeBounds.height, container.bounds.height))
        } else {
            rect = nativeBounds
        }
        guard rect.width > 0, rect.height > 0 else { return }

        if superview !== container || nativeView !== native {
            detach()
            nativeView = native
            container.addSubview(self)
            nativeLifetime.mount = self
            native.addSubview(nativeLifetime)
        }
        if hosting.parent !== controller {
            removeHostingParent()
            controller.addChild(hosting)
            hosting.didMove(toParent: controller)
        }
        if frame != rect { frame = rect }
        if hosting.view.frame != bounds { hosting.view.frame = bounds }
        if container.subviews.last !== self { container.bringSubviewToFront(self) }

        if replacing { obscureNative() }
    }

    private func setReplacing(_ visible: Bool) {
        guard replacing != visible else { return }
        replacing = visible
        isUserInteractionEnabled = !compact && visible
        if visible { obscureNative() }
        else { restoreAppearance() }
    }

    private func obscureNative() {
        guard let native = nativeView, let container = superview else { return }
        if !compact, let cardCell = enclosingCell(for: native), cardCell.contentView === container {
            for view in container.subviews where view !== self { obscure(view) }
            clearBackground(of: container)
            clearBackground(of: cardCell)
            if let background = cardCell.backgroundView { obscure(background) }
            if let selection = cardCell.selectedBackgroundView { obscure(selection) }
        } else {
            obscure(native)
        }
    }

    func detach() {
        nativeLifetime.mount = nil
        nativeLifetime.removeFromSuperview()
        removeFromSuperview()
        restore()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { restore() }
    }

    private func enclosingCell(for view: UIView) -> UICollectionViewCell? {
        var ancestor = view.superview
        while let current = ancestor {
            if let cell = current as? UICollectionViewCell { return cell }
            ancestor = current.superview
        }
        return nil
    }

    private func obscure(_ view: UIView) {
        let id = ObjectIdentifier(view)
        if obscured[id]?.view !== view { obscured[id] = OriginalSubview(view) }
        if view.alpha != 0 { view.alpha = 0 }
        if !view.accessibilityElementsHidden { view.accessibilityElementsHidden = true }
    }

    private func clearBackground(of view: UIView) {
        let id = ObjectIdentifier(view)
        if backgrounds[id]?.view !== view { backgrounds[id] = OriginalBackground(view) }
        if let cell = view as? UICollectionViewCell, cell.backgroundConfiguration != nil {
            cell.backgroundConfiguration = nil
        }
        if view.backgroundColor != .clear { view.backgroundColor = .clear }
    }

    private func restore() {
        restoreAppearance()
        removeHostingParent()
    }

    private func restoreAppearance() {
        for entry in obscured.values { entry.restore() }
        for entry in backgrounds.values { entry.restore() }
        obscured.removeAll()
        backgrounds.removeAll()
    }

    private func removeHostingParent() {
        if hosting.parent != nil {
            hosting.willMove(toParent: nil)
            hosting.removeFromParent()
        }
    }
}

struct SpotifyLyricsSurface: View {
    let session: LyssnaSession
    let compact: Bool
    let open: () -> Void
    let onVisibilityChange: (Bool) -> Void
    @ObservedObject private var preferences: LyssnaPreferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LyssnaPreferences.pauseCoverArtKey) private var pauseCoverArt = false

    init(session: LyssnaSession, compact: Bool, open: @escaping () -> Void, onVisibilityChange: @escaping (Bool) -> Void) {
        self.session = session
        self.compact = compact
        self.open = open
        self.onVisibilityChange = onVisibilityChange
        _preferences = ObservedObject(wrappedValue: session.preferences)
    }

    static func replacesCard(_ session: LyssnaSession, settings: LyssnaSettings) -> Bool {
        guard !settings.hideNowPlayingLyrics, session.playback.song != nil, session.document?.instrumental != true else { return false }
        return !settings.hideEmptyNowPlayingLyrics || session.state == .loading || session.document?.lines.isEmpty == false
    }

    var body: some View {
        let settings = preferences.values
        let request = session.request
        let replacing = compact || Self.replacesCard(session, settings: settings)
        let loading = compact || !settings.hideNowPlayingLyrics ? request : nil
        let displayed = replacing ? session.displayedLyrics(settings) : nil
        let lyrics = displayed?.document
        let lyricSettings = settings.applyingLyricFont(displayed?.font ?? settings.effectiveLyricFont)
        let offset = session.offset + (lyrics?.offset ?? 0)
        let reviewing = session.reviewingLyrics(settings)
        let rainbow = settings.effects.contains(.rainbow) && !reviewing
        let useArtwork = replacing && !compact && settings.nowPlayingAmbience && !reduceTransparency && request.song != nil
        let useMotion = useArtwork && !settings.reduceLyricMotion && !reduceMotion && !pauseCoverArt
        let canvas = useMotion && settings.showCanvas ? request.song?.canvas : nil
        let useAppleArtwork = useMotion && settings.appleArtworkPlacement != .off && canvas == nil
        let motionRequest = useAppleArtwork && scenePhase == .active ? request.song : nil
        Group {
            if !replacing {
                Color.clear.accessibilityHidden(true)
            } else if session.playback.narrating {
                DJInterlude(playing: session.playback.playing, compact: compact)
            } else if compact {
                if let lyrics, lyrics.timing != .text, !lyrics.instrumental {
                    LyricPlaybackTimeline(playing: session.playback.playing, framesPerSecond: settings.animationFrameRate,
                                          animatesWhilePaused: rainbow) { frame in
                        SpotifyCaption(lyrics: lyrics, time: session.playback.time(at: frame) - offset,
                                       frame: frame, settings: lyricSettings)
                            .modifier(LyricRainbow(frame: rainbow ? frame : nil))
                    }
                }
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text("Lyrics")
                            .font(settings.effectiveInterfaceFont.styled(.headline, size: 17, weight: .bold))
                        Spacer()
                        Button(action: open) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Open Lyssna Lyrics")
                    }
                    .padding(.leading, 3)
                    if let lyrics {
                        LyricPlaybackTimeline(playing: session.playback.playing, framesPerSecond: settings.animationFrameRate,
                                              animatesWhilePaused: rainbow) { frame in
                            LyricReader(document: lyrics, time: session.playback.time(at: frame) - offset, settings: lyricSettings,
                                        frame: frame, reviewing: reviewing, showsEndCredits: true,
                                        inCard: true, seek: { _ = session.playback.seek($0 + offset) })
                        }
                    } else {
                        VStack {
                            if session.state == .loading {
                                ProgressView().accessibilityLabel("Loading lyrics")
                            } else if settings.showUnavailableLyrics {
                                Text("Lyrics unavailable")
                                    .font(settings.effectiveInterfaceFont.styled(.subheadline, size: 15))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
                .background {
                    if useArtwork {
                        let clip = canvas ?? (useAppleArtwork ? session.motionCover ?? request.song?.motionCover : nil)
                        StageBackdrop(song: request.song,
                                      background: useMotion && session.playback.playing ? .animated : .staticArt,
                                      videoOverride: clip, brightness: settings.backgroundBrightness,
                                      extraBlur: clip == nil ? settings.backgroundBlur : max(0.6, settings.backgroundBlur),
                                      playingVideo: session.playback.playing,
                                      canvasFrame: session.heldCanvasFrame(for: request.song))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .glassSurface(true, radius: 18, tint: .black.opacity(0.22))
            }
        }
        .id(request.song?.uri)
        .onChange(of: replacing, initial: true) { _, visible in onVisibilityChange(visible) }
        .environment(\.lyssnaMotionDisabled, settings.reduceLyricMotion)
        .modifier(LyssnaVisiblePlay(session: session, enabled: replacing && settings.reportLyssnaActivity))
        .task(id: loading) {
            if let loading { await session.load(loading) }
        }
        .task(id: motionRequest) {
            if let motionRequest { await session.loadMotionCover(for: motionRequest) }
        }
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
            let font = settings.effectiveLyricFont.styled(.headline, size: 18, weight: .bold)
            VStack(alignment: .leading, spacing: 2) {
                neighbor(lines.indices.contains(index - 1) ? lines[index - 1] : nil)
                if words.isEmpty {
                    Text(verbatim: line.text)
                        .font(font)
                        .lineLimit(1)
                } else {
                    TimedLine(words: words, time: .init(position: time, frame: frame), font: font,
                              em: 18, accent: LyssnaColor.mint, alignment: .leading, highlight: marker,
                              style: LyricAnimatorStyle(values: settings.activeMotion, simple: settings.simpleLyrics),
                              estimated: lyrics.estimated,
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
        Text(verbatim: line?.text ?? " ")
            .font(settings.effectiveLyricFont.styled(.caption, size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.32))
            .lineLimit(1)
            .accessibilityHidden(true)
    }
}
