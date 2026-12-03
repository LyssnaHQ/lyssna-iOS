import SwiftUI

enum LyssnaScreen {
    case lyrics, settings
}

private enum StageSheet: String, Identifiable {
    case settings, files, creator, track

    var id: Self { self }
}

struct LyssnaRoot: View {
    let session: LyssnaSession
    var initialScreen: LyssnaScreen = .lyrics
    var onClose: (() -> Void)?
    var onFloat: (() -> Void)?
    var modeOverride: StageMode?
    var hostActions: [HostAction: () -> Void]

    @ObservedObject private var preferences: LyssnaPreferences
    @State private var sheet: StageSheet?

    init(session: LyssnaSession, initialScreen: LyssnaScreen = .lyrics,
         onClose: (() -> Void)? = nil, onFloat: (() -> Void)? = nil, modeOverride: StageMode? = nil,
         hostActions: [HostAction: () -> Void] = [:]) {
        self.session = session
        self.initialScreen = initialScreen
        self.onClose = onClose
        self.onFloat = onFloat
        self.modeOverride = modeOverride
        self.hostActions = hostActions
        _preferences = ObservedObject(wrappedValue: session.preferences)
    }

    var body: some View {
        Group {
            switch initialScreen {
            case .lyrics:
                StageView(session: session, preferences: preferences, show: { sheet = $0 }, close: onClose,
                          float: onFloat, modeOverride: modeOverride)
                    .sheet(item: $sheet) { sheet in
                        switch sheet {
                        case .settings: SettingsScreen(session: session)
                        case .files: LyricFilesScreen(session: session)
                        case .creator: CreatorSheet(session: session)
                        case .track: TrackScreen(session: session, hostActions: hostActions)
                        }
                    }
            case .settings:
                SettingsScreen(session: session, onClose: onClose)
            }
        }
        .preferredColorScheme(.dark)
        .tint(LyssnaColor.mint)
        .task(id: session.request) { [request = session.request] in
            if initialScreen == .lyrics { await session.load(request) }
        }
        .task(id: MotionRequest(song: session.playback.song, enabled: preferences.values.background == .motionCover)) {
            if initialScreen == .lyrics, preferences.values.background == .motionCover, let song = session.playback.song {
                await session.loadMotionCover(for: song)
            }
        }
    }

    private struct MotionRequest: Equatable {
        var song: Song?
        var enabled: Bool
    }
}

struct CreatorSheet: View {
    let session: LyssnaSession

    var body: some View {
        if #available(iOS 18.0, *) {
            creator.presentationSizing(.page)
        } else {
            creator
        }
    }

    private var creator: some View {
        CreatorScreen(session: session).tint(LyssnaColor.mint)
    }
}

