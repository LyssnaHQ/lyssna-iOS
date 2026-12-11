import AVKit
import SwiftUI

struct CoverArt: View {
    var song: Song?
    var radius: CGFloat = 22
    var motion: URL?
    var playing = false
    var fadeChanges = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.lyssnaReduceMotion) private var reduceMotion

    private enum ArtworkIdentity: Hashable {
        case embedded(ObjectIdentifier), remote(URL), placeholder(String?)
    }

    var body: some View {
        let embedded = LocalArtwork.shared.image(for: song)
        let identity = embedded.map { ArtworkIdentity.embedded(ObjectIdentifier($0)) }
            ?? song?.artwork.map(ArtworkIdentity.remote) ?? .placeholder(song?.uri)
        let animation: Animation? = fadeChanges && !reduceMotion && scenePhase == .active ? .easeOut(duration: 0.25) : nil
        ZStack {
            Group {
                if let embedded {
                    Image(uiImage: embedded).resizable().scaledToFill()
                } else if let url = song?.artwork {
                    AsyncImage(url: url, transaction: Transaction(animation: animation)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill().transition(animation == nil ? .identity : .opacity)
                        } else {
                            placeholder.transition(animation == nil ? .identity : .opacity)
                        }
                    }
                } else {
                    placeholder
                }
            }
            .id(identity)
            .transition(animation == nil ? .identity : .opacity)
        }
        .animation(animation, value: identity)
        .aspectRatio(1, contentMode: .fit)
        .overlay {
            if let motion { ArtworkLoop(url: motion, playing: playing && scenePhase == .active) }
        }
        .clipShape(.rect(cornerRadius: radius))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        GeometryReader { proxy in
            let size = proxy.size.width
            ZStack {
                LinearGradient(colors: [artColor.opacity(0.88), LyssnaColor.ink], startPoint: .topLeading, endPoint: .bottomTrailing)
                ForEach(0..<7) { index in
                    Ellipse()
                        .strokeBorder(LyssnaColor.mint.opacity(0.44 - Double(index) * 0.04), lineWidth: 1)
                        .frame(width: size * 0.86, height: size * 0.44)
                        .rotationEffect(.degrees(Double(index) * 22 - 40))
                }
                Circle().fill(LyssnaColor.mint).frame(width: max(4, size * 0.035))
            }
        }
    }

    private var artColor: Color { StageBackdrop.color(for: song) }
}

