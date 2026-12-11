import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct WrappedScreen: View {
    let session: LyssnaSession
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var recap: WrappedRecap?
    @State private var index = 0
    @State private var importing = false
    @State private var notice: String?
    @State private var answer: Int?
    @State private var yearIndex = 0
    @State private var player: AVPlayer?
    @State private var playingPreview = false
    @State private var playingStories = false
    @State private var storyElapsed: TimeInterval = 0
    @State private var storyStartedAt: TimeInterval?
    @State private var playStorySoundtracks = true
    @State private var removing = false
    @State private var exporting = false
    @State private var exportedStory: LyssnaFile?
    @State private var exportName = "Wrapped Story"
    @State private var soundtrack: WrappedRecap.Track?
    @State private var soundtrackStarted = false
    @State private var soundtrackPlaybackID: String?

    private var playback: Playback { session.playback }

    private var story: WrappedRecap.Story? {
        guard let recap, recap.stories.indices.contains(index) else { return nil }
        return recap.stories[index]
    }

    private var artistPack: WrappedArtistPack? {
        guard let story else { return nil }
        let next = recap?.stories.dropFirst(index + 1).first
        return WrappedArtistPack(story: story, next: next)
    }

    var body: some View {
        Group {
            if let story {
                VStack(spacing: 0) {
                    ScrollView { storyContent(story).padding(20) }
                        .background(color(story.background) ?? LyssnaColor.panel)
                        .id(index)
                        .transition(.opacity)
                    if ownsSpotifySoundtrack, let soundtrack {
                        WrappedSoundtrackCaptions(session: session, track: soundtrack,
                                                 accent: color(story.accent) ?? LyssnaColor.accent,
                                                 onStop: stopSoundtrack)
                    }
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
                    if let story, story.summaryCards.isEmpty {
                        Button("Export story image", systemImage: "photo", action: { export(story) })
                    }
                    Toggle("Autoplay soundtracks", isOn: $playStorySoundtracks)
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
                playingStories = false
                resetPlayback()
                index = 0
                recap = imported
            } catch {
                notice = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: exportedStory, contentType: .png, defaultFilename: exportName) { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .task {
            guard recap == nil else { return }
            do { recap = try WrappedRecap.restore() }
            catch { notice = error.localizedDescription }
        }
        .task(id: StoryClock(index: index, enabled: playingStories && phase == .active && timedStory)) {
            guard playingStories, phase == .active, timedStory, let story else { return }
            storyStartedAt = ProcessInfo.processInfo.systemUptime
            try? await Task.sleep(for: .seconds(max(0, story.duration - storyElapsed)))
            guard !Task.isCancelled, playingStories, phase == .active else { return }
            storyElapsed = story.duration
            storyStartedAt = nil
            if let recap, index + 1 < recap.stories.count {
                move(1)
            } else {
                playingStories = false
                pauseStoryAudio()
            }
        }
        .task(id: soundtrack) {
            if let soundtrack { await playSoundtrack(soundtrack) }
        }
        .task(id: ownsSpotifySoundtrack ? session.request : nil) {
            if ownsSpotifySoundtrack { await session.load(session.request) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item === player?.currentItem {
                playingPreview = false
            }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active {
                pauseStoryClock()
                pauseStoryAudio()
            }
        }
        .onChange(of: playStorySoundtracks) { _, enabled in
            if enabled, playingStories { startStoryAudio() }
            if !enabled { pauseStoryAudio() }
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

    private var timedStory: Bool {
        guard let story else { return false }
        return story.summaryCards.isEmpty && artistPack == nil && story.timeMachine == nil && story.genres == nil &&
            !story.hasListeningPlaceScene && story.videoURL == nil &&
            (story.quiz == nil || answer != nil)
    }

    private var navigation: some View {
        VStack(spacing: 2) {
            if timedStory, let story {
                TimelineView(.animation(minimumInterval: 1 / 15, paused: storyStartedAt == nil)) { _ in
                    let running = storyStartedAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
                    ProgressView(value: min(story.duration, storyElapsed + running), total: story.duration)
                        .tint(color(story.accent) ?? LyssnaColor.accent)
                        .accessibilityLabel("Story progress")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
            HStack {
                Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel("Previous story")
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(index == 0)
                Spacer()
                Text("\(index + 1) of \(recap?.stories.count ?? 1)").font(.footnote.monospacedDigit())
                Button(action: toggleStories) {
                    Image(systemName: playingStories ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel(playingStories ? "Pause stories" : "Play stories")
                Spacer()
                Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel("Next story")
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(index + 1 >= (recap?.stories.count ?? 0))
            }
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
        let destination = index + step
        guard let recap, recap.stories.indices.contains(destination) else { return }
        let next = recap.stories[destination]
        let following = recap.stories.dropFirst(destination + 1).first
        let continuingGroup = playingStories && playStorySoundtracks && story?.audioGroup?.isEmpty == false &&
            story?.audioGroup == next.audioGroup && next.quiz == nil && next.timeMachine == nil && next.genres == nil &&
            !next.hasListeningPlaceScene && next.videoURL == nil && WrappedArtistPack(story: next, next: following) == nil
        let nextClip = recap.campaignClip(at: destination)
        let continueSoundtrack = continuingGroup && ownsSpotifySoundtrack && nextClip == nil &&
            soundtrack == recap.soundtrack(at: destination)
        let continuePreview = continuingGroup && playingPreview && nextClip != nil &&
            (player?.currentItem?.asset as? AVURLAsset)?.url == nextClip
        resetPlayback(keepAudio: continueSoundtrack || continuePreview)
        index = destination
        if playingStories { startStoryAudio() }
    }

    private func toggleStories() {
        if playingStories {
            pauseStoryClock()
            pauseStoryAudio()
        } else {
            if let story, storyElapsed >= story.duration { storyElapsed = 0 }
            playingStories = true
            startStoryAudio()
        }
    }

    private func pauseStoryClock() {
        if let start = storyStartedAt { storyElapsed += ProcessInfo.processInfo.systemUptime - start }
        storyStartedAt = nil
        playingStories = false
    }

    private func startStoryAudio() {
        guard playStorySoundtracks, phase == .active, soundtrack == nil, !playingPreview, artistPack == nil,
              let story, story.genres == nil, !story.hasListeningPlaceScene, story.videoURL == nil,
              story.quiz == nil || answer != nil else { return }
        if let timeline = story.timeMachine {
            if let selected = selectedYear(in: timeline).song { playStoryTrack(selected) }
            return
        }
        if story.quiz == nil, let clip = recap?.campaignClip(at: index) {
            togglePreview(clip)
            return
        }
        let track = story.quiz?.revealSong ?? recap?.soundtrack(at: index)
        if let track, track.link != nil, playback.playTrack != nil {
            soundtrack = track
        } else {
            let preview = story.quiz.flatMap { WrappedRecap.media($0.revealSong?.preview ?? $0.revealAudioURL) }
            if let url = preview ?? story.preview { togglePreview(url) }
        }
    }

    private func pauseStoryAudio() {
        stopSoundtrack()
        player?.pause()
        playingPreview = false
    }

    private func resetPlayback(keepAudio: Bool = false) {
        if !keepAudio {
            pauseStoryAudio()
            player = nil
        }
        answer = nil
        yearIndex = 0
        storyElapsed = 0
        storyStartedAt = nil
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
            if let timeline = story.timeMachine {
                let year = selectedYear(in: timeline)
                lines(Array(timeline.introduction(for: yearIndex).prefix(8)))
                Text(year.year).font(.system(size: 52, weight: .heavy))
                if !year.text.isEmpty { Text(year.text).font(.title2) }
                if let song = year.song {
                    Text([song.title, song.artists].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 19, weight: .medium))
                }
            } else if let genres = story.genres {
                lines([genres.heading])
                ForEach(Array(genres.picks.prefix(8).enumerated()), id: \.offset) { _, pick in
                    Text(pick.label).font(.title2.weight(.semibold))
                }
            } else if let ranking = story.ranking {
                lines(Array(ranking.introduction.prefix(8)))
                rankedEntries(ranking.entries.prefix(5), interactive: false)
            } else {
                lines(Array((story.lines ?? []).prefix(8)))
            }
            if story.timeMachine == nil, story.ranking == nil, story.genres == nil, let tracks = story.songs {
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
        exportImage(snapshot, named: "Wrapped Story")
    }

    @MainActor private func exportImage(_ snapshot: some View, named name: String) {
        let renderer = ImageRenderer(content: snapshot.environment(\.dynamicTypeSize, .large))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else {
            notice = "Couldn’t export this story."
            return
        }
        exportName = name
        exportedStory = LyssnaFile(data)
        exporting = true
    }

    @ViewBuilder private func storyContent(_ story: WrappedRecap.Story) -> some View {
        if story.summaryCards.isEmpty {
            ordinaryStoryContent(story)
        } else {
            let background = color(story.background) ?? LyssnaColor.panel
            let accent = color(story.accent) ?? LyssnaColor.accent
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(story.summaryCards.enumerated()), id: \.offset) { _, card in
                        WrappedSummaryCard(card: card, background: background, accent: accent) { snapshot in
                            exportImage(snapshot, named: card.title)
                        }
                        .containerRelativeFrame(.horizontal, alignment: .leading)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .accessibilityLabel("Wrapped summary cards")
        }
    }

    private func ordinaryStoryContent(_ story: WrappedRecap.Story) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if let label = story.label, !label.isEmpty {
                Text(label).font(.largeTitle.weight(.heavy)).accessibilityAddTraits(.isHeader)
            }
            if story.hasListeningPlaceScene {
                WrappedListeningPlace(panorama: story.listeningPlacePanorama, video: story.videoURL,
                                      tracks: story.listeningPlaceTracks, playingURI: soundtrack?.uri,
                                      onFocus: playStoryTrack)
                    .frame(height: 290)
            } else if let video = story.videoURL {
                WrappedVideoPlayer(url: video).aspectRatio(16 / 9, contentMode: .fit)
            } else if story.timeMachine == nil, story.ranking == nil, artistPack == nil, let artwork = story.artwork {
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
            if let timeline = story.timeMachine {
                lines(timeline.introduction(for: yearIndex))
                yearTimeline(timeline, accent: color(story.accent) ?? LyssnaColor.accent)
            } else if let genres = story.genres {
                lines([genres.heading])
                WrappedGenrePicks(picks: genres.picks, playingURI: soundtrack?.uri,
                                  canPlaySpotify: playback.playTrack != nil, onPick: playStoryTrack)
            } else if let ranking = story.ranking, artistPack == nil, !story.hasListeningPlaceScene {
                lines(ranking.introduction)
                rankedEntries(ranking.entries.prefix(30), interactive: true)
            } else {
                lines(story.lines)
            }
            lines(story.tiers)
            if let quiz = story.quiz { quizContent(quiz) }
            if let artistPack {
                WrappedArtistDeck(pack: artistPack, onPick: playStoryTrack,
                                  onAdvance: index + 1 < (recap?.stories.count ?? 0) ? { move(1) } : nil)
            } else if !story.artistCards.isEmpty {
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
            if !story.hasListeningPlaceScene, story.timeMachine == nil, story.genres == nil, artistPack == nil {
                if story.ranking == nil { tracks(story.songs ?? story.scene?.tracks ?? []) }
                if story.quiz == nil, story.videoURL == nil, recap?.campaignClip(at: index) == nil,
                   let track = recap?.soundtrack(at: index) { soundtrackButton(track) }
            }
            if story.timeMachine == nil, story.genres == nil, artistPack == nil,
               let audio = recap?.campaignClip(at: index) ?? story.preview {
                Button(playingPreview ? "Pause preview" : "Play preview", systemImage: playingPreview ? "pause" : "play") {
                    togglePreview(audio)
                }
                .buttonStyle(.borderedProminent)
            }
            if let save = story.save, let link = save.uri.spotifyCatalogLink(kind: "playlist") {
                WrappedPlaylistSave(playlist: save, link: link, playback: playback)
                    .id(save.uri)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
        .tint(color(story.accent) ?? LyssnaColor.accent)
    }

    private func rankedEntries(_ entries: ArraySlice<WrappedRecap.Ranking.Entry>, interactive: Bool) -> some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            let active = soundtrack != nil && soundtrack?.uri == entry.song?.uri
            let content = HStack(alignment: .top, spacing: 12) {
                Text("#\(entry.rank)").font(.callout.weight(.bold).monospacedDigit())
                    .frame(minWidth: 32, alignment: .leading)
                if interactive, let artwork = WrappedRecap.media(entry.artwork) {
                    image(artwork, alt: nil).frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.headline)
                    if let subtitle = entry.subtitle { Text(subtitle).font(.subheadline) }
                    if let note = entry.note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if interactive, let song = entry.song,
               (song.link != nil && playback.playTrack != nil) || WrappedRecap.media(song.preview) != nil {
                Button {
                    if active { stopSoundtrack() }
                    else { playStoryTrack(song) }
                } label: {
                    HStack {
                        content
                        Image(systemName: active ? "stop.fill" : "play.fill").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(active ? "Stops soundtrack" : "Plays soundtrack")
            } else {
                content
            }
        }
    }

    private func selectedYear(in timeline: WrappedRecap.TimeMachine) -> WrappedRecap.TimeMachine.Entry {
        timeline.entries[timeline.entries.indices.contains(yearIndex) ? yearIndex : 0]
    }

    private func yearTimeline(_ timeline: WrappedRecap.TimeMachine, accent: Color) -> some View {
        let year = selectedYear(in: timeline)
        return VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(timeline.entries.indices, id: \.self) { index in
                        Button {
                            yearIndex = index
                            playStoryTrack(timeline.entries[index].song)
                        } label: {
                            Text(timeline.entries[index].year)
                                .font(.callout.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .background(yearIndex == index ? accent.opacity(0.32) : Color.white.opacity(0.1), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(yearIndex == index ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityLabel("Listening years")
            Text(year.year)
                .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                .foregroundStyle(accent)
                .accessibilityAddTraits(.isHeader)
            if let artwork = WrappedRecap.media(year.image) {
                image(artwork, alt: nil).frame(maxHeight: 240)
            }
            if let song = year.song {
                tracks([song])
                soundtrackButton(song)
            }
            if !year.text.isEmpty { Text(year.text).font(.title3) }
        }
    }

    private func playStoryTrack(_ track: WrappedRecap.Track?) {
        if let track, soundtrack?.uri == track.uri { return }
        stopSoundtrack()
        player?.pause()
        playingPreview = false
        guard let track else { return }
        if track.link != nil, playback.playTrack != nil {
            soundtrack = track
        } else if let preview = WrappedRecap.media(track.preview) {
            togglePreview(preview)
        }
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
                        if let url = WrappedRecap.media(card.image?.url) {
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
                    if playingStories {
                        startStoryAudio()
                    } else if let url = WrappedRecap.media(quiz.revealSong?.preview ?? quiz.revealAudioURL) {
                        togglePreview(url)
                    }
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
                if let song = quiz.revealSong {
                    tracks([song])
                    soundtrackButton(song)
                }
            }
        }
    }

    private func togglePreview(_ url: URL) {
        if playingPreview {
            player?.pause()
            playingPreview = false
        } else {
            stopSoundtrack()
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

    @ViewBuilder private func soundtrackButton(_ track: WrappedRecap.Track) -> some View {
        if track.link != nil, playback.playTrack != nil {
            let active = soundtrack?.uri == track.uri
            Button(active ? "Stop soundtrack" : "Play \(track.title) in Spotify", systemImage: active ? "stop.fill" : "music.note") {
                if active {
                    stopSoundtrack()
                } else {
                    player?.pause()
                    playingPreview = false
                    soundtrack = track
                }
            }
            .buttonStyle(.bordered)
            .disabled(soundtrack != nil && (!active || !soundtrackStarted))
        }
    }

    @MainActor private func playSoundtrack(_ track: WrappedRecap.Track) async {
        let previousID = playback.hostPlaybackID
        let wasPlayingTrack = playback.playing && playback.song?.uri == track.uri
        guard playback.playTrack?(track.uri) == true else {
            soundtrack = nil
            notice = "Spotify couldn’t start the soundtrack."
            return
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        var confirmed = false
        while !Task.isCancelled, clock.now < deadline {
            if playback.song?.uri == track.uri, playback.playing,
               !wasPlayingTrack || playback.hostPlaybackID == nil || playback.hostPlaybackID != previousID {
                confirmed = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, soundtrack == track else { return }
        guard confirmed else {
            soundtrack = nil
            notice = "Spotify didn’t start the soundtrack."
            return
        }
        soundtrackStarted = true
        soundtrackPlaybackID = playback.hostPlaybackID
        let duration = playback.song?.duration ?? 0
        let requested = max(0, (track.startMs ?? 0) / 1_000)
        let cue = duration > 0 ? min(requested, max(0, duration - 5)) : requested
        let cueDeadline = clock.now + .milliseconds(600)
        while !Task.isCancelled, ownsSpotifySoundtrack, session.timedLyrics(for: track.uri) == nil,
              clock.now < cueDeadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled, soundtrack == track else { return }
        guard ownsSpotifySoundtrack, playback.playing else {
            stopSoundtrack()
            return
        }
        let start = soundtrackCue(cue, trackURI: track.uri, duration: duration)
        let end = duration > 0 ? min(start + 30, max(start, duration - 0.6)) : start + 30
        let reachedCue = playback.seek(start) || start == 0
        var loop = reachedCue && end - start > 1
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, soundtrack == track else { return }
            guard ownsSpotifySoundtrack, playback.playing else {
                if playingStories { pauseStoryClock() }
                stopSoundtrack()
                return
            }
            if loop, playback.elapsed >= end { loop = playback.seek(start) }
        }
    }

    private func soundtrackCue(_ cue: TimeInterval, trackURI: String, duration: TimeInterval) -> TimeInterval {
        guard let document = session.timedLyrics(for: trackURI), !document.estimated else { return cue }
        let offset = session.offset + document.offset
        let position = cue - offset
        var previousEnd: TimeInterval = 0
        var nextStart = TimeInterval.infinity
        for line in document.lines where !line.backing && WrappedSoundtrackCaptions.isVocal(line) {
            let end = line.vocalEnd
            if line.start <= position && position < end { return cue }
            if end <= position { previousEnd = max(previousEnd, end) }
            if line.start > position { nextStart = min(nextStart, line.start) }
        }
        let adjusted = nextStart + offset
        guard nextStart - previousEnd >= 2.5, adjusted.isFinite, adjusted >= cue,
              duration <= 0 || adjusted <= duration - 5 else { return cue }
        return adjusted
    }

    private var ownsSpotifySoundtrack: Bool {
        soundtrackStarted && playback.song?.uri == soundtrack?.uri &&
            (soundtrackPlaybackID == nil || soundtrackPlaybackID == playback.hostPlaybackID)
    }

    private func stopSoundtrack() {
        if ownsSpotifySoundtrack, playback.playing { playback.command(.toggle) }
        soundtrack = nil
        soundtrackStarted = false
        soundtrackPlaybackID = nil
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

private struct WrappedGenrePicks: View {
    let picks: [WrappedRecap.Genres.Pick]
    let playingURI: String?
    let canPlaySpotify: Bool
    let onPick: (WrappedRecap.Track) -> Void

    @State private var selected: Int?
    @State private var turns: [Int: Int] = [:]
    @State private var lastPickedURI: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(picks.enumerated()), id: \.offset) { index, pick in
                let songs = pick.songs.filter {
                    (canPlaySpotify && $0.link != nil) || WrappedRecap.media($0.preview) != nil
                }
                Button {
                    choose(index, songs: songs)
                } label: {
                    Label(pick.label, systemImage: selected == index ? "waveform" : "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(songs.isEmpty)
                .accessibilityAddTraits(selected == index ? .isSelected : [])
            }
            Text("Tap a genre to hear it").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func choose(_ index: Int, songs: [WrappedRecap.Track]) {
        guard !songs.isEmpty else { return }
        let start = turns[index, default: 0] % songs.count
        let previous = playingURI ?? lastPickedURI
        let offset = (0..<songs.count).first { songs[(start + $0) % songs.count].uri != previous } ?? 0
        let position = (start + offset) % songs.count
        let track = songs[position]
        turns[index] = position + 1
        selected = index
        lastPickedURI = track.uri
        onPick(track)
    }
}

private struct WrappedSoundtrackCaptions: View {
    let session: LyssnaSession
    let track: WrappedRecap.Track
    let accent: Color
    let onStop: () -> Void
    @Environment(\.lyssnaReduceMotion) private var reduceMotion

    var body: some View {
        let settings = session.preferences.values
        VStack(alignment: .leading, spacing: 10) {
            if session.timedLyrics(for: track.uri) != nil, let document = session.lyricsForDisplay(settings) {
                let lines = document.lines.filter(Self.isVocal)
                LyricPlaybackTimeline(playing: session.playback.playing, framesPerSecond: settings.animationFrameRate) { frame in
                    let position = session.playback.time(at: frame) - session.offset - document.offset
                    if let line = lines.last(where: { !$0.backing && $0.start <= position && position < $0.vocalEnd })
                        ?? lines.last(where: { $0.start <= position && position < $0.vocalEnd }) {
                        caption(line, time: LyricAnimationTime(position: position, frame: frame),
                                document: document, settings: settings)
                            .id(line.id)
                    }
                }
            }
            HStack(spacing: 10) {
                if let artwork = WrappedRecap.media(track.image) {
                    AsyncImage(url: artwork) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.white.opacity(0.08)
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(.rect(cornerRadius: 6))
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let artists = track.artists, !artists.isEmpty {
                        Text(artists).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button(action: onStop) {
                    Image(systemName: "stop.fill").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop soundtrack")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .foregroundStyle(LyssnaColor.paper)
        .background(LyssnaColor.ink)
    }

    static func isVocal(_ line: LyricLine) -> Bool {
        line.text.contains { $0.isLetter || $0.isNumber } &&
            line.text.firstMatch(of: #/^\s*[\[(]\s*(?:instrumental(?: break)?|interlude|music)\s*[\])]\s*$/#.ignoresCase()) == nil
    }

    private func caption(_ line: LyricLine, time: LyricAnimationTime, document: LyricDocument,
                         settings: LyssnaSettings) -> some View {
        let size: CGFloat = 22
        let font = settings.font.sized(size, weight: .bold)
        let tint = settings.showSingerColors ? LyssnaColor.singer(line.singer) : accent
        let style = LyricAnimatorStyle(values: settings.activeMotion, legacy: settings.animatorPreset == .legacy,
                                       simple: settings.simpleLyrics, reduceMotion: reduceMotion, strength: 0.35)
        return VStack(alignment: .leading, spacing: 4) {
            if !line.words.isEmpty {
                TimedLine(words: line.words, time: time, font: font, em: size, accent: tint,
                          alignment: .leading, highlight: settings.effects.contains(.highlighter),
                          style: style, estimated: document.estimated, markerRGB: settings.markerRGB, lineLimit: 3)
                    .accessibilityElement()
                    .accessibilityLabel(line.text)
            } else {
                Text(line.text).font(font).lineLimit(3)
            }
            if settings.effects.contains(.romanization), !line.romanization.isEmpty {
                Text(line.romanization).font(.caption).lineLimit(1)
            }
            if settings.effects.contains(.translations), !line.translation.isEmpty {
                Text(line.translation).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

private struct WrappedPlaylistSave: View {
    let playlist: WrappedRecap.Playlist
    let link: URL
    let playback: Playback
    @Environment(\.scenePhase) private var phase
    @State private var state = LibraryState.checking
    @State private var saving = false

    private enum LibraryState: Int {
        case unavailable, available, saved, failed, checking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Link(destination: link) {
                Label(playlist.name ?? "Open playlist in Spotify", systemImage: "music.note.list")
            }
            switch state {
            case .checking:
                if playback.wrappedPlaylistLibrary != nil { ProgressView("Checking your library") }
            case .available, .failed:
                Button(playlist.label ?? "Add to Your Library", systemImage: "plus") { saving = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving)
                if saving { ProgressView("Saving playlist") }
                if state == .failed, !saving {
                    Text("Spotify couldn’t confirm the save.").font(.footnote).foregroundStyle(.secondary)
                }
            case .saved:
                Label("Saved to Your Library", systemImage: "checkmark")
            case .unavailable:
                EmptyView()
            }
        }
        .task(id: phase) {
            guard phase == .active, !saving else { return }
            let result = await updateLibrary(save: false)
            guard !Task.isCancelled, !saving else { return }
            state = result
        }
        .task(id: saving) {
            guard saving else { return }
            let result = await updateLibrary(save: true)
            guard !Task.isCancelled else { return }
            state = result == .unavailable ? .failed : result
            saving = false
        }
    }

    @MainActor
    private func updateLibrary(save: Bool) async -> LibraryState {
        guard let library = playback.wrappedPlaylistLibrary else { return .unavailable }
        return await withCheckedContinuation { continuation in
            if !library(playlist.uri, save, { continuation.resume(returning: LibraryState(rawValue: $0) ?? .unavailable) }) {
                continuation.resume(returning: .unavailable)
            }
        }
    }
}

private struct WrappedListeningPlace: View {
    let panorama: URL?
    let video: URL?
    let tracks: [WrappedRecap.Track]
    let playingURI: String?
    let onFocus: (WrappedRecap.Track?) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @GestureState private var translation: CGSize = .zero
    @State private var camera = CGPoint.zero
    @State private var focusedURI: String?
    @State private var still: UIImage?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let look = panned(from: camera, by: translation, in: size)
            ZStack {
                Color.black
                backdrop
                    .frame(width: size.width * 1.42, height: size.height * 1.42)
                    .clipped()
                    .offset(x: look.x * size.width * 0.20, y: look.y * size.height * 0.20)
                    .accessibilityHidden(true)
                LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                ForEach(Array(tracks.enumerated()), id: \.element.uri) { index, track in
                    let anchor = point(for: index)
                    let x = (anchor.x + 0.24 * look.x) * size.width
                    let y = (anchor.y + 0.24 * look.y) * size.height
                    Button {
                        center(index)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: playingURI == track.uri ? "waveform" : "play.fill")
                            Text(track.title).lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 8)
                        .background(.black.opacity(0.74), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .frame(width: min(156, size.width * 0.44))
                    .position(x: min(size.width * 0.76, max(size.width * 0.24, x)),
                              y: min(size.height - 24, max(24, y)))
                    .accessibilityLabel("Play \(track.title)")
                    .accessibilityAddTraits(playingURI == track.uri ? .isSelected : [])
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(.rect(cornerRadius: 12))
            .contentShape(.rect)
            .simultaneousGesture(DragGesture(minimumDistance: 9)
                .updating($translation) { gesture, offset, _ in offset = gesture.translation }
                .onEnded { gesture in
                    camera = panned(from: camera, by: gesture.translation, in: size)
                    updateFocus()
                })
        }
        .task(id: panorama) {
            still = panorama.flatMap { $0.isFileURL ? UIImage(contentsOfFile: $0.path) : nil }
        }
    }

    private var backdrop: some View {
        ZStack {
            if let still {
                Image(uiImage: still).resizable().scaledToFill()
            } else if let panorama, !panorama.isFileURL {
                AsyncImage(url: panorama) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.black
                }
            }
            if let video, !reduceMotion || panorama == nil {
                ArtworkLoop(url: video, playing: phase == .active && !reduceMotion, followsArtworkPreference: false)
                    .allowsHitTesting(false)
            }
        }
    }

    private func point(for index: Int) -> CGPoint {
        index == 0 ? CGPoint(x: 0.28, y: 0.54) : CGPoint(x: 0.72, y: 0.67)
    }

    private func panned(from origin: CGPoint, by offset: CGSize, in size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(-1, origin.x + offset.width / max(1, size.width * 0.32))),
                y: min(1, max(-1, origin.y + offset.height / max(1, size.height * 0.32))))
    }

    private func center(_ index: Int) {
        let anchor = point(for: index)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            camera = CGPoint(x: (0.5 - anchor.x) / 0.24, y: (0.5 - anchor.y) / 0.24)
        }
        let track = tracks[index]
        focusedURI = track.uri
        onFocus(track)
    }

    private func updateFocus() {
        var nearest: WrappedRecap.Track?
        var nearestDistance = CGFloat.infinity
        for (index, track) in tracks.enumerated() {
            let anchor = point(for: index)
            let x: CGFloat = (anchor.x + 0.24 * camera.x - 0.5) / 0.14
            let y: CGFloat = (anchor.y + 0.24 * camera.y - 0.5) / 0.18
            let distance = (x * x + y * y).squareRoot()
            let threshold: CGFloat = track.uri == focusedURI ? 1.12 : 0.9
            if distance <= threshold, distance < nearestDistance {
                nearestDistance = distance
                nearest = track
            }
        }
        guard nearest?.uri != focusedURI else { return }
        focusedURI = nearest?.uri
        onFocus(nearest)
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
