import AVKit
import SwiftUI

enum LyssnaColor {
    static let ink = Color(red: 0.033, green: 0.055, blue: 0.065)
    static let paper = Color(red: 0.94, green: 0.96, blue: 0.92)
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
        switch singer {
        case .lead: return mint
        case .duet: return lilac
        case .third: return citron
        }
    }
}

extension StageFont {
    var design: Font.Design {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .mono: return .monospaced
        }
    }
}

struct GlassSurface: ViewModifier {
    var glass: Bool
    var active = false
    var radius: CGFloat = 22
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    func body(content: Content) -> some View {
        if glass && !solid {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular.interactive(active), in: shape)
            } else {
                content.background(.ultraThinMaterial, in: shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.14)) }
            }
        } else {
            content.background(LyssnaColor.ink.opacity(0.97), in: shape)
                .overlay { shape.strokeBorder(.white.opacity(0.18)) }
        }
    }
}

extension View {
    func glassSurface(_ enabled: Bool, active: Bool = false, radius: CGFloat = 22) -> some View {
        modifier(GlassSurface(glass: enabled, active: active, radius: radius))
    }
}

struct GlassIcon: View {
    let icon: String
    let label: String
    var glass: Bool
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle(selected ? LyssnaColor.mint : LyssnaColor.paper)
                .glassSurface(glass, active: true, radius: 22)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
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