struct StageBackdrop: View {
    var song: Song?
    var background: StageBackground
    var motionCover: URL?
    var videoOverride: URL?
    var brightness = 1.0
    var extraBlur = 0.0
    var videoInArtworkLane = false
    var playingVideo = true
    var canvasFrame: TimeInterval?
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LyssnaPreferences.pauseCoverArtKey) private var pauseCoverArt = false
    private var localArtwork: UIImage? { LocalArtwork.shared.image(for: song) }
    private var hasArtwork: Bool { song?.artwork != nil || localArtwork != nil }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LyssnaColor.ink
                if background != .none && !reduceTransparency {
                    wash.brightness(brightness - 1)
                    if !videoInArtworkLane && (videoOverride != nil || background == .canvas || background == .motionCover) {
                        let clip = videoOverride ?? (background == .canvas ? song?.canvas : motionCover ?? song?.motionCover)
                        image(blur: 32, size: proxy.size)
                        if let clip, !reduceMotion, scenePhase == .active {
                            ArtworkLoop(url: clip, playing: playingVideo, heldFrame: clip == song?.canvas ? canvasFrame : nil)
                                .blur(radius: extraBlur * 45)
                                .brightness(brightness - 1)
                        }
                    } else if background != .color {
                        if background == .animated && !reduceMotion && !pauseCoverArt, hasArtwork {
                            TimelineView(.animation(minimumInterval: 1 / 15, paused: scenePhase != .active)) { frame in
                                let phase = frame.date.timeIntervalSinceReferenceDate * 0.13
                                image(blur: 53, size: proxy.size, drift: phase)
                            }
                        } else {
                            image(blur: background == .cover || background == .artist ? 0 : 52, size: proxy.size)
                        }
                    }

                    if background == .animated && !reduceMotion && !hasArtwork {
                        TimelineView(.animation(minimumInterval: 0.05, paused: scenePhase != .active)) { frame in
                            let phase = frame.date.timeIntervalSinceReferenceDate * 0.16
                            RadialGradient(colors: [Self.color(for: song).opacity(0.43 * min(brightness, 1.4)), .clear],
                                           center: UnitPoint(x: 0.5 + sin(phase) * 0.37, y: 0.38 + cos(phase) * 0.22),
                                           startRadius: 0, endRadius: max(proxy.size.width, proxy.size.height) * 0.66)
                                .blendMode(.plusLighter)
                        }
                    }
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.38), location: 0),
                        .init(color: .black.opacity(0.24), location: 0.40),
                        .init(color: .black.opacity(0.78), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var wash: some View {
        RadialGradient(colors: [Self.color(for: song).opacity(0.72), LyssnaColor.panel], center: .topTrailing,
                       startRadius: 14, endRadius: 650)
    }

    @ViewBuilder private func image(blur: CGFloat, size: CGSize, drift: Double? = nil) -> some View {
        let portrait = background == .artist ? song?.artistArtwork : nil
        if portrait == nil, let localArtwork {
            backdropImage(Image(uiImage: localArtwork), blur: blur, size: size, drift: drift)
        } else if let art = portrait ?? song?.artwork {
            AsyncImage(url: art) { phase in
                if let image = phase.image {
                    backdropImage(image, blur: blur, size: size, drift: drift)
                }
            }
        }
    }

    private func backdropImage(_ image: Image, blur: CGFloat, size: CGSize, drift: Double?) -> some View {
        image.resizable().scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
            .scaleEffect(drift == nil ? 1 : 1.43)
            .rotationEffect(.degrees(drift.map { sin($0) * 9 } ?? 0))
            .offset(x: drift.map { cos($0) * size.width * 0.055 } ?? 0,
                    y: drift.map { sin($0 * 0.81) * size.height * 0.047 } ?? 0)
            .blur(radius: blur + extraBlur * 45)
            .brightness(brightness - 1)
            .opacity(blur == 0 ? 0.58 : 0.74)
    }

    static func color(for song: Song?) -> Color {
        guard let song else { return Color(red: 0.10, green: 0.30, blue: 0.27) }
        if let tint = ArtworkColors.shared.color(for: song) { return tint }
        if song.uri == "preview:afterlight" { return Color(red: 0.10, green: 0.35, blue: 0.33) }
        if song.uri == "preview:shore" { return Color(red: 0.22, green: 0.18, blue: 0.38) }
        let hash = song.uri.utf8.reduce(0) { ($0 * 31 + Int($1)) % 257 }
        return Color(hue: Double(hash) / 257, saturation: 0.66, brightness: 0.38)
    }
}

struct StageVideoArtwork: View {
    let url: URL
    let song: Song?
    let playing: Bool
    let edge: Edge.Set
    var heldFrame: TimeInterval?