private struct StageView: View {
    let session: LyssnaSession
    @ObservedObject var preferences: LyssnaPreferences
    let show: (StageSheet) -> Void
    var close: (() -> Void)?
    var float: (() -> Void)?
    var modeOverride: StageMode?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.supportsMultipleWindows) private var separateWindow
    @Environment(\.openWindow) private var openWindow
    @State private var focus = CGPoint(x: 0.52, y: 0.37)
    @State private var dragOffset = CGSize.zero
    @State private var translation: LyricTranslationRequest?
    @State private var translationNotice: String?
    @State private var showSync = false
    @GestureState private var dragging = CGSize.zero

    private var settings: LyssnaSettings { preferences.values }
    private var mode: StageMode { modeOverride ?? settings.mode }
    private var song: Song? { session.playback.song }

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 720 && bounds.size.height >= 410 && mode != .cinema
            let side = bounds.size.width < 450 ? 17.0 : 30.0
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, side)
                    .padding(.vertical, 6)
                if mode == .floating {
                    floating(in: bounds.size)
                } else if wide {
                    wideLayout(side: side, size: bounds.size)
                } else {
                    compactLayout(side: side, height: bounds.size.height)
                }
            }
            .coordinateSpace(name: "stage")
            .simultaneousGesture(DragGesture(minimumDistance: 7, coordinateSpace: .named("stage")).onChanged { drag in
                guard settings.effects.contains(.gravity), bounds.size.width > 0, bounds.size.height > 0 else { return }
                focus = CGPoint(x: min(max(drag.location.x / bounds.size.width, 0), 1),
                                y: min(max(drag.location.y / bounds.size.height, 0), 1))
            }, including: settings.effects.contains(.gravity) ? .all : .none)
        }
        .background {
            StageBackdrop(song: song, background: settings.background, motionCover: session.motionCover,
                          gravity: settings.effects.contains(.gravity), focus: focus,
                          brightness: settings.backgroundBrightness, extraBlur: settings.backgroundBlur)
                .overlay(alignment: .bottom) {
                    if settings.effects.contains(.pulse), settings.pulseOpacity > 0, !reduceMotion, let document = session.document {
                        LyricPulse(playback: session.playback, lines: document.lines,
                                   offset: session.offset + document.offset, opacity: settings.pulseOpacity)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .foregroundStyle(LyssnaColor.paper)
        .modifier(LyricTranslationModifier(request: translation, completed: finishTranslation))
        .onChange(of: song?.uri) { _, _ in
            translation = nil
            showSync = false
        }
        .alert("Translation", isPresented: present($translationNotice), actions: {
            Button("OK", role: .cancel) { translationNotice = nil }
        }, message: { Text(translationNotice ?? "") })
    }

    private var header: some View {
        HStack(spacing: 11) {
            if let close {
                GlassIcon(icon: "chevron.down", label: "Close Lyssna", glass: settings.glass, action: close)
            }
            HStack(spacing: 8) {
                Group {
                    if let microphone = LyssnaBrand.microphone {
                        Image(uiImage: microphone).renderingMode(.template)
                            .resizable().scaledToFit().frame(width: 20, height: 20)
                    } else {
                        Image(systemName: "mic.fill")
                    }
                }
                .foregroundStyle(.white.opacity(0.76))
                .accessibilityHidden(true)
                Text("Lyrics")
                    .font(settings.interfaceFont.styled(.title2, size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 2)
            if modeOverride == nil { layoutMenu }
            if let song, session.lyricsForDisplay(settings).map({ !$0.instrumental && $0.timing != .text }) == true {
                GlassIcon(icon: "metronome", label: "Adjust lyrics timing", glass: settings.glass,
                          selected: (settings.songOffsets[song.uri] ?? 0) != 0) { showSync.toggle() }
                    .popover(isPresented: $showSync, arrowEdge: .top) {
                        SongSyncPanel(preferences: preferences, song: song)
                            .presentationCompactAdaptation(.popover)
                    }
            }
            stageMenu
        }
    }

    private var layoutMenu: some View {
        Menu {
            ForEach(StageMode.allCases) { mode in
                Button {
                    if mode == .floating, let float { float() }
                    else { preferences.values.mode = mode }
                } label: {
                    Label(mode.title, systemImage: settings.mode == mode ? "checkmark" : mode.icon)
                }
            }
            if session.preview && separateWindow {
                Button("Open Cinema window", systemImage: "macwindow.badge.plus") { openWindow(id: "lyssna-cinema") }
            }
        } label: {
            menuIcon(settings.mode.icon)
        }
        .accessibilityLabel("Lyrics layout")
    }

    private var stageMenu: some View {
        Menu {
            Section {
                Button("Track details", systemImage: "music.note") { show(.track) }
                    .disabled(song == nil)
                Button("Load lyrics", systemImage: "doc.badge.plus") { show(.files) }
                Button("TTML Creator", systemImage: "pencil.and.waveform") { show(.creator) }
                    .disabled(song == nil)
            }
            Section {
                if let song {
                    Menu("Lyric source", systemImage: "square.stack") {
                        Button("Automatic", systemImage: settings.preferredSources[song.uri] == nil ? "checkmark" : "list.bullet") {
                            preferences.values.preferredSources.removeValue(forKey: song.uri)
                        }
                        ForEach(settings.sourceOrder.filter { !settings.disabledSources.contains($0) }) { source in
                            Button(source.title, systemImage: settings.preferredSources[song.uri] == source ? "checkmark" : "text.quote") {
                                preferences.values.preferredSources[song.uri] = source
                            }
                        }
                    }
                    Button("Reload lyrics", systemImage: "arrow.clockwise") { session.reload() }
                }
                Button("Lyssna settings", systemImage: "slider.horizontal.3") { show(.settings) }
            }
        } label: {
            menuIcon("ellipsis")
        }
        .accessibilityLabel("Lyrics menu")
    }

    private func menuIcon(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(LyssnaColor.paper)
            .frame(width: 44, height: 44)
            .glassSurface(settings.glass, active: true, radius: 22)
    }

    private func compactLayout(side: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 4) {
            if let song, mode != .cinema || height > 560 {
                HStack(spacing: 11) {
                    if settings.showArtwork { CoverArt(song: song, radius: 9).frame(width: 42, height: 42) }
                    songLabel(song, expanded: false)
                    Spacer(minLength: 0)
                    effects
                }
                .padding(.horizontal, side + 2)
                .padding(.vertical, 8)
            }
            reader
                .padding(.horizontal, mode == .cinema ? side * 1.4 : side)
                .frame(maxWidth: mode == .cinema ? 780 : 860)
            if song != nil {
                upcoming.padding(.horizontal, side)
                credits
                    .padding(.horizontal, side + 2)
                StageTransport(playback: session.playback, glass: settings.glass, compact: height < 480,
                               action: { show(.track) })
                    .padding(.horizontal, side)
                    .padding(.bottom, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func wideLayout(side: CGFloat, size: CGSize) -> some View {
        HStack(spacing: side) {
            if !settings.artworkOnRight {
                sidebar(size: size)
                Rectangle().fill(.white.opacity(0.13)).frame(width: 1)
            }
            VStack(alignment: .leading, spacing: 7) {
                reader
                credits
            }
            if settings.artworkOnRight {
                Rectangle().fill(.white.opacity(0.13)).frame(width: 1)
                sidebar(size: size)
            }
        }
        .padding(.horizontal, side)
        .padding(.bottom, 10)
        .frame(maxWidth: 1_220)
        .frame(maxWidth: .infinity)
    }

    private func sidebar(size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let song {
                Spacer(minLength: 0)
                if settings.showArtwork {
                    CoverArt(song: song, radius: 27)
                        .frame(width: min(size.width * 0.26, size.height * 0.34, 330))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                songLabel(song, expanded: true)
                effects
                Spacer(minLength: 0)
                upcoming
                StageTransport(playback: session.playback, glass: settings.glass, compact: false,
                               action: { show(.track) })
            } else if settings.showArtwork {
                CoverArt(song: nil).frame(maxWidth: 270)
            }
        }
        .frame(width: min(size.width * (mode == .sidebar ? 0.43 : 0.33), 390))
    }

    @ViewBuilder private var upcoming: some View {
        if settings.showUpcoming, let song, song.duration > 35, let next = session.playback.queue.first {
            TimelineView(.animation(minimumInterval: 0.75, paused: !session.playback.playing)) { _ in
                if session.playback.elapsed >= song.duration - 30 {
                    Button { show(.track) } label: {
                        Label("Up next · \(next.displayName)", systemImage: "text.line.first.and.arrowtriangle.forward")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(LyssnaColor.paper.opacity(0.73))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var reader: some View {
        switch session.state {
        case .ready:
            if let document = session.lyricsForDisplay(settings) {
                LyricPlaybackTimeline(playing: session.playback.playing) { frame in
                    LyricReader(document: document, time: session.playback.time(at: frame) - session.offset - document.offset,
                                settings: settings, frame: frame, reviewing: session.reviewingLyrics(settings),
                                seek: session.playback.seekAction == nil ? nil : { time in
                                    session.playback.seek(time + session.offset + document.offset)
                                })
                }
                .id(song?.uri)
            }
        case .loading:
            ProgressView("Looking up lyrics").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noSong:
            ContentUnavailableView("Play a song", systemImage: "waveform", description: Text("Lyrics follow Spotify playback."))
        case .unavailable:
            ContentUnavailableView {
                Label("Lyrics unavailable", systemImage: "text.quote")
            } description: {
                Text("Load a file or try another source.")
            } actions: {
                Button("Load lyrics") { show(.files) }.buttonStyle(.bordered)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Lyrics couldn’t load", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { session.reload() }.buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder private var credits: some View {
        if let document = session.lyricsForDisplay(settings) {
            if settings.pinnedCredits || !(document.creditLinks ?? []).isEmpty {
                ScrollView {
                    LyricCredits(document: document, showsDetails: settings.pinnedCredits,
                                 showsWriters: settings.pinnedWriters)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 76)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
            } else {
                Button { show(.track) } label: {
                    Label(document.estimated ? "\(document.source.title) · \(document.timingTitle)" : document.source.title,
                          systemImage: "info.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 30)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var effects: some View {
        HStack(spacing: 5) {
            ForEach(LyricEffect.allCases.filter { settings.pinnedEffects.contains($0) }.prefix(3)) { effect in
                GlassIcon(icon: effect.icon, label: effect.rawValue, glass: settings.glass,
                          selected: settings.effects.contains(effect)) { toggle(effect) }
            }
            Menu {
                ForEach(LyricEffect.allCases) { effect in
                    Button(effect.rawValue, systemImage: settings.effects.contains(effect) ? "checkmark" : effect.icon) {
                        toggle(effect)
                    }
                }
                if #available(iOS 18.0, *), let document = session.document, let song,
                   document.lines.contains(where: { $0.translation.isEmpty }) {
                    Button(translation == nil ? "Translate missing lines" : "Translating…",
                           systemImage: "translate") {
                        translation = LyricTranslationRequest(songURI: song.uri, document: document,
                                                              language: Locale.autoupdatingCurrent.language)
                    }
                    .disabled(translation != nil)
                }
            } label: {
                menuIcon("sparkle")
            }
            .accessibilityLabel("Lyric effects")
        }
    }

    private func toggle(_ effect: LyricEffect) {
        if !preferences.values.effects.insert(effect).inserted {
            preferences.values.effects.remove(effect)
        }
    }

    private func finishTranslation(_ request: LyricTranslationRequest, _ result: Result<[UUID: String], Error>) {
        guard translation?.id == request.id else { return }
        translation = nil
        switch result {
        case .success(let translations) where !translations.isEmpty:
            preferences.values.effects.insert(.translations)
            session.applyTranslations(translations, to: request.document, songURI: request.songURI)
        case .success:
            translationNotice = "No missing lines could be translated."
        case .failure(let error):
            translationNotice = error.localizedDescription
        }
    }

    private func songLabel(_ song: Song, expanded: Bool) -> some View {
        Button { show(.track) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(settings.interfaceFont.styled(expanded ? .title : .subheadline, size: expanded ? 28 : 15, weight: .semibold))
                if !song.artist.isEmpty {
                    Text(song.artist)
                        .font(settings.interfaceFont.styled(expanded ? .body : .caption, size: expanded ? 17 : 12))
                        .foregroundStyle(LyssnaColor.paper.opacity(0.66))
                }
            }
            .lineLimit(expanded ? 2 : 1)
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Track details and sharing")
    }

    private func floating(in size: CGSize) -> some View {
        let width = min(max(1, size.width - 32), 360)
        let maxX = max(0, (size.width - width) / 2 - 12)
        let maxY = max(0, (size.height - 240) / 2 - 18)
        return ZStack {
            if let song, settings.showArtwork {
                CoverArt(song: song, radius: 44)
                    .frame(width: min(size.width * 0.70, size.height * 0.53))
                    .opacity(0.55)
            }
            LyricPanel(session: session, preferences: preferences, onOpen: { preferences.values.mode = .stage }) {
                Capsule()
                    .fill(LyssnaColor.paper.opacity(0.5))
                    .frame(width: 38, height: 5)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                    .gesture(DragGesture()
                        .updating($dragging) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            dragOffset = CGSize(width: min(max(dragOffset.width + value.translation.width, -maxX), maxX),
                                                height: min(max(dragOffset.height + value.translation.height, -maxY), maxY))
                        })
                    .accessibilityHidden(true)
            }
            .frame(width: width)
            .offset(x: min(max(dragOffset.width + dragging.width, -maxX), maxX),
                    y: min(max(dragOffset.height + dragging.height, -maxY), maxY))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SongSyncPanel: View {
    @ObservedObject var preferences: LyssnaPreferences
    let song: Song
    @Environment(\.dismiss) private var dismiss

    private var millisecondDelay: Int {
        Int(((preferences.values.songOffsets[song.uri] ?? 0) * 1_000).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Song timing").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
            }
            Text(song.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Text(String(format: "%+d ms", millisecondDelay))
                .font(.title2.monospacedDigit().weight(.semibold))
                .accessibilityLabel("Song delay")
                .accessibilityValue(Text(String(format: "%+d milliseconds", millisecondDelay)))
            HStack {
                Button("Earlier", systemImage: "minus") { nudge(-50) }
                    .disabled(millisecondDelay <= -10_000)
                Spacer()
                Button("Later", systemImage: "plus") { nudge(50) }
                    .disabled(millisecondDelay >= 10_000)
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Adjust by 50 milliseconds")
            Button("Reset song timing") { setDelay(0) }
                .disabled(millisecondDelay == 0)
        }
        .padding(16)
        .frame(idealWidth: 258)
        .tint(LyssnaColor.mint)
    }

    private func nudge(_ delta: Int) { setDelay(min(10_000, max(-10_000, millisecondDelay + delta))) }

    private func setDelay(_ milliseconds: Int) {
        if milliseconds == 0 { preferences.values.songOffsets.removeValue(forKey: song.uri) }
        else { preferences.values.songOffsets[song.uri] = Double(milliseconds) / 1_000 }
    }
}

struct LyricPanel<Handle: View>: View {
    let session: LyssnaSession
    @ObservedObject var preferences: LyssnaPreferences
    var onOpen: () -> Void
    @ViewBuilder var handle: () -> Handle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var captionSize = 20.0

    private var settings: LyssnaSettings { preferences.values }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            handle()
            HStack(spacing: 9) {
                if settings.showArtwork {
                    CoverArt(song: session.playback.song, radius: 7).frame(width: 33, height: 33)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.playback.song?.title ?? "Lyrics")
                        .font(settings.interfaceFont.styled(.subheadline, size: 15, weight: .semibold)).lineLimit(1)
                    if let artist = session.playback.song?.artist {
                        Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button(action: onOpen) { Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open lyrics")
            }
            caption
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            if let document = session.lyricsForDisplay(settings) {
                HStack(spacing: 8) {
                    Text(document.estimated ? "\(document.source.title) · \(document.timingTitle)" : document.source.title)
                        .font(.caption2).foregroundStyle(.secondary)
                    if let links = document.creditLinks, !links.isEmpty {
                        Menu("Credits", systemImage: "arrow.up.right") {
                            ForEach(links) { link in Link(link.name, destination: link.url) }
                        }
                        .font(.caption2)
                    }
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.bottom, 14)
        .glassSurface(settings.glass, radius: 25)
        .foregroundStyle(LyssnaColor.paper)
    }

    @ViewBuilder private var caption: some View {
        switch session.state {
        case .loading:
            ProgressView("Looking up lyrics").font(.callout)
        case .noSong:
            Text("Play a song to see lyrics").font(.callout)
        case .unavailable, .failed:
            Text("Lyrics unavailable").font(.callout)
        case .ready:
            if let document = session.lyricsForDisplay(settings) {
                if document.instrumental {
                    Text("Instrumental").font(.callout)
                } else {
                    LyricPlaybackTimeline(playing: session.playback.playing) { frame in
                        let time = session.playback.time(at: frame) - session.offset - document.offset
                        if let line = currentLine(in: document, time: time) {
                            captionLine(line, time: LyricAnimationTime(position: time, frame: frame),
                                        timed: document.timing != .text, estimated: document.estimated)
                                .id(line.id)
                        }
                    }
                }
            }
        }
    }

    private func currentLine(in document: LyricDocument, time: TimeInterval) -> LyricLine? {
        let lines = document.lines
        if document.timing == .text { return lines.first { !$0.backing } ?? lines.first }
        return lines.last { !$0.backing && $0.start <= time && time < $0.vocalEnd }
            ?? lines.last { !$0.backing && $0.start <= time }
            ?? lines.first { !$0.backing }
            ?? lines.last { $0.contains(time) }
            ?? lines.first
    }

    private func captionLine(_ line: LyricLine, time: LyricAnimationTime, timed: Bool, estimated: Bool) -> some View {
        let text = settings.wordCase.apply(line.text)
        let font = settings.font.sized(captionSize, weight: .bold)
        let tint = LyssnaColor.singer(line.singer)
        let end = line.vocalEnd
        let past = time.position >= end
        let live = line.start <= time.position && time.position < end + 1.2
        let style = LyricAnimatorStyle(values: settings.activeMotion, legacy: settings.animatorPreset == .legacy,
                                       simple: settings.simpleLyrics, reduceMotion: reduceMotion, strength: 0.35)
        return VStack(alignment: .leading, spacing: 4) {
            if timed, !line.words.isEmpty {
                if #available(iOS 18.0, *) {
                    VStack {
                        TimedLine(words: line.words, time: live ? time : nil, font: font, em: captionSize, accent: tint,
                                  alignment: .leading, highlight: settings.effects.contains(.highlighter),
                                  style: style, estimated: estimated, sung: past, wordCase: settings.wordCase,
                                  markerRGB: settings.highlighterRGB, lineLimit: 3)
                    }
                        .accessibilityElement()
                        .accessibilityLabel(text)
                } else {
                    Text(text).font(font).foregroundStyle(tint).lineLimit(3)
                }
            } else {
                let progress = timed && !style.simple && !past
                    ? LyricMotionCue.progress(time.position, start: line.start, end: end) : nil
                LyricLineFill(text: text, font: font, color: tint, progress: progress,
                              sungOpacity: 0.85, unsungOpacity: 0.5).lineLimit(3)
            }
            if settings.effects.contains(.romanization), !line.romanization.isEmpty {
                Text(line.romanization).font(.caption).foregroundStyle(tint.opacity(0.76)).lineLimit(1)
            }
            if settings.effects.contains(.translations), !line.translation.isEmpty {
                Text(line.translation).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

struct StageTransport: View {
    let playback: Playback
    let glass: Bool
    let compact: Bool
    var action: () -> Void

    @State private var scrub: Double?
    @State private var transportFailed = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.17, paused: !playback.playing)) { _ in
            let total = max(0, playback.song?.duration ?? 0)
            let elapsed = scrub ?? playback.elapsed
            VStack(spacing: compact ? 1 : 2) {
                if total > 0 {
                    HStack(spacing: 8) {
                        Text(clockText(elapsed)).frame(minWidth: 34, alignment: .trailing)
                        Slider(value: Binding(get: { min(total, elapsed) }, set: { scrub = $0 }),
                               in: 0...total, onEditingChanged: { editing in
                            if !editing, let scrub {
                                transportFailed = !playback.seek(scrub)
                                self.scrub = nil
                            }
                        })
                        .disabled(playback.seekAction == nil)
                        .accessibilityLabel("Playback position")
                        Text(clockText(total)).frame(minWidth: 34, alignment: .leading)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(LyssnaColor.paper.opacity(0.72))
                }
                HStack(spacing: compact ? 7 : 18) {
                    AirPlayRoutePicker().frame(width: 39, height: 39)
                    Spacer(minLength: 0)
                    command(.previous, icon: "backward.fill", label: "Previous track")
                    command(.toggle, icon: playback.playing ? "pause.fill" : "play.fill",
                            label: playback.playing ? "Pause" : "Play", emphasized: true)
                    command(.next, icon: "forward.fill", label: "Next track")
                    Spacer(minLength: 0)
                    Button(action: action) {
                        Image(systemName: "list.bullet")
                            .frame(width: 39, height: 39)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Queue and track details")
                }
            }
            .padding(.horizontal, compact ? 9 : 14)
            .padding(.vertical, compact ? 2 : 7)
            .glassSurface(glass, radius: 22)
            .alert("Playback action unavailable", isPresented: $transportFailed) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func command(_ command: PlaybackCommand, icon: String, label: String, emphasized: Bool = false) -> some View {
        Button {
            transportFailed = !playback.command(command)
        } label: {
            Image(systemName: icon)
                .font(.system(size: emphasized ? 23 : 18, weight: .semibold))
                .foregroundStyle(emphasized ? LyssnaColor.mint : LyssnaColor.paper)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(playback.commandAction == nil)
        .accessibilityLabel(label)
    }
}
