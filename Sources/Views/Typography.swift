import CoreText
import SwiftUI
import UIKit

enum StageFontWeight: Int {
    case regular = 400, medium = 500, semibold = 600, bold = 700

    var system: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }

    var suffix: String {
        switch self {
        case .regular: return "Regular"
        case .medium: return "Medium"
        case .semibold: return "SemiBold"
        case .bold: return "Bold"
        }
    }
}

extension StageFont {
    func sized(_ size: CGFloat, weight: StageFontWeight = .regular) -> Font {
        switch self {
        case .inter: return StageTypography.inter(size, weight: weight)
        case .imported(let name): return .custom(name, fixedSize: size)
        case .metropolis:
            if let name = StageTypography.metropolis[weight] { return .custom(name, fixedSize: size) }
            fallthrough
        default:
            return .system(size: size, weight: weight.system, design: systemDesign)
        }
    }

    func styled(_ style: Font.TextStyle, size: CGFloat, weight: StageFontWeight = .regular) -> Font {
        switch self {
        case .imported(let name): return .custom(name, size: size, relativeTo: style)
        case .metropolis:
            if let name = StageTypography.metropolis[weight] { return .custom(name, size: size, relativeTo: style) }
        case .inter:
            if let name = StageTypography.interName {
                let instance = weight == .regular ? name : "\(name)-\(weight.suffix)"
                return .custom(instance, size: size, relativeTo: style)
            }
        default: break
        }
        return .system(style, design: systemDesign, weight: weight.system)
    }

    private var systemDesign: Font.Design {
        switch self {
        case .system, .inter, .metropolis, .imported: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .mono: return .monospaced
        }
    }

    func nativeBold(size: CGFloat) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: .bold)
        let font: UIFont
        switch self {
        case .inter:
            font = StageTypography.interName.flatMap { UIFont(name: "\($0)-Bold", size: size) } ?? system
        case .metropolis:
            font = StageTypography.metropolis[.bold].flatMap { UIFont(name: $0, size: size) } ?? system
        case .imported(let name):
            font = UIFont(name: name, size: size) ?? system
        default:
            let design: UIFontDescriptor.SystemDesign
            switch self {
            case .rounded: design = .rounded
            case .serif: design = .serif
            case .mono: design = .monospaced
            default: design = .default
            }
            font = system.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? system
        }
        return font
    }
}

enum StageTypography {
    private static let weights: [StageFontWeight] = [.regular, .medium, .semibold, .bold]
    private static let interDescriptor = register("InterVariable", type: "ttf")
    static let interName = interDescriptor.flatMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    static let metropolis: [StageFontWeight: String] = weights.reduce(into: [:]) { names, weight in
        let descriptor = register("Metropolis-\(weight.suffix)", type: "otf")
        names[weight] = descriptor.flatMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    }
    private static let interSizes: NSCache<NSString, CTFont> = {
        let fonts = NSCache<NSString, CTFont>()
        fonts.countLimit = 32
        return fonts
    }()

    static func registerBuiltIns() {
        _ = interDescriptor
        _ = metropolis
    }

    static func lyricFont(_ selected: StageFont, for lines: [LyricLine]) -> StageFont {
        let face: CTFont
        switch selected {
        case .system:
            return .system
        case .inter:
            guard let interDescriptor else { return .system }
            face = CTFontCreateWithFontDescriptor(interDescriptor, 48, nil)
        case .imported(let name):
            guard let font = UIFont(name: name, size: 48) else { return .system }
            face = CTFontCreateWithName(font.fontName as CFString, 48, nil)
        default:
            face = CTFontCreateWithName(selected.nativeBold(size: 48).fontName as CFString, 48, nil)
        }
        let supported = CTFontCopyCharacterSet(face)
        var total = 0
        var missing = 0
        for line in lines where !line.backing {
            for scalar in line.text.precomposedStringWithCanonicalMapping.unicodeScalars {
                if scalar.properties.isWhitespace { continue }
                switch scalar.properties.generalCategory {
                case .control, .format, .nonspacingMark, .spacingMark, .enclosingMark: continue
                default: break
                }
                total += 1
                if !CFCharacterSetIsLongCharacterMember(supported, scalar.value) { missing += 1 }
            }
        }
        return total > 0 && missing * 2 >= total ? .system : selected
    }

    static func inter(_ size: CGFloat, weight: StageFontWeight) -> Font {
        guard let interDescriptor else { return .system(size: size, weight: weight.system) }
        let key = "\(size):\(weight.rawValue)" as NSString
        if let font = interSizes.object(forKey: key) { return Font(font) }
        let axes: [Int: CGFloat] = [
            0x77676874: CGFloat(weight.rawValue), // wght
            0x6f70737a: min(32, max(14, size)),  // opsz
        ]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(interDescriptor, [
            kCTFontVariationAttribute as String: axes
        ] as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        interSizes.setObject(font, forKey: key)
        return Font(font)
    }

    private static func register(_ name: String, type: String) -> CTFontDescriptor? {
        guard let url = LyssnaResources.url(name, extension: type, directory: "Fonts"),
              let fonts = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return fonts.first
    }
}