    var body: some View {
        GeometryReader { geometry in
            let towardLyrics = edge == .leading ? UnitPoint.trailing : UnitPoint.leading
            let outside = edge == .leading ? UnitPoint.leading : UnitPoint.trailing
            ZStack {
                CoverArt(song: song, radius: 0)
                    .frame(width: max(geometry.size.width, geometry.size.height))
                ArtworkLoop(url: url, playing: playing, heldFrame: heldFrame)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.40),
                    .init(color: .black.opacity(0.77), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .mask {
                LinearGradient(stops: [
                    .init(color: .black, location: 0.74),
                    .init(color: .clear, location: 1)
                ], startPoint: outside, endPoint: towardLyrics)
            }
        }
        .ignoresSafeArea(edges: [.top, .bottom, edge])
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct LyricPulse: View {
    let playback: Playback
    let lines: [LyricLine]
    let offset: TimeInterval
    let opacity: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !playback.playing)) { _ in
            let time = playback.elapsed - offset
            let line = lines.last { !$0.backing && $0.contains(time) }
            let word = line?.words.last { $0.start <= time && $0.end > time }
            let age = time - (word?.start ?? line?.start ?? time)
            let emphasis = line == nil ? 0 : exp(-max(0, age) * (word == nil ? 3.0 : 6.0))
            let tint = LyssnaColor.singer(line?.singer ?? .lead)
            Canvas { context, size in
                let count = min(72, max(16, Int(size.width / 15)))
                let width = size.width / CGFloat(count)
                for bar in 0..<count {
                    let phase = Double(bar) * 0.45 + time * 2.7
                    let shape = sin(Double(bar) / Double(count - 1) * .pi)
                    let height = size.height * (0.035 + shape * emphasis * (0.28 + 0.23 * sin(phase)))
                    let rect = CGRect(x: Double(bar) * width + width * 0.21, y: size.height - height,
                                      width: width * 0.58, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: width / 4), with: .color(tint.opacity(opacity * 0.52)))
                }
            }
            .frame(height: 144)
        }
    }
}

struct ArtworkLoop: View {
    let url: URL
    var playing = true
    var followsArtworkPreference = true
    var heldFrame: TimeInterval?
    var onTime: ((TimeInterval) -> Void)?
    @Environment(\.scenePhase) private var phase
    @AppStorage(LyssnaPreferences.pauseCoverArtKey) private var pauseCoverArt = false
    @State private var visible = true

    var body: some View {
        if followsArtworkPreference && pauseCoverArt {
            Color.clear
        } else {
            ArtworkPlayerSurface(url: url, playing: playing && visible && phase == .active,
                                 heldFrame: heldFrame, onTime: onTime)
                .modifier(OffscreenAnimationVisibility(visible: $visible))
        }
    }
}

struct CanvasFramePicker: View {
    let url: URL
    @Binding var heldFrame: TimeInterval?
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @State private var frameLimit: TimeInterval?
    @State private var playhead: TimeInterval = 0

    var body: some View {
        DisclosureGroup("Canvas frame") {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkLoop(url: url, playing: !reduceMotion, followsArtworkPreference: false,
                            heldFrame: heldFrame, onTime: { playhead = $0 })
                    .frame(height: 152)
                    .frame(maxWidth: .infinity)
                    .background(LyssnaColor.ink)
                    .clipShape(.rect(cornerRadius: LyssnaSurface.corner))
                    .accessibilityHidden(true)
                if let frameLimit {
                    if frameLimit > 0 {
                        LyssnaRange(title: "Canvas frame", value: Binding(
                            get: { min(frameLimit, heldFrame ?? playhead) },
                            set: { heldFrame = $0 }
                        ), range: 0...frameLimit, step: 0.01, unit: "s") {
                            "\($0.formatted(.number.precision(.fractionLength(2)))) s"
                        }
                        if heldFrame != nil {
                            Button("Resume Canvas", systemImage: "play") { heldFrame = nil }
                                .buttonStyle(.borderless)
                        }
                    } else {
                        Text("Canvas frame unavailable").foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Loading Canvas")
                }
            }
            .padding(.top, 8)
            .task(id: url) {
                guard frameLimit == nil else { return }
                let duration = try? await AVURLAsset(url: url).load(.duration).seconds
                guard !Task.isCancelled else { return }
                frameLimit = duration.flatMap { $0.isFinite && $0 > 0 ? max(0, ceil($0 * 100) - 1) / 100 : nil } ?? 0
            }
        }
    }
}

private struct ArtworkPlayerSurface: UIViewRepresentable {
    let url: URL
    let playing: Bool
    let heldFrame: TimeInterval?
    let onTime: ((TimeInterval) -> Void)?

