import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct WrappedScreen: View {
    @State private var recap: WrappedRecap?
    @State private var index = 0
    @State private var importing = false
    @State private var notice: String?
    @State private var answer: Int?
    @State private var player: AVPlayer?
    @State private var playingPreview = false
    @State private var playingStories = false

    private var story: WrappedRecap.Story? { recap?.stories[index] }

    var body: some View {
        Group {
            if let story {
                VStack(spacing: 0) {
                    ScrollView { storyContent(story).padding(20) }
                        .background(color(story.background) ?? LyssnaColor.panel)
                        .id(index)
                        .transition(.opacity)
                    navigation
                }
            } else {
                LyssnaList {
                    LyssnaSection("Spotify Wrapped") {
                        Button("Import Lyssna recap", systemImage: "square.and.arrow.down") { importing = true }
                        Link(destination: LyricsHTTP.url(host: "www.spotify.com", path: "/wrapped/")) {
                            Label("Open Spotify Wrapped", systemImage: "arrow.up.right")
                        }
                    }
                }
            }
        }
        .lyssnaPage("Wrapped") {
            if recap != nil {
                Menu {
                    Button("Import another recap", systemImage: "square.and.arrow.down") { importing = true }
                    Button(playingStories ? "Pause stories" : "Play stories", systemImage: playingStories ? "pause" : "play") {
                        playingStories.toggle()
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).accessibilityLabel("Wrapped options")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let data = try externalData(url, maxBytes: WrappedRecap.byteLimit)
                let imported = try WrappedRecap.parse(data)
                index = 0
                recap = imported
                resetPlayback()
            } catch {
                notice = error.localizedDescription
            }
        }
        .task(id: StoryClock(index: index, enabled: playingStories)) {
            guard playingStories, story?.quiz == nil, story?.videoURL == nil else { return }
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            if let recap, index + 1 < recap.stories.count { move(1) }
            else { playingStories = false }
        }
        .onDisappear { resetPlayback() }
        .lyssnaNotice("Wrapped", message: $notice)
    }

    private struct StoryClock: Equatable {
        let index: Int
        let enabled: Bool
    }

    private var navigation: some View {
        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("Previous story")
                .disabled(index == 0)
            Spacer()
            Text("\(index + 1) of \(recap?.stories.count ?? 1)").font(.footnote.monospacedDigit())
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .accessibilityLabel("Next story")
                .disabled(index + 1 >= (recap?.stories.count ?? 0))
        }
        .padding(.horizontal, 10)
        .foregroundStyle(LyssnaColor.paper)
        .background(LyssnaColor.ink)
    }

    private func move(_ step: Int) {
        guard let recap, recap.stories.indices.contains(index + step) else { return }
        resetPlayback()
        index += step
    }

    private func resetPlayback() {
        player?.pause()
        player = nil
        playingPreview = false
        answer = nil
    }

    private func storyContent(_ story: WrappedRecap.Story) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let label = story.label, !label.isEmpty {
                Text(label).font(.largeTitle.weight(.heavy)).accessibilityAddTraits(.isHeader)
            }
            if let video = story.videoURL {
                WrappedVideoPlayer(url: video).aspectRatio(16 / 9, contentMode: .fit)
            } else if let artwork = story.artwork {
                image(artwork, alt: story.pictures?.first?.alt).frame(maxHeight: 320)
            }
            if let summary = story.summary, !summary.stripped.isEmpty {
                Text(summary).font(.title3.weight(.semibold))
            }
            if let number = story.number {
                Text(number.formatted())
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .foregroundStyle(color(story.accent) ?? .white)
            }
            lines(story.lines)
            lines(story.tiers)
            if let quiz = story.quiz { quizContent(quiz) }
            if !story.artistCards.isEmpty {
                if let artwork = WrappedRecap.media(story.pack?.wrapper?.url) {
                    image(artwork, alt: nil).frame(maxHeight: 120)
                }
                artistCards(story.artistCards)
            }
            ForEach(Array((story.facts ?? []).prefix(40).enumerated()), id: \.offset) { _, fact in
                LabeledContent(fact.name, value: fact.value.formatted())
            }
            tracks(story.songs ?? story.scene?.tracks ?? [])
            if let audio = story.preview {
                Button(playingPreview ? "Pause preview" : "Play preview", systemImage: playingPreview ? "pause" : "play") {
                    togglePreview(audio)
                }
                .buttonStyle(.borderedProminent)
            }
            if let save = story.save, let link = save.uri.spotifyCatalogLink(kind: "playlist") {
                Link(destination: link) { Label(save.name ?? "Open playlist in Spotify", systemImage: "music.note.list") }
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
        .tint(color(story.accent) ?? LyssnaColor.accent)
    }

    private func lines(_ lines: [WrappedRecap.Line]?) -> some View {
        ForEach(Array((lines ?? []).prefix(50).enumerated()), id: \.offset) { _, line in
            Text(line.text)
                .font(.system(size: min(54, max(16, line.size ?? 20)), weight: .bold))
                .foregroundStyle(color(line.colour) ?? .white)
                .padding(line.boxed == nil ? 0 : 8)
                .background(color(line.boxed) ?? .clear, in: .rect(cornerRadius: 6))
        }
    }

    private func tracks(_ tracks: [WrappedRecap.Track]) -> some View {
        ForEach(Array(tracks.prefix(30).enumerated()), id: \.offset) { _, track in
            if let link = track.link {
                Link(destination: link) {
                    HStack(spacing: 12) {
                        if let url = WrappedRecap.media(track.image) {
                            image(url, alt: nil).frame(width: 44, height: 44)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.title).font(.headline)
                            if let artists = track.artists, !artists.isEmpty {
                                Text(artists).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func artistCards(_ cards: [WrappedRecap.Pack.Card]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(cards.prefix(20).enumerated()), id: \.offset) { _, card in
                    VStack(alignment: .leading, spacing: 8) {
                        if let url = WrappedRecap.media(card.image) {
                            image(url, alt: nil).frame(width: 164, height: 164)
                        }
                        Text("#\(card.rank) \(card.name)").font(.headline)
                        ForEach(Array((card.stats ?? []).prefix(8).enumerated()), id: \.offset) { _, stat in
                            Text("\(stat.label) · \(stat.value)").font(.caption)
                        }
                    }
                    .frame(width: 164, alignment: .leading)
                    .padding(12)
                    .background(color(card.colour) ?? LyssnaSurface.field, in: .rect(cornerRadius: 12))
                }
            }
        }
    }

    private func quizContent(_ quiz: WrappedRecap.Quiz) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(quiz.choices.prefix(20).enumerated()), id: \.offset) { index, choice in
                Button {
                    answer = index
                    if let url = WrappedRecap.media(quiz.revealSong?.preview) { togglePreview(url) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.text)
                        if let detail = choice.detail { Text(detail).font(.caption) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(answer != nil)
            }
            if let answer {
                if let correct = quiz.answer { lines(answer == correct ? quiz.right : quiz.wrong) }
                lines(quiz.reveal)
                if let song = quiz.revealSong { tracks([song]) }
            }
        }
    }

    private func togglePreview(_ url: URL) {
        if playingPreview {
            player?.pause()
            playingPreview = false
        } else {
            if (player?.currentItem?.asset as? AVURLAsset)?.url != url {
                player?.pause()
                player = AVPlayer(url: url)
            } else if let item = player?.currentItem, item.duration.isNumeric,
                      CMTimeCompare(item.currentTime(), item.duration) >= 0 {
                player?.seek(to: .zero)
            }
            player?.play()
            playingPreview = true
        }
    }

    private func image(_ url: URL, alt: String?) -> some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Color.white.opacity(0.08)
        }
        .clipShape(.rect(cornerRadius: 10))
        .accessibilityLabel(alt ?? "")
        .accessibilityHidden(alt?.isEmpty != false)
    }

    private func color(_ value: String?) -> Color? {
        guard let value, value.first == "#", value.count == 7, let rgb = Int(value.dropFirst(), radix: 16) else { return nil }
        return LyssnaColor.rgb(rgb)
    }
}

private struct WrappedVideoPlayer: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .task(id: url) {
                player?.pause()
                player = AVPlayer(url: url)
            }
            .onDisappear { player?.pause() }
    }
}
