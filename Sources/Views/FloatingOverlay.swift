import SwiftUI

@MainActor final class LyssnaFloatingOverlay: NSObject, UIGestureRecognizerDelegate {
    private static let visible = NSMapTable<UIWindow, LyssnaFloatingOverlay>.weakToStrongObjects()
    private weak var window: UIWindow?
    private var host: UIHostingController<FloatingContent>?
    private var leading: NSLayoutConstraint?
    private var top: NSLayoutConstraint?
    private var position: CGPoint?

    static func show(in window: UIWindow, session: LyssnaSession, onOpen: @escaping () -> Void) {
        visible.object(forKey: window)?.close()
        guard let parent = window.rootViewController, let root = parent.viewIfLoaded else { return }
        let overlay = LyssnaFloatingOverlay()
        overlay.window = window
        overlay.attach(to: parent, root: root, session: session, onOpen: onOpen)
        visible.setObject(overlay, forKey: window)
    }

    private func attach(to parent: UIViewController, root: UIView, session: LyssnaSession,
                        onOpen: @escaping () -> Void) {
        let content = FloatingContent(session: session, preferences: session.preferences, reopen: { [weak self] in
            self?.close()
            onOpen()
        }, close: { [weak self] in self?.close() })
        let host = UIHostingController(rootView: content)
        self.host = host
        host.overrideUserInterfaceStyle = .dark
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        parent.addChild(host)
        root.addSubview(host.view)
        host.didMove(toParent: parent)

        let safe = root.safeAreaLayoutGuide
        let leading = host.view.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14)
        let top = host.view.topAnchor.constraint(equalTo: safe.topAnchor, constant: max(16, safe.layoutFrame.height * 0.65))
        top.priority = .defaultHigh
        leading.priority = .defaultHigh
        self.leading = leading
        self.top = top
        let preferredWidth = host.view.widthAnchor.constraint(equalToConstant: 320)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            leading, top, preferredWidth,
            host.view.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -28),
            host.view.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -14),
            host.view.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -14),
            host.view.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 14),
            host.view.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 14)
        ])

        let move = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        move.delegate = self
        move.cancelsTouchesInView = false
        host.view.addGestureRecognizer(move)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let view = host?.view else { return false }
        return gestureRecognizer.location(in: view).y < 34
    }

    @objc private func drag(_ sender: UIPanGestureRecognizer) {
        guard let view = host?.view, let root = view.superview else { return }
        let safe = root.safeAreaLayoutGuide.layoutFrame
        if sender.state == .began {
            position = CGPoint(x: view.frame.minX - safe.minX, y: view.frame.minY - safe.minY)
        }
        guard let position else { return }
        let delta = sender.translation(in: root)
        leading?.constant = min(max(14, position.x + delta.x), max(14, safe.width - view.bounds.width - 14))
        top?.constant = min(max(14, position.y + delta.y), max(14, safe.height - view.bounds.height - 14))
        root.layoutIfNeeded()
        if sender.state == .ended || sender.state == .cancelled { self.position = nil }
    }

    private func close() {
        host?.willMove(toParent: nil)
        host?.view.removeFromSuperview()
        host?.removeFromParent()
        host = nil
        if let window { Self.visible.removeObject(forKey: window) }
    }
}

private struct FloatingContent: View {
    let session: LyssnaSession
    @ObservedObject var preferences: LyssnaPreferences
    var reopen: () -> Void
    var close: () -> Void

    var body: some View {
        LyricPanel(session: session, preferences: preferences, onOpen: reopen) {
            HStack {
                Spacer(minLength: 25)
                Capsule().fill(.white.opacity(0.45)).frame(width: 37, height: 5).accessibilityHidden(true)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 44, height: 36)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityLabel("Close floating lyrics")
            }
        }
        .preferredColorScheme(.dark)
        .environment(\.lyssnaMotionDisabled, preferences.values.reduceLyricMotion)
        .modifier(LyssnaVisiblePlay(session: session, enabled: preferences.values.reportLyssnaActivity))
        .task(id: session.request) { [request = session.request] in
            await session.load(request)
        }
    }
}

struct FloatingPlaybackControls: View {
    let playback: Playback
    @State private var scrub: TimeInterval?
    @State private var liked: Bool?
    @State private var savingLike = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                command(.toggleShuffle, icon: "shuffle", label: "Shuffle",
                        selected: playback.hostOptions?.shuffle == true,
                        enabled: playback.hostOptions?.canShuffle == true)
                command(.previous, icon: "backward.end.fill", label: "Previous track")
                command(.toggle, icon: playback.playing ? "pause.fill" : "play.fill",
                        label: playback.playing ? "Pause" : "Play")
                command(.next, icon: "forward.end.fill", label: "Next track")
                let repeatMode = playback.hostOptions?.repeatMode ?? .off
                command(.cycleRepeat, icon: repeatMode == .track ? "repeat.1" : "repeat",
                        label: repeatMode.title, selected: repeatMode != .off,
                        enabled: playback.hostOptions?.canRepeat == true)
            }
            .frame(maxWidth: .infinity)
            let duration = playback.song?.duration ?? 0
            HStack(spacing: 5) {
                if let liked {
                    LyricControl(icon: liked ? "heart.fill" : "heart",
                                 label: liked ? "Remove from Liked Songs" : "Save to Liked Songs",
                                 selected: liked) { updateLike(!liked) }
                        .disabled(savingLike)
                }
                if duration > 0 {
                    TimelineView(.animation(minimumInterval: 0.2, paused: !playback.playing)) { _ in
                        let elapsed = min(duration, scrub ?? playback.elapsed)
                        HStack(spacing: 6) {
                            Text(clockText(elapsed))
                            StageSeekBar(value: elapsed, duration: duration,
                                         enabled: playback.seekAction != nil && !playback.narrating) {
                                scrub = $0
                            } commit: {
                                failure = playback.seek($0) ? nil : "Spotify couldn’t seek in this track."
                                scrub = nil
                            } cancel: {
                                scrub = nil
                            }
                            Text(clockText(duration))
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
        }
        .task(id: playback.song?.uri) {
            guard let uri = playback.song?.uri else { return }
            let result = await playback.likedTrack(uri)
            if !Task.isCancelled, playback.song?.uri == uri { liked = result }
        }
    }

    private func command(_ action: PlaybackCommand, icon: String, label: String,
                         selected: Bool = false, enabled: Bool = true) -> some View {
        LyricControl(icon: icon, label: label, selected: selected) {
            failure = playback.command(action) ? nil : "Spotify couldn’t complete that playback action."
        }
        .disabled(!enabled || playback.commandAction == nil)
    }

    private func updateLike(_ wanted: Bool) {
        guard !savingLike, let uri = playback.song?.uri else { return }
        savingLike = true
        Task {
            let result = await playback.likedTrack(uri, setting: wanted)
            savingLike = false
            guard playback.song?.uri == uri else { return }
            if let result {
                liked = result
                failure = nil
            }
            else { failure = "Spotify couldn’t update Liked Songs." }
        }
    }
}
