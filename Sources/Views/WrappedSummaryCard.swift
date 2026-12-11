import ImageIO
import SwiftUI

struct WrappedSummaryCard: View {
    let card: WrappedRecap.SummaryCard
    let background: Color
    let accent: Color
    let onExport: (AnyView) -> Void
    @State private var artwork: [UIImage] = []
    @State private var loadingArtwork = false
    private static let http = LyricsHTTP()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            face.clipShape(.rect(cornerRadius: 16))
            Button("Export card image", systemImage: "square.and.arrow.up") {
                onExport(AnyView(face.frame(width: 440)))
            }
            .buttonStyle(.bordered)
            .disabled(loadingArtwork)
            .accessibilityLabel("Export \(card.title)")
        }
        .task(id: card.artwork) {
            artwork = []
            loadingArtwork = !card.artwork.isEmpty
            for url in card.artwork {
                let reply = try? await Self.http.request(url)
                guard !Task.isCancelled else { return }
                if let reply, reply.succeeded,
                   let source = CGImageSourceCreateWithData(reply.data as CFData, nil),
                   let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 800,
                   ] as CFDictionary) {
                    artwork.append(UIImage(cgImage: pixels))
                }
            }
            loadingArtwork = false
        }
    }

    private var face: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !artwork.isEmpty {
                HStack(spacing: 4) {
                    ForEach(artwork.indices, id: \.self) { index in
                        Color.clear
                            .overlay { Image(uiImage: artwork[index]).resizable().scaledToFill() }
                            .clipped()
                    }
                }
                .frame(height: 155)
                .clipShape(.rect(cornerRadius: 10))
                .accessibilityHidden(true)
            }
            Text(card.title)
                .font(.largeTitle.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(card.sections.prefix(12).enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.label).font(.caption.weight(.semibold)).foregroundStyle(accent)
                    ForEach(Array(section.values.prefix(8).enumerated()), id: \.offset) { index, value in
                        Text(value).font(index == 0 ? .title3.weight(.bold) : .body.weight(.medium))
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            LinearGradient(colors: [accent.opacity(0.22), .clear], startPoint: .topTrailing, endPoint: .bottomLeading)
                .background(background)
        }
    }
}
