import SwiftUI

struct WrappedArtistPack {
    let cards: [WrappedRecap.Pack.Card]
    let songs: [WrappedRecap.Track]
    let wrapper: URL?
    let title: URL?
    let logo: URL?
    let light: URL?
    let border: URL?

    init?(story: WrappedRecap.Story, next: WrappedRecap.Story?) {
        let reveal: WrappedRecap.Story
        if let next, (story.pack?.variant == "intro" && next.pack?.variant == "reveal") ||
            (story.id == "artist-cards-1" && next.id == "artist-cards-2") {
            reveal = next
        } else {
            guard story.pack?.variant == "reveal" || story.id == "artist-cards-2" else { return nil }
            reveal = story
        }
        let cards = reveal.artistCards.filter { (1...99).contains($0.rank) && !$0.name.stripped.isEmpty }
        guard !cards.isEmpty else { return nil }
        self.cards = Array(cards.sorted { $0.rank > $1.rank }.prefix(10))
        songs = Array((reveal.songs ?? []).prefix(30))
        wrapper = WrappedRecap.media(story.pack?.wrapper?.url ?? reveal.pack?.wrapper?.url)
        title = WrappedRecap.media(story.pack?.title?.url ?? reveal.pack?.title?.url)
        logo = WrappedRecap.media(story.pack?.logo?.url ?? reveal.pack?.logo?.url)
        light = WrappedRecap.media(reveal.pack?.light?.url)
        border = WrappedRecap.media(reveal.pack?.border?.url)
    }

    func track(for card: WrappedRecap.Pack.Card) -> WrappedRecap.Track? {
        let name = card.name.stripped.lowercased()
        let candidates = songs.filter { song in
            song.artists?.split(separator: ",").contains { String($0).stripped.lowercased() == name } == true
        }
        return candidates.first { $0.title == card.topSong?.name } ?? candidates.first
    }
}

struct WrappedArtistDeck: View {
    let pack: WrappedArtistPack
    let onPick: (WrappedRecap.Track?) -> Void
    let onAdvance: (() -> Void)?

    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @State private var opened = false
    @State private var index = 0
    @State private var flipped = false
    @GestureState private var drag: CGSize = .zero

