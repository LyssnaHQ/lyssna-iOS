import SwiftUI
import UIKit

/// Remembers the primary scroll view in a Settings page on iOS 17 and later.
struct SettingsScrollPosition: UIViewRepresentable {
    let page: String

    func makeUIView(context: Context) -> Marker { Marker(page: page) }
    func updateUIView(_ view: Marker, context: Context) { view.requestAttachment() }
    static func dismantleUIView(_ view: Marker, coordinator: ()) { view.detach() }

    final class Marker: UIView {
        private let page: String
        private weak var scroll: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private var sizeObservation: NSKeyValueObservation?
        private var attachmentPending = false
        private var restoreOffset: CGFloat?
        private var pendingOffset: Double?
        private var saveWork: DispatchWorkItem?

        init(page: String) {
            self.page = page
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() }
            else { requestAttachment() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            requestAttachment()
        }

        func requestAttachment() {
            guard scroll == nil, !attachmentPending, window != nil, bounds.width > 0, bounds.height > 0 else { return }
            attachmentPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                attachmentPending = false
                guard scroll == nil, let target = primaryScrollView() else { return }
                attach(to: target)
            }
        }

        private func primaryScrollView() -> UIScrollView? {
            guard let window else { return nil }
            let region = convert(bounds, to: window)
            let minimumArea = region.width * region.height * 0.52
            guard minimumArea > 0 else { return nil }
            var ancestor = superview
            while let parent = ancestor, parent !== window {
                var candidates = [(view: UIScrollView, area: CGFloat)]()
                var descendants = [parent]
                while let view = descendants.popLast() {
                    guard !view.isHidden, view.alpha > 0.01 else { continue }
                    if let candidate = view as? UIScrollView, candidate.isScrollEnabled {
                        let visible = candidate.convert(candidate.bounds, to: window).intersection(region)
                        if !visible.isNull, visible.width * visible.height >= minimumArea {
                            candidates.append((candidate, visible.width * visible.height))
                        }
                    }
                    descendants.append(contentsOf: view.subviews)
                }
                if let match = candidates.max(by: { $0.area < $1.area }) { return match.view }
                ancestor = parent.superview
            }
            return nil
        }

        private func attach(to view: UIScrollView) {
            scroll = view
            let saved = UserDefaults.standard.dictionary(forKey: LyssnaPreferences.settingsScrollKey)?[page] as? Double
            if let saved, saved.isFinite, saved > 0 { restoreOffset = CGFloat(saved) }
            offsetObservation = view.observe(\.contentOffset) { [weak self] _, _ in
                DispatchQueue.main.async { self?.offsetChanged() }
            }
            sizeObservation = view.observe(\.contentSize) { [weak self] _, _ in
                DispatchQueue.main.async { self?.restorePosition() }
            }
            restorePosition()
        }

        private func restorePosition() {
            guard let scroll, let restoreOffset, scroll.bounds.height > 0,
                  !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else { return }
            let insets = scroll.adjustedContentInset
            let limit = max(0, scroll.contentSize.height + insets.top + insets.bottom - scroll.bounds.height)
            if limit >= restoreOffset { self.restoreOffset = nil }
            let target = min(limit, restoreOffset) - insets.top
            if abs(scroll.contentOffset.y - target) > 0.5 {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            }
        }

        private func offsetChanged() {
            guard let scroll, scroll.window === window, window != nil else { return }
            if restoreOffset != nil {
                guard scroll.isTracking || scroll.isDragging || scroll.isDecelerating else { return }
                restoreOffset = nil
            }
            let insets = scroll.adjustedContentInset
            let limit = max(0, scroll.contentSize.height + insets.top + insets.bottom - scroll.bounds.height)
            pendingOffset = Double(min(limit, max(0, scroll.contentOffset.y + insets.top))).rounded()
            saveWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.save() }
            saveWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        private func save() {
            guard let pendingOffset else { return }
            self.pendingOffset = nil
            guard pendingOffset.isFinite, LyssnaPreferences.shared.values.rememberSettingsPage else { return }
            let defaults = UserDefaults.standard
            var positions = defaults.dictionary(forKey: LyssnaPreferences.settingsScrollKey) ?? [:]
            positions[page] = pendingOffset > 0 ? pendingOffset : nil
            defaults.set(positions, forKey: LyssnaPreferences.settingsScrollKey)
        }

        func detach() {
            saveWork?.cancel()
            saveWork = nil
            save()
            restoreOffset = nil
            offsetObservation = nil
            sizeObservation = nil
            scroll = nil
        }
    }
}