    func makeUIView(context: Context) -> ArtworkPlayerView {
        let view = ArtworkPlayerView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ uiView: ArtworkPlayerView, context: Context) {
        uiView.setURL(url)
        uiView.setHeldFrame(heldFrame)
        uiView.observeTime(onTime)
        uiView.setPlaying(playing)
    }

    static func dismantleUIView(_ uiView: ArtworkPlayerView, coordinator: ()) { uiView.stop() }
}

@objc(LyssnaArtworkPlayerView)
final class ArtworkPlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var current: URL?
    private var looper: AVPlayerLooper?
    private var readiness: NSKeyValueObservation?
    private var playbackRequested = false
    private var heldFrame: TimeInterval?
    private var currentItemObservation: NSKeyValueObservation?
    private var frameReadiness: NSKeyValueObservation?
    private var timeObservation: Any?
    private var timeChanged: ((TimeInterval) -> Void)?

    @objc(setArtworkURL:)
    func setURL(_ url: URL) {
        guard current != url, url.scheme?.lowercased() == "https" else { return }
        stop()
        current = url
        let player = AVQueuePlayer()
        player.isMuted = true
        let clip = AVPlayerItem(url: url)
        looper = AVPlayerLooper(player: player, templateItem: clip)
        isUserInteractionEnabled = false
        isOpaque = false
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.player = player
        // Until the first frame arrives, the still artwork underneath stays visible.
        readiness = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.playerLayer.opacity = self.playerLayer.isReadyForDisplay ? 1 : 0
            }
        }
    }

    @objc
    func setPlaying(_ playing: Bool) {
        playbackRequested = playing
        updatePlayback()
    }

    func setHeldFrame(_ seconds: TimeInterval?) {
        guard heldFrame != seconds else { return }
        heldFrame = seconds
        updatePlayback()
        guard let player = playerLayer.player, seconds != nil else {
            currentItemObservation = nil
            frameReadiness = nil
            playerLayer.player?.currentItem?.cancelPendingSeeks()
            return
        }
        if currentItemObservation == nil {
            currentItemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.watchHeldItem() }
            }
        }
        watchHeldItem()
    }

    private func watchHeldItem() {
        frameReadiness = nil
        guard heldFrame != nil, let item = playerLayer.player?.currentItem else { return }
        if item.status == .readyToPlay {
            seekToHeldFrame()
        } else {
            frameReadiness = item.observe(\.status, options: [.new, .initial]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.seekToHeldFrame() }
            }
        }
    }

    private func seekToHeldFrame() {
        guard let heldFrame, let player = playerLayer.player,
              let item = player.currentItem, item.status == .readyToPlay else { return }
        let duration = item.duration.seconds
        let target = duration.isFinite ? min(heldFrame, max(0, duration - 0.01)) : heldFrame
        item.cancelPendingSeeks()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func observeTime(_ change: ((TimeInterval) -> Void)?) {
        timeChanged = change
        guard let player = playerLayer.player else { return }
        if change == nil, let timeObservation {
            player.removeTimeObserver(timeObservation)
            self.timeObservation = nil
        } else if change != nil, timeObservation == nil {
            timeObservation = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                                                              queue: .main) { [weak self] time in
                if time.seconds.isFinite { self?.timeChanged?(time.seconds) }
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlayback()
    }

    private func updatePlayback() {
        guard let player = playerLayer.player else { return }
        let playing = playbackRequested && window != nil && heldFrame == nil
        if playing && player.timeControlStatus == .paused { player.play() }
        else if !playing && player.timeControlStatus != .paused { player.pause() }
    }

    @objc
    func stop() {
        observeTime(nil)
        heldFrame = nil
        currentItemObservation = nil
        frameReadiness = nil
        playbackRequested = false
        readiness = nil
        playerLayer.opacity = 0
        playerLayer.player?.pause()
        looper?.disableLooping()
        (playerLayer.player as? AVQueuePlayer)?.removeAllItems()
        playerLayer.player = nil
        looper = nil
        current = nil
    }
}
