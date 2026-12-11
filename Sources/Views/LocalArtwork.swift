import Observation
import UIKit

@MainActor @Observable final class LocalArtwork {
    static let shared = LocalArtwork()
    private var images = [String: UIImage]()
    @ObservationIgnored private var oldestFirst = [String]()

    nonisolated static func source(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 2_048 else { return nil }
        for prefix in ["spotify:localfileimage:", "https://open.spotify.com/localfileimage/", "spotify:local:"] {
            if raw.hasPrefix(prefix), raw.count > prefix.count {
                return String(raw.dropFirst(prefix.count))
            }
        }
        return nil
    }

    func image(for song: Song?) -> UIImage? {
        guard let source = song?.localArtworkSource else { return nil }
        return images[source]
    }

    func submissionPNG(for song: Song) -> Data? {
        guard song.uri.hasPrefix("spotify:local:"), let image = image(for: song) else { return nil }
        let side: CGFloat = 512
        let scale = side / min(image.size.width, image.size.height)
        let width = image.size.width * scale
        let height = image.size.height * scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { _ in
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
    }

    func receive(_ image: UIImage, source raw: String) {
        guard let source = Self.source(raw), image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0 else { return }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let ratio = min(1, 768 / max(pixels.width, pixels.height))
        let size = CGSize(width: max(1, (pixels.width * ratio).rounded()), height: max(1, (pixels.height * ratio).rounded()))
        if let existing = images[source], existing.size.width > size.width { return }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let thumbnail = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        oldestFirst.removeAll { $0 == source }
        oldestFirst.append(source)
        if oldestFirst.count > 12 { images.removeValue(forKey: oldestFirst.removeFirst()) }
        images[source] = thumbnail
        ArtworkColors.shared.receive(thumbnail, from: .local(source))
    }
}
