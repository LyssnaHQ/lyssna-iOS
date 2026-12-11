import Observation
import SwiftUI
import UIKit

@MainActor @Observable final class ArtworkColors {
    static let shared = ArtworkColors()

    enum Source: Hashable {
        case local(String)
        case spotify(URL)
    }

    private var colors = [Source: UIColor]()
    @ObservationIgnored private var oldestFirst = [Source]()

    func color(for song: Song) -> Color? {
        let source = song.localArtworkSource.map(Source.local) ?? song.artwork.map(Source.spotify)
        return source.flatMap { colors[$0] }.map(Color.init(uiColor:))
    }

    func receive(_ image: UIImage, from source: Source) {
        if case .spotify = source, colors[source] != nil { return }
        guard let color = ArtworkColor.sample(image) else { return }
        if colors[source] == nil {
            oldestFirst.append(source)
            if oldestFirst.count > 128 { colors.removeValue(forKey: oldestFirst.removeFirst()) }
        }
        colors[source] = color
    }
}

private enum ArtworkColor {
    private struct Bucket {
        var weight = 0.0
        var channels = SIMD3<Double>.zero
    }

    private struct HSL {
        var hue = 0.0
        var saturation = 0.0
        let lightness: Double

        init(_ rgb: SIMD3<Double>) {
            let high = max(rgb.x, rgb.y, rgb.z)
            let low = min(rgb.x, rgb.y, rgb.z)
            let delta = high - low
            lightness = (high + low) / 2
            guard delta > 0 else { return }
            saturation = delta / (1 - abs(2 * lightness - 1))
            if high == rgb.x { hue = (rgb.y - rgb.z) / delta }
            else if high == rgb.y { hue = (rgb.z - rgb.x) / delta + 2 }
            else { hue = (rgb.x - rgb.y) / delta + 4 }
            hue = (hue < 0 ? hue + 6 : hue) / 6
        }
    }

    static func sample(_ image: UIImage) -> UIColor? {
        guard let bitmap = image.cgImage else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4, space: rgb,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var hues = [Bucket](repeating: Bucket(), count: 13)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3])
            guard alpha >= 128 else { continue }
            let channels = SIMD3(Double(pixels[index]), Double(pixels[index + 1]), Double(pixels[index + 2])) / alpha
            let hsl = HSL(channels)
            let midtone = 1 - abs(hsl.lightness - 0.5) * 1.6
            let weight = 0.05 + hsl.saturation * midtone * midtone
            let bucket = hsl.saturation < 0.12 ? 12 : Int((hsl.hue * 12).rounded()) % 12
            hues[bucket].weight += weight
            hues[bucket].channels += channels * weight
        }
        guard let strongest = hues.max(by: { $0.weight < $1.weight }), strongest.weight > 0 else {
            return UIColor(white: 83 / 255, alpha: 1)
        }
        let hsl = HSL(strongest.channels / strongest.weight)
        let saturation = min(hsl.saturation, 0.62)
        let lightness = min(max(hsl.lightness, 0.22), 0.38)
        let brightness = lightness + saturation * min(lightness, 1 - lightness)
        return UIColor(hue: hsl.hue, saturation: 2 * (1 - lightness / brightness), brightness: brightness, alpha: 1)
    }
}
