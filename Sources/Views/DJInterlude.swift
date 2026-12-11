import SwiftUI

struct DJInterlude: View {
    let playing: Bool
    var compact = false
    @Environment(\.lyssnaReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: compact ? 5 : 14) {
            if !compact { artwork }
            Text(playing ? "DJ is speaking…" : "DJ paused")
                .font(compact ? .callout.weight(.semibold) : .title2.weight(.bold))
            if !compact {
                Text("Lyrics return when the next song starts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity)
        .accessibilityElement(children: .combine)
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 27)
                .fill(.linearGradient(colors: [Color(red: 0.08, green: 0.38, blue: 0.79),
                                               Color(red: 0.02, green: 0.13, blue: 0.40)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            TimelineView(.animation(minimumInterval: 1 / 24, paused: !playing || reduceMotion)) { context in
                let time = playing && !reduceMotion ? context.date.timeIntervalSinceReferenceDate : 0
                HStack(spacing: 5) {
                    ForEach(0..<7) { index in
                        let phase = time * Double(4 + index % 3) + Double(index) * 0.85
                        let pulse = playing && !reduceMotion ? 0.32 + 0.68 * abs(sin(phase)) : 0.75
                        Capsule()
                            .fill(index == 3 ? .white : LyssnaColor.mint)
                            .frame(width: 5, height: (22 + Double(3 - abs(3 - index)) * 13) * pulse)
                    }
                }
            }
        }
        .frame(width: 124, height: 124)
        .accessibilityHidden(true)
    }
}
