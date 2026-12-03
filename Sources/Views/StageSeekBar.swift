import SwiftUI

struct StageSeekBar: View {
    let value: TimeInterval
    let duration: TimeInterval
    let enabled: Bool
    var label = "Playback position"
    var valueDescription: String?
    var adjustment: TimeInterval = 5
    var color: Color = .white
    var scrub: (TimeInterval) -> Void
    var commit: (TimeInterval) -> Void
    var cancel: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { bounds in
            let progress = bounded(value) / duration
            let width = bounds.size.width
            let rtl = layoutDirection == .rightToLeft
            let position = width * (rtl ? 1 - progress : progress)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.19)).frame(height: 3)
                Capsule().fill(color.opacity(enabled ? 0.9 : 0.52)).frame(width: width * progress, height: 3)
                if enabled {
                    Circle().fill(.white)
                        .frame(width: dragging ? 10 : 7, height: dragging ? 10 : 7)
                        .position(x: position, y: bounds.size.height / 2)
                }
            }
            .frame(height: bounds.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, dragging, _ in dragging = true }
                    .onChanged { scrub(seconds(at: $0.location.x, width: width)) }
                    .onEnded { commit(seconds(at: $0.location.x, width: width)) },
                including: enabled ? .all : .none
            )
        }
        .frame(height: 35)
        .onChange(of: dragging) { _, active in
            if !active { cancel() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueDescription ?? clockText(value))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: commit(bounded(value + adjustment))
            case .decrement: commit(bounded(value - adjustment))
            @unknown default: break
            }
        }
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> TimeInterval {
        guard width > 0 else { return value }
        let fraction = x / width
        return bounded(duration * (layoutDirection == .rightToLeft ? 1 - fraction : fraction))
    }

    private func bounded(_ time: TimeInterval) -> TimeInterval {
        min(duration, max(0, time))
    }
}
