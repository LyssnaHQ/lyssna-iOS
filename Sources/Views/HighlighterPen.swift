import SwiftUI

/// Follow a measured path at the desktop marker's easing rate.
final class HighlighterPen: @unchecked Sendable {
    private let lock = NSLock()
    private var position: CGFloat = 0
    private var lastFrame: TimeInterval?
    private var lastLength = CGFloat.zero

    func advance(to target: CGFloat, length: CGFloat, em: CGFloat, frame: TimeInterval?) -> CGFloat {
        lock.withLock {
            defer {
                lastLength = length
                lastFrame = frame
            }
            guard let frame, let lastFrame, frame >= lastFrame, lastLength == length,
                  target >= position - 1, target - position <= em * 9 else {
                position = target
                return target
            }
            let elapsed = min(0.1, frame - lastFrame)
            position += (target - position) * (1 - exp(-elapsed / 0.018))
            if abs(position - target) < 0.3 { position = target }
            return position
        }
    }
}

enum HighlighterBand {
    static func path(in rect: CGRect, em: CGFloat, rtl: Bool) -> Path {
        let slant = tan(8 * CGFloat.pi / 180) * (rtl ? 1 : -1)
        let skew = CGAffineTransform(a: 1, b: 0, c: slant, d: 1, tx: -slant * rect.midY, ty: 0)
        let radius = min(em * 0.14, rect.height / 2, rect.width / 2)
        return Path(roundedRect: rect, cornerRadius: radius).applying(skew)
    }
}
