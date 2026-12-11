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
