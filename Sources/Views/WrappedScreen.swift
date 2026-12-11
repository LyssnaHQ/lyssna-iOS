import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct WrappedScreen: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var recap: WrappedRecap?
    @State private var index = 0
    @State private var importing = false
    @State private var notice: String?
    @State private var answer: Int?
    @State private var player: AVPlayer?
    @State private var playingPreview = false
    @State private var playingStories = false
    @State private var removing = false
    @State private var exporting = false
    @State private var exportedStory: LyssnaFile?

    private var story: WrappedRecap.Story? {
        guard let recap, recap.stories.indices.contains(index) else { return nil }
        return recap.stories[index]
    }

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
                        Button("Open Spotify Wrapped", systemImage: "arrow.up.right", action: openSpotifyWrapped)
                    }
                }
            }
        }
        .lyssnaPage("Wrapped") {
            if recap != nil {
                Menu {
                    Button("Import another recap", systemImage: "square.and.arrow.down") { importing = true }
                    if let story {
                        Button("Export story image", systemImage: "photo", action: { export(story) })
                    }
                    Button(playingStories ? "Pause stories" : "Play stories", systemImage: playingStories ? "pause" : "play") {
                        playingStories.toggle()
                    }
                    Button("Open Spotify Wrapped", systemImage: "arrow.up.right", action: openSpotifyWrapped)
                    Button("Delete saved recap", systemImage: "trash", role: .destructive) { removing = true }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).accessibilityLabel("Wrapped options")
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let data = try externalData(url, maxBytes: WrappedRecap.byteLimit)
                let imported = try WrappedRecap.save(data)
                index = 0
                recap = imported
                resetPlayback()
            } catch {
                notice = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: exportedStory, contentType: .png, defaultFilename: "Wrapped Story") { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .task {
            guard recap == nil else { return }
            do { recap = try WrappedRecap.restore() }
            catch { notice = error.localizedDescription }
        }
        .task(id: StoryClock(index: index, enabled: playingStories && phase == .active)) {
            guard playingStories, phase == .active, let story, story.quiz == nil, story.videoURL == nil else { return }
            try? await Task.sleep(for: .seconds(story.duration))
            guard !Task.isCancelled else { return }
            if let recap, index + 1 < recap.stories.count { move(1) }
            else { playingStories = false }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active {
                player?.pause()
                playingPreview = false
            }
        }
        .onDisappear { resetPlayback() }
        .confirmationDialog("Delete saved Wrapped recap?", isPresented: $removing, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: deleteRecap)
        }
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
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(index == 0)
            Spacer()
            Text("\(index + 1) of \(recap?.stories.count ?? 1)").font(.footnote.monospacedDigit())
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .accessibilityLabel("Next story")
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(index + 1 >= (recap?.stories.count ?? 0))
        }
        .padding(.horizontal, 10)
        .foregroundStyle(LyssnaColor.paper)
        .background(LyssnaColor.ink)
        .gesture(DragGesture(minimumDistance: 36).onEnded { drag in
            guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
            move(drag.translation.width < 0 ? 1 : -1)
        })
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

    private func openSpotifyWrapped() {
        openURL(URL(string: "spotify:datastories:wrapped")!) { accepted in
            if !accepted { openURL(LyricsHTTP.url(host: "www.spotify.com", path: "/wrapped/")) }
        }
    }

    private func deleteRecap() {
        do {
            try WrappedRecap.removeSaved()
            recap = nil
            index = 0
            playingStories = false
            resetPlayback()
        } catch { notice = error.localizedDescription }
    }

    @MainActor private func export(_ story: WrappedRecap.Story) {
        let snapshot = VStack(alignment: .leading, spacing: 16) {
            if let label = story.label { Text(label).font(.system(size: 39, weight: .heavy)) }
            if let number = story.number { Text(number.formatted()).font(.system(size: 60, weight: .heavy)) }
            if let summary = story.summary { Text(summary).font(.system(size: 24, weight: .semibold)) }
            lines(Array((story.lines ?? []).prefix(8)))
            if let tracks = story.songs {
                ForEach(Array(tracks.prefix(5).enumerated()), id: \.offset) { _, item in
                    Text([item.title, item.artists].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 19, weight: .medium))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(34)
        .frame(width: 520, alignment: .leading)
        .background(color(story.background) ?? LyssnaColor.panel)
        let renderer = ImageRenderer(content: snapshot)
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else {
            notice = "Couldn’t export this story."
            return
        }
        exportedStory = LyssnaFile(data)
        exporting = true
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
            if let summary = story.summary, !summary.stripped.isEmpty, story.quiz == nil || answer != nil {
                Text(summary).font(.title3.weight(.semibold))
            }
            if let number = story.number, story.quiz == nil || answer != nil {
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
            if story.quiz == nil || answer != nil {
                ForEach(Array((story.facts ?? []).prefix(40).enumerated()), id: \.offset) { _, fact in
                    LabeledContent(fact.name, value: fact.value.formatted())
                }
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
            if let before = quiz.before {
                LabeledContent("Previous listening age", value: before.formatted())
            }
            ForEach(Array(quiz.choices.prefix(12).enumerated()).filter { !$0.element.text.stripped.isEmpty }, id: \.offset) { index, choice in
                Button {
                    answer = index
                    if let url = WrappedRecap.media(quiz.revealSong?.preview ?? quiz.revealAudioURL) { togglePreview(url) }
                } label: {
                    HStack(spacing: 8) {
                        if let artwork = WrappedRecap.media(choice.image) {
                            image(artwork, alt: nil).frame(width: 36, height: 36)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.text)
                            if let detail = choice.detail { Text(detail).font(.caption) }
                        }
                        if answer == index {
                            Spacer()
                            Image(systemName: "checkmark.circle.fill").accessibilityLabel("Selected")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(answer != nil)
            }
            if let answer {
                if let after = quiz.after {
                    LabeledContent("Listening age", value: after.formatted())
                }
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
