import SwiftUI

struct LoadingLyrics: View {
    var compact = false
    var fontSize = 1.0
    @Environment(\.lyssnaInterfaceFont) private var font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var lineSize = 36.0

    private static let widths = [0.71, 0.56, 0.87, 0.48, 0.76, 0.63, 0.90, 0.52, 0.69, 0.81, 0.59, 0.74]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion || scenePhase != .active)) { frame in
            let time = reduceMotion ? 0 : frame.date.timeIntervalSinceReferenceDate
            if compact {
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(.white.opacity(0.12)).frame(width: 150, height: 11)
                    status(time: time)
                }
            } else {
                Canvas { context, size in
                    let em = lineSize * fontSize
                    let height = em * 0.68
                    let stride = em * 1.12
                    let base = size.height * (size.width < 435 ? 0.12 : 0.23)
                    for (index, width) in Self.widths.enumerated() {
                        let y = base + Double(index) * stride
                        if y + height > size.height - 24 { break }
                        let rect = CGRect(x: 4, y: y, width: (size.width - 8) * width, height: height)
                        let line = Path(roundedRect: rect, cornerRadius: em * 0.16)
                        let fade = 1 - max(0, min(0.65, (y / max(1, size.height) - 0.64) * 2.5))
                        context.fill(line, with: .color(.white.opacity(0.10 * fade)))
                        if !reduceMotion {
                            let lead = ((time - Double(index) * 0.06).truncatingRemainder(dividingBy: 1.6)) / 1.6
                            let x = rect.minX + rect.width * (lead * 1.6 - 0.3)
                            let glow = Gradient(colors: [.clear, .white.opacity(0.12 * fade), .clear])
                            context.fill(line, with: .linearGradient(glow,
                                startPoint: CGPoint(x: x - rect.width * 0.25, y: y),
                                endPoint: CGPoint(x: x + rect.width * 0.25, y: y)))
                        }
                    }
                }
                .overlay(alignment: .bottomLeading) { status(time: time).padding(.leading, 4).padding(.bottom, 12) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading lyrics")
    }

    private func status(time: TimeInterval) -> some View {
        HStack(spacing: 4) {
            Text("Loading lyrics")
                .font(font.styled(.footnote, size: 13, weight: .semibold))
            HStack(spacing: 3) {
                ForEach(0..<3) { index in
                    let phase = (time - Double(index) * 0.16) * .pi * 2 / 1.2
                    Circle()
                        .opacity(reduceMotion ? 0.65 : 0.24 + 0.76 * pow(max(0, sin(phase)), 2))
                        .frame(width: 4, height: 4)
                }
            }
            .accessibilityHidden(true)
        }
        .foregroundStyle(.white.opacity(0.72))
    }
}
