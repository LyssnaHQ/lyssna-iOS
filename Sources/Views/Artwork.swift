import AVKit
import SwiftUI

struct CoverArt: View {
    var song: Song?
    var radius: CGFloat = 22

    var body: some View {
        Group {
            if let url = song?.artwork {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                    else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .aspectRatio(1, contentMode: .fit)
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
    var gravity: Bool
    var focus: CGPoint
    var brightness = 1.0
    var extraBlur = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LyssnaColor.ink
                if background != .none && !reduceTransparency {
                    wash.brightness(brightness - 1)
                    if background == .canvas || background == .motionCover {
                        let clip = background == .canvas ? song?.canvas : motionCover ?? song?.motionCover
                        if let clip, !reduceMotion, scenePhase == .active {
                            ArtworkLoop(url: clip)
                                .blur(radius: extraBlur * 45)
                                .brightness(brightness - 1)
                        } else {
                            image(blur: 32, size: proxy.size)
                        }
                    } else if background != .color {
                        image(blur: background == .cover ? 0 : 52, size: proxy.size)
                    }

                    if background == .animated && !reduceMotion {
                        TimelineView(.animation(minimumInterval: 0.05, paused: scenePhase != .active)) { frame in
                            let phase = frame.date.timeIntervalSinceReferenceDate * 0.16
                            RadialGradient(colors: [Self.color(for: song).opacity(0.63 * min(brightness, 1.4)), .clear],
                                           center: UnitPoint(x: 0.5 + sin(phase) * 0.37, y: 0.38 + cos(phase) * 0.22),
                                           startRadius: 0, endRadius: max(proxy.size.width, proxy.size.height) * 0.66)
                                .blendMode(.plusLighter)
                        }
                    }
                    LinearGradient(colors: [.black.opacity(0.24), LyssnaColor.ink.opacity(0.54), LyssnaColor.ink.opacity(0.95)],
                                   startPoint: .top, endPoint: .bottom)
                }
                if gravity && !reduceMotion {
                    GravityField(focus: focus)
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
        RadialGradient(colors: [Self.color(for: song), LyssnaColor.ink], center: .topTrailing,
                       startRadius: 14, endRadius: 490)
    }

    @ViewBuilder private func image(blur: CGFloat, size: CGSize) -> some View {
        if let art = song?.artwork {
            AsyncImage(url: art) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .blur(radius: blur + extraBlur * 45)
                        .brightness(brightness - 1)
                        .opacity(blur == 0 ? 0.58 : 0.74)
                }
            }
        }
    }

    static func color(for song: Song?) -> Color {
        guard let song else { return Color(red: 0.10, green: 0.30, blue: 0.27) }
        if song.uri == "preview:afterlight" { return Color(red: 0.10, green: 0.35, blue: 0.33) }
        if song.uri == "preview:shore" { return Color(red: 0.22, green: 0.18, blue: 0.38) }
        let hash = song.uri.utf8.reduce(0) { ($0 * 31 + Int($1)) % 257 }
        return Color(hue: Double(hash) / 257, saturation: 0.66, brightness: 0.38)
    }
}

private struct GravityField: View {
    var focus: CGPoint
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: scenePhase != .active)) { frame in
            let time = frame.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                for index in 0..<44 {
                    let seed = Double(index)
                    let x = (seed * 0.618).truncatingRemainder(dividingBy: 1)
                    let y = (seed * 0.351).truncatingRemainder(dividingBy: 1)
                    let flow = sin(time * (0.13 + seed * 0.002) + seed) * 0.075
                    let attract = 0.16 + abs(flow)
                    let point = CGPoint(x: (x + (focus.x - x) * attract + flow) * size.width,
                                        y: (y + (focus.y - y) * attract - flow) * size.height)
                    let radius = 1.1 + (seed * 0.23).truncatingRemainder(dividingBy: 2.5)
                    let rect = CGRect(x: point.x, y: point.y, width: radius, height: radius)
                    context.fill(Path(ellipseIn: rect), with: .color(LyssnaColor.mint.opacity(0.22 + abs(flow))))
                }
            }
        }
    }
}

struct LyricPulse: View {
    let playback: Playback
    let lines: [LyricLine]
    let offset: TimeInterval
    let opacity: Double
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: scenePhase != .active || !playback.playing)) { _ in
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

private struct ArtworkLoop: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> LoopView {
        let view = LoopView()
        view.setURL(url)
        return view
    }

    func updateUIView(_ uiView: LoopView, context: Context) { uiView.setURL(url) }

    static func dismantleUIView(_ uiView: LoopView, coordinator: ()) { uiView.stop() }

    final class LoopView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var current: URL?
        private var looper: AVPlayerLooper?

        func setURL(_ url: URL) {
            guard current != url, url.scheme?.lowercased() == "https" else { return }
            stop()
            current = url
            let player = AVQueuePlayer()
            player.isMuted = true
            let clip = AVPlayerItem(url: url)
            looper = AVPlayerLooper(player: player, templateItem: clip)
            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.player = player
            player.play()
        }

        func stop() {
            playerLayer.player?.pause()
            looper?.disableLooping()
            (playerLayer.player as? AVQueuePlayer)?.removeAllItems()
            playerLayer.player = nil
            looper = nil
            current = nil
        }
    }
}