    private var card: WrappedRecap.Pack.Card { pack.cards[index] }
    private var finalCard: Bool { index == pack.cards.count - 1 }
    private var canFlip: Bool { card.topSong?.name?.isEmpty == false || (card.stats ?? []).contains { $0.slot?.hasPrefix("front_") != true } }
    private var animation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.23) }

    var body: some View {
        if opened {
            VStack(spacing: 12) {
                ZStack(alignment: .bottom) {
                    if !finalCard {
                        RoundedRectangle(cornerRadius: 18)
                            .fill(Color.white.opacity(0.16))
                            .padding(.horizontal, 22)
                            .offset(y: 8)
                            .accessibilityHidden(true)
                    }
                    cardFace
                        .id(index)
                        .offset(reduceMotion ? .zero : drag)
                        .rotationEffect(.degrees(reduceMotion ? 0 : min(10, max(-10, drag.width / 16))))
                        .gesture(DragGesture(minimumDistance: 16)
                            .updating($drag) { value, offset, _ in
                                if abs(value.translation.width) > abs(value.translation.height) { offset = value.translation }
                            }
                            .onEnded { value in
                                guard abs(value.translation.width) > max(48, abs(value.translation.height)) else { return }
                                if value.translation.width < 0 { advance() }
                                else if index > 0 { select(index - 1) }
                            })
                }
                HStack {
                    Button("Previous card", systemImage: "chevron.left") { select(index - 1) }
                        .labelStyle(.iconOnly)
                        .disabled(index == 0)
                    Spacer()
                    if canFlip {
                        Button(flipped ? "Show portrait" : "Show stats", systemImage: "arrow.trianglehead.clockwise.rotate.90") {
                            withAnimation(animation) { flipped.toggle() }
                        }
                    }
                    Spacer()
                    Button(finalCard ? "Continue" : "Next card", systemImage: "chevron.right", action: advance)
                        .labelStyle(.iconOnly)
                        .disabled(finalCard && onAdvance == nil)
                }
                .buttonStyle(.bordered)
            }
        } else {
            Button {
                withAnimation(animation) { opened = true }
                onPick(pack.track(for: card))
            } label: {
                VStack(spacing: 16) {
                    if let logo = pack.logo { art(logo, mode: .fit).frame(height: 42) }
                    if let title = pack.title {
                        art(title, mode: .fit).frame(height: 86)
                    } else {
                        Text("Top \(pack.cards.count) artists").font(.largeTitle.weight(.heavy))
                    }
                    Label("Open artist card pack", systemImage: "sparkles").font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 230)
                .padding(18)
                .background {
                    ZStack {
                        LyssnaSurface.field
                        if let wrapper = pack.wrapper { art(wrapper) }
                        Color.black.opacity(0.40)
                        if let light = pack.light { art(light, mode: .fit).opacity(0.55) }
                    }
                }
                .clipShape(.rect(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open artist card pack")
        }
    }

    private var cardFace: some View {
        let foreground = shade(card.textColour) ?? .white
        let stats = (card.stats ?? []).filter { stat in
            flipped ? stat.slot?.hasPrefix("front_") != true : stat.slot?.hasPrefix("front_") == true
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("#\(card.rank)").font(.headline.monospacedDigit())
            if !flipped {
                ZStack(alignment: .bottomTrailing) {
                    if let portrait = WrappedRecap.media(card.image?.url) {
                        art(portrait)
                    } else {
                        Image(systemName: "person.crop.square").font(.system(size: 80)).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if let border = pack.border { art(border, mode: .fit) }
                    if let sticker = WrappedRecap.media(card.sticker?.url) {
                        art(sticker, mode: .fit).frame(width: 76, height: 76).padding(6)
                    }
                }
                .frame(height: 190)
                .clipShape(.rect(cornerRadius: 10))
            }
            Text(card.name).font(.title.weight(.heavy)).accessibilityAddTraits(.isHeader)
            ForEach(Array(stats.prefix(8).enumerated()), id: \.offset) { _, stat in
                LabeledContent(stat.label, value: stat.value + (stat.secondary ?? ""))
                    .font(.subheadline)
            }
            if flipped, let song = card.topSong, let name = song.name, !name.isEmpty {
                HStack(spacing: 10) {
                    if let image = WrappedRecap.media(song.art?.url) {
                        art(image).frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 6))
                    }
                    VStack(alignment: .leading) {
                        Text(song.label ?? "Top song").font(.caption)
                        Text(name).font(.headline)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 310, alignment: .topLeading)
        .foregroundStyle(foreground)
        .background {
            let palette = (flipped ? card.backColours : card.colours)?.prefix(8).compactMap(shade) ?? []
            ZStack {
                LinearGradient(colors: palette.isEmpty ? [shade(card.colour) ?? LyssnaSurface.field, .black] : palette,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if let foil = WrappedRecap.media(card.foil?.url) { art(foil).opacity(0.16) }
            }
        }
        .clipShape(.rect(cornerRadius: 18))
        .contentShape(.rect)
    }

    private func advance() {
        if finalCard { onAdvance?() }
        else { select(index + 1) }
    }

    private func select(_ next: Int) {
        guard pack.cards.indices.contains(next) else { return }
        withAnimation(animation) {
            index = next
            flipped = false
        }
        onPick(pack.track(for: card))
    }

    private func shade(_ value: String?) -> Color? {
        guard let value, value.first == "#", value.count == 7 || value.count == 9,
              let rgb = Int(value.suffix(6), radix: 16) else { return nil }
        return LyssnaColor.rgb(rgb)
    }

    private func art(_ url: URL, mode: ContentMode = .fill) -> some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: mode)
        } placeholder: {
            Color.clear
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
