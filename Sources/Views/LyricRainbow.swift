import SwiftUI

struct LyricRainbow: ViewModifier {
    var frame: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let frame {
            let phase = reduceMotion ? 0 : frame.truncatingRemainder(dividingBy: 8) / 8
            let colors = (0...6).map { step in
                Color(hue: (phase + Double(step) / 6).truncatingRemainder(dividingBy: 1),
                      saturation: 0.63, brightness: 1)
            }
            content.overlay {
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                    .blendMode(.sourceAtop)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .compositingGroup()
        } else {
            content
        }
    }
}

struct GravityRainbow: ViewModifier {
    let enabled: Bool
    let framesPerSecond: Int

    func body(content: Content) -> some View {
        if enabled {
            LyricPlaybackTimeline(playing: false, framesPerSecond: framesPerSecond, animatesWhilePaused: true) { frame in
                content.modifier(LyricRainbow(frame: frame))
            }
        } else {
            content
        }
    }
}
