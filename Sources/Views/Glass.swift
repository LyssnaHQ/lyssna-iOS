import AVKit
import MediaPlayer
import SwiftUI

enum LyssnaColor {
    static let ink = Color(white: 0.055)
    static let panel = Color(white: 0.094)
    static let paper = Color.white
    static let accent = rgb(0x1ed760)
    static let mint = Color(red: 0.72, green: 0.99, blue: 0.79)
    static let lilac = Color(red: 0.86, green: 0.80, blue: 1)
    static let citron = Color(red: 0.99, green: 0.90, blue: 0.58)

    static func rgb(_ value: Int) -> Color {
        Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }

    static func rgb(of color: Color) -> Int? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return (byte(red) << 16) | (byte(green) << 8) | byte(blue)
    }

    static func markerInk(for color: Int?) -> Color {
        guard let color else { return ink }
        let luma = 0.2126 * Double((color >> 16) & 255) + 0.7152 * Double((color >> 8) & 255) + 0.0722 * Double(color & 255)
        return luma < 125 ? paper : ink
    }

    static func singer(_ singer: Singer) -> Color {
        switch singer.index {
        case 0: return mint
        case 1: return lilac
        case 2: return citron
        default: return rgb(LyricSectionVoices.defaultColor(for: singer))
        }
    }
}

enum LyssnaBrand {
    static let microphone: UIImage? = LyssnaResources.url("Microphone", extension: "png")
        .flatMap { UIImage(contentsOfFile: $0.path) }
}

struct GlassSurface: ViewModifier {
    var glass: Bool
    var active = false
    var radius: CGFloat = 22
    var tint: Color? = nil
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    func body(content: Content) -> some View {
        if glass && !solid {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.tint(tint).interactive(active), in: shape)
            } else {
                content.background(.ultraThinMaterial, in: shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.14)) }
            }
        } else {
            content.background(LyssnaColor.panel, in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.13)) }
        }
    }
}

extension View {
    func glassSurface(_ enabled: Bool, active: Bool = false, radius: CGFloat = 22, tint: Color? = nil) -> some View {
        modifier(GlassSurface(glass: enabled, active: active, radius: radius, tint: tint))
    }
}

struct LyricControl: View {
    let icon: String
    let label: String
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            LyricControlGlyph(icon: icon, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct LyricControlGlyph: View {
    let icon: String
    var selected = false
    var size = 17.0

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(selected ? LyssnaColor.accent : .white.opacity(0.76))
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) {
                if selected {
                    Circle().fill(LyssnaColor.accent).frame(width: 3, height: 3).padding(.bottom, 2)
                }
            }
            .contentShape(Rectangle())
    }
}

struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor(LyssnaColor.paper)
        picker.activeTintColor = UIColor(LyssnaColor.mint)
        picker.accessibilityLabel = "AirPlay audio routes"
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct StageVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let volume = MPVolumeView(frame: .zero)
        volume.showsRouteButton = false
        volume.tintColor = UIColor(LyssnaColor.paper)
        volume.accessibilityLabel = "Volume"
        return volume
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}
