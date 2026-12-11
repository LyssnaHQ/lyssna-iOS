import SwiftUI

enum LyssnaScreen {
    case lyrics, settings
}

enum StageSheet: String, Identifiable {
    case settings, files, creator, track, djPrompt, autoRecord, notifications, spicyPull

    var id: Self { self }
}

struct LyssnaRoot: View {
    let session: LyssnaSession
    var initialScreen: LyssnaScreen = .lyrics
    var onClose: (() -> Void)?
    var onFloat: (() -> Void)?
    var modeOverride: StageMode?
    var hostActions: [HostAction: () -> Void]
    private let opensSongTiming: Bool

    @ObservedObject private var preferences: LyssnaPreferences
    @State private var sheet: StageSheet?
    @State private var notificationBadge: NotificationBadge?
    @State private var spicyPullAccount: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(LyssnaPreferences.pauseCoverArtKey) private var pauseCoverArt = false

    init(session: LyssnaSession, initialScreen: LyssnaScreen = .lyrics,
         onClose: (() -> Void)? = nil, onFloat: (() -> Void)? = nil, modeOverride: StageMode? = nil,
         hostActions: [HostAction: () -> Void] = [:], initialSheet: StageSheet? = nil,
         opensSongTiming: Bool = false) {
        self.session = session
        self.initialScreen = initialScreen
        self.onClose = onClose
        self.onFloat = onFloat
        self.modeOverride = modeOverride
        self.hostActions = hostActions
        self.opensSongTiming = opensSongTiming
        _sheet = State(initialValue: initialSheet)
        _preferences = ObservedObject(wrappedValue: session.preferences)
    }

    var body: some View {
        Group {
            switch initialScreen {
            case .lyrics:
                StageView(session: session, preferences: preferences, show: { sheet = $0 }, close: onClose,
                          float: onFloat, modeOverride: modeOverride, opensSongTiming: opensSongTiming,
                              hostActions: hostActions, unreadNotifications: notificationBadge?.unread, canUseShortcuts: sheet == nil)
                    .sheet(item: $sheet) { sheet in
                        switch sheet {
                        case .settings: SettingsScreen(session: session)
                        case .files: LyricFilesScreen(session: session)
                        case .creator: CreatorSheet(session: session)
                        case .track: TrackScreen(session: session, hostActions: hostActions)
                        case .djPrompt: DJPromptScreen(playback: session.playback)
                        case .autoRecord:
                            NavigationStack { CreatorAutoRecordScreen(session: session, close: { self.sheet = nil }) }
                        case .notifications:
                            NavigationStack {
                                LyssnaNotificationsScreen(service: session.service, staff: notificationBadge?.staff == true,
                                                          playback: session.playback, session: session, close: { self.sheet = nil },
                                                          onUnreadChange: { notificationBadge?.unread = $0 })
                            }
                        case .spicyPull:
                            if let account = spicyPullAccount {
                                NavigationStack {
                                    LyssnaList {
                                        SpicyPullNoticeSection(account: account) { self.sheet = nil }
                                    }
                                    .lyssnaPage("Spicy Lyrics syncs", close: {
                                        SpicyPullNotice.dismiss(for: account)
                                        self.sheet = nil
                                    })
                                }
                                .interactiveDismissDisabled()
                            }
                        }
                    }
            case .settings:
                SettingsScreen(session: session, onClose: onClose)
            }
        }
        .preferredColorScheme(.dark)
        .environment(\.lyssnaInterfaceFont, preferences.values.effectiveInterfaceFont)
        .environment(\.lyssnaMotionDisabled, preferences.values.reduceLyricMotion)
        .modifier(LyssnaPresence(service: session.service, enabled: !session.preview && preferences.values.reportLyssnaActivity))
        .modifier(LyssnaVisiblePlay(session: session, enabled: initialScreen == .lyrics && preferences.values.reportLyssnaActivity))
        .tint(LyssnaColor.accent)
        .task(id: session.request) { [request = session.request] in
            if initialScreen == .lyrics { await session.load(request) }
        }
        .task(id: initialScreen == .lyrics && !session.preview && scenePhase == .active && sheet == nil) {
            guard initialScreen == .lyrics, !session.preview, scenePhase == .active, sheet == nil else { return }
            while !Task.isCancelled {
                await refreshNotificationBadge()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
        .task(id: MotionRequest(song: session.playback.song, enabled: loadsMotionCover)) {
            if loadsMotionCover, let song = session.playback.song {
                await session.loadMotionCover(for: song)
            }
        }
        .task(id: upcomingArtwork) {
            guard let next = upcomingArtwork else { return }
            do { try await Task.sleep(for: .milliseconds(2_500)) }
            catch { return }
            guard !Task.isCancelled, upcomingArtwork == next else { return }
            await session.prepareNextMotionCover(for: next)
        }
        .task(id: MotionRequest(song: session.playback.song, enabled: preferences.values.snowfall && !motionDisabled)) {
            if initialScreen == .lyrics, preferences.values.snowfall, !motionDisabled, let song = session.playback.song {
                await session.loadWinterSchedule(for: song)
            }
        }
    }

    private var motionDisabled: Bool { reduceMotion || preferences.values.reduceLyricMotion }

    private struct NotificationBadge {
        let staff: Bool
        var unread: Int
    }

    private func refreshNotificationBadge() async {
        do {
            let (profile, account) = try await session.service.reviewIdentity()
            let unread = try await session.service.unreadNotificationCount(account: account)
            try Task.checkCancellation()
            notificationBadge = NotificationBadge(staff: profile.canReview, unread: unread)
            if sheet == nil, let id = profile.id,
               (try? await session.service.shouldShowSpicyPull(for: id, account: account)) == true,
               !Task.isCancelled, sheet == nil {
                spicyPullAccount = id
                sheet = .spicyPull
            }
        } catch LyricsServiceError.signedOut {
            if !Task.isCancelled { notificationBadge = nil }
        } catch LyricsServiceError.staleConfiguration {
            if !Task.isCancelled { notificationBadge = nil }
        } catch { }
    }

    private var loadsMotionCover: Bool {
        shouldLoadMotionCover(for: session.playback.song)
    }

    private var upcomingArtwork: Song? {
        guard scenePhase == .active, session.playback.playing,
              session.playback.hostOptions?.repeatMode != .track,
              let next = session.playback.queue.first, next.uri != session.playback.song?.uri,
              shouldLoadMotionCover(for: next) else { return nil }
        return next
    }

    private func shouldLoadMotionCover(for song: Song?) -> Bool {
        let settings = preferences.values
        if initialScreen != .lyrics || !settings.showArtwork || motionDisabled || pauseCoverArt { return false }
        if settings.background == .motionCover { return true }
        if settings.appleArtworkPlacement == .cover { return true }
        return settings.background == .animated && settings.appleArtworkPlacement == .canvas
            && (!settings.showCanvas || song?.canvas == nil)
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
        CreatorScreen(session: session).tint(LyssnaColor.accent)
    }
}

private struct StageView: View {
    let session: LyssnaSession
    @ObservedObject var preferences: LyssnaPreferences
    let show: (StageSheet) -> Void
    var close: (() -> Void)?
    var float: (() -> Void)?
    var modeOverride: StageMode?
    var opensSongTiming = false
    var hostActions: [HostAction: () -> Void] = [:]
    var unreadNotifications: Int?
    var canUseShortcuts: Bool

    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.supportsMultipleWindows) private var separateWindow
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ConnectPreferences.pickerKey) private var useSpotifyDevicePicker = false
    @AppStorage(LyssnaPreferences.fullscreenModeKey) private var lastFullscreenMode = ""
    @State private var dragOffset = CGSize.zero
    @State private var translation: LyricTranslationRequest?
    @State private var translationNotice: String?
    @State private var quickMenu: QuickMenu?
    @State private var playbackNotice = false
    @State private var controlsVisible = true
    @State private var lastInteraction = 0
    @State private var spectrumSurface = LyricSpectrumSurface()
    @State private var keyboardMode: StageMode?
    @State private var leavingFullscreen = false
    @AppStorage("Lyssna.creator.repeatSong") private var repeatWhileEditing = true
    @GestureState private var dragging = CGSize.zero

    private var settings: LyssnaSettings { preferences.values }
    private var mode: StageMode {
        if let keyboardMode { return keyboardMode }
        if let modeOverride { return modeOverride }
        if settings.rememberFullscreenMode, settings.mode.isFullscreen,
           let remembered = StageMode(rawValue: lastFullscreenMode), remembered.isFullscreen { return remembered }
        return settings.mode
    }
    private var song: Song? { session.playback.song }

    private var hidesIdleControls: Bool {
        mode == .cinema && !voiceOver && session.playback.playing && quickMenu == nil && prompt == nil
    }
    private var showControls: Bool { !hidesIdleControls || controlsVisible }
    private var usesGravity: Bool { settings.effects.contains(.gravity) && !reduceMotion && !voiceOver }
    private var reviewRepeatTarget: String? {
        guard case .ready = session.state, let song, canUseShortcuts, !leavingFullscreen else { return nil }
        let showsDraft = session.stageDraft?.songURI == song.uri && session.stageDraft?.showingDraft == true
        return session.reviewingLyrics(settings) || (showsDraft && repeatWhileEditing) ? song.uri : nil
    }
    private var displayedLyrics: LyssnaSession.DisplayedLyrics? {
        session.displayedLyrics(settings, useGravityTiming: usesGravity && mode != .floating)
    }
    private var toolbarEdge: VerticalEdge { settings.toolbarAtBottom ? .bottom : .top }
    private var toolbarPadding: Edge.Set { settings.toolbarAtBottom ? .bottom : .top }
    private var rainbowLyrics: Bool { settings.effects.contains(.rainbow) && !session.reviewingLyrics(settings) }
    private var motionCover: URL? { session.motionCover ?? song?.motionCover }

    private var artworkClip: URL? {
        switch settings.background {
        case .canvas: return song?.canvas
        case .motionCover: return motionCover
        case .animated:
            if settings.showCanvas, let canvas = song?.canvas { return canvas }
            return settings.appleArtworkPlacement == .canvas ? motionCover : nil
        default: return nil
        }
    }

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width >= 660 && bounds.size.height >= 270 && settings.showArtwork && song != nil
            let gutter = bounds.size.width < 450 ? 18.0 : 30.0
            let splitVideo = wide && mode != .floating && artworkClip != nil && !reduceMotion
            ZStack(alignment: .top) {
                Group {
                    if mode == .floating {
                        floating(in: bounds.size).padding(toolbarPadding, 44)
                    } else if wide {
                        wideLayout(gutter: gutter, size: bounds.size)
                    } else {
                        compactLayout(gutter: gutter, height: bounds.size.height)
                    }
                }
                .accessibilityHidden(quickMenu != nil)
                if settings.snowfall, let song {
                    SeasonalSnowfall(song: song, schedule: session.winterSchedule ?? session.document?.winterSchedule,
                                     playback: session.playback, capture: session.autoCapture, library: session.library,
                                     frameRate: settings.animationFrameRate, document: session.document,
                                     offset: session.offset + (session.document?.offset ?? 0))
                        .ignoresSafeArea()
                        .id(song.uri)
                }
                header(wide: wide || mode == .floating)
                    .padding(.horizontal, gutter - 6)
                    .padding(.vertical, 3)
                    .background {
                        if splitVideo {
                            LinearGradient(colors: [.black.opacity(0.51), .clear], startPoint: .top, endPoint: .bottom)
                                .rotationEffect(settings.toolbarAtBottom ? .degrees(180) : .zero)
                                .ignoresSafeArea(edges: [toolbarPadding, .horizontal])
                                .allowsHitTesting(false)
                        }
                    }
                    .modifier(ImmersiveControls(visible: showControls))
                    .accessibilityHidden(quickMenu != nil)
                    .frame(maxHeight: .infinity, alignment: toolbarEdge == .bottom ? .bottom : .top)
                if let quickMenu {
                    LyssnaPanelBackdrop { self.quickMenu = nil }
                    quickPanel(quickMenu, maxHeight: max(74, bounds.size.height - 119))
                        .frame(width: min(310, bounds.size.width - 2 * gutter))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, gutter - 4)
                        .padding(toolbarPadding, 49)
                        .frame(maxHeight: .infinity, alignment: toolbarEdge == .bottom ? .bottom : .top)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { revealControls() }, including: mode == .cinema ? .all : .none)
            .offset(y: leavingFullscreen ? bounds.size.height * 0.05 : 0)
            .opacity(leavingFullscreen ? 0 : 1)
            .allowsHitTesting(!leavingFullscreen)
            .background {
                StageBackdrop(song: song, background: settings.background, motionCover: session.motionCover,
                              videoOverride: settings.showArtwork && mode != .floating ? artworkClip : nil,
                              brightness: settings.backgroundBrightness, extraBlur: settings.backgroundBlur,
                              videoInArtworkLane: splitVideo, canvasFrame: session.heldCanvasFrame(for: song))
                    .overlay(alignment: .bottom) {
                        if settings.effects.contains(.pulse), settings.pulseOpacity > 0, !reduceMotion, let song {
                            LyricAudioVisualizer(session: session, song: song, opacity: settings.pulseOpacity,
                                                 frameRate: settings.animationFrameRate, fallback: session.document,
                                                 surface: usesGravity ? spectrumSurface : nil)
                                .id(song.uri)
                        }
                    }
            }
        }
        .foregroundStyle(LyssnaColor.paper)
        .modifier(CreatorRepeatRequest(session: session, song: reviewRepeatTarget))
        .background {
            if canUseShortcuts, !leavingFullscreen {
                if settings.fullscreenKeyboardShortcut, quickMenu == nil, prompt == nil {
                    Button("Toggle fullscreen lyrics", action: toggleFullscreenShortcut)
                        .keyboardShortcut("f", modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                }
                if quickMenu != nil || prompt != nil || mode.isFullscreen || close != nil {
                    Button("Exit lyrics view", action: escape)
                        .keyboardShortcut(.escape, modifiers: [])
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            }
        }
        .onChange(of: mode, initial: true) { _, layout in rememberFullscreen(layout) }
        .onChange(of: settings.mode) { _, layout in
            keyboardMode = nil
            if modeOverride == nil { rememberFullscreen(layout) }
        }
        .onChange(of: settings.rememberFullscreenMode) { _, enabled in
            if enabled { rememberFullscreen(mode) }
            else { lastFullscreenMode = "" }
        }
        .modifier(LyricTranslationModifier(request: translation, completed: finishTranslation))
        .onChange(of: song?.uri) { _, _ in
            translation = nil
            quickMenu = opensSongTiming && song != nil ? .timing : nil
            revealControls()
        }
        .task(id: CinemaActivity(hidesControls: hidesIdleControls, interaction: lastInteraction)) {
            controlsVisible = true
            guard hidesIdleControls else { return }
            try? await Task.sleep(for: .seconds(3.6))
            if !Task.isCancelled { controlsVisible = false }
        }
        .lyssnaPrompt(prompt, dismiss: dismissPrompt)
    }

    private var prompt: LyssnaPrompt? {
        if playbackNotice {
            return LyssnaPrompt(title: "Playback action unavailable",
                                message: "Spotify couldn’t complete that playback action.")
        }
        return translationNotice.map { LyssnaPrompt(title: "Translation", message: $0) }
    }

    private struct CinemaActivity: Equatable {
        var hidesControls: Bool
        var interaction: Int
    }

    private func revealControls() {
        controlsVisible = true
        if mode == .cinema { lastInteraction &+= 1 }
    }

    private func rememberFullscreen(_ layout: StageMode) {
        guard settings.rememberFullscreenMode, layout.isFullscreen, lastFullscreenMode != layout.rawValue else { return }
        lastFullscreenMode = layout.rawValue
    }

    private func toggleFullscreenShortcut() {
        if mode.isFullscreen { leaveFullscreen() }
        else { keyboardMode = .stage }
    }

    private func escape() {
        if prompt != nil { dismissPrompt() }
        else if quickMenu != nil { quickMenu = nil }
        else if mode.isFullscreen, !settings.escapeClosesLyrics || close == nil { leaveFullscreen() }
        else { close?() }
    }

    private func dismissPrompt() {
        if playbackNotice { playbackNotice = false }
        else { translationNotice = nil }
    }

    private func leaveFullscreen() {
        guard settings.animateFullscreenClose, !reduceMotion else {
            keyboardMode = .sidebar
            return
        }
        withAnimation(.easeIn(duration: 0.18), completionCriteria: .removed) {
            leavingFullscreen = true
        } completion: {
            keyboardMode = .sidebar
            leavingFullscreen = false
        }
    }

    private func header(wide: Bool) -> some View {
        HStack(spacing: wide ? 6 : 0) {
            if let close {
                LyricControl(icon: "chevron.down", label: "Close Lyssna", action: close)
            }
            if !wide, let song {
                HStack(spacing: 10) {
                    if settings.showArtwork {
                        CoverArt(song: song, radius: 5, motion: albumMotionCover, playing: session.playback.playing,
                                 fadeChanges: settings.coverCrossfade)
                            .frame(width: 39, height: 39)
                    }
                    songLabel(song, expanded: false)
                }
                .padding(.leading, close == nil ? 6 : 0)
            }
            Spacer(minLength: 2)
            if wide { effects }
            if modeOverride == nil {
                LyricControl(icon: settings.mode.icon, label: "Lyrics layout") { quickMenu = .layout }
            }
            if let song, displayedLyrics.map({ !$0.document.instrumental && $0.document.timing != .text }) == true {
                LyricControl(icon: "metronome", label: "Adjust lyrics timing",
                             selected: (settings.songOffsets[song.uri] ?? 0) != 0) { quickMenu = .timing }
            }
            if session.autoCapture.isActive {
                LyricControl(icon: "record.circle", label: "Auto Record is running", selected: true) { show(.autoRecord) }
            }
            lyricsMenu(includingEffects: !wide)
        }
    }

    private enum QuickMenu: String {
        case layout = "Lyrics layout", effects = "Effects"
        case timing = "Song timing"
    }

    private func lyricsMenu(includingEffects: Bool) -> some View {
        Menu {
            Section {
                Button("Track details", systemImage: "music.note") { show(.track) }.disabled(song == nil)
                Button("Load lyrics", systemImage: "doc.badge.plus") { show(.files) }
                Button("TTML Creator", systemImage: "square.and.pencil") { show(.creator) }.disabled(song == nil)
                if let unreadNotifications {
                    Button(unreadNotifications > 0 ? "What’s new (\(unreadNotifications))" : "What’s new",
                           systemImage: unreadNotifications > 0 ? "bell.badge" : "bell") { show(.notifications) }
                }
                if !session.preview {
                    Button("Auto Record", systemImage: "record.circle") { show(.autoRecord) }
                }
                if session.playback.djPromptSession != nil {
                    Button("Ask DJ", systemImage: "waveform") { show(.djPrompt) }
                }
                if session.playback.djActive, let askDJ = hostActions[.dj] {
                    Button("Ask Spotify DJ", systemImage: "waveform", action: askDJ)
                }
                if session.playback.canJumpDJ {
                    Button("Change DJ mix", systemImage: "shuffle") {
                        if !session.playback.command(.jumpDJ) { playbackNotice = true }
                    }
                }
                if let options = session.playback.hostOptions, options.canShuffle || options.canRepeat {
                    Menu("Playback options", systemImage: "shuffle") {
                        Button(options.shuffle ? "Turn shuffle off" : "Turn shuffle on", systemImage: "shuffle") {
                            if !session.playback.command(.toggleShuffle) { playbackNotice = true }
                        }
                        .disabled(!options.canShuffle)
                        Button(options.repeatMode.title, systemImage: options.repeatMode == .track ? "repeat.1" : "repeat") {
                            if !session.playback.command(.cycleRepeat) { playbackNotice = true }
                        }
                        .disabled(!options.canRepeat)
                        .accessibilityHint("Change repeat mode")
                    }
                }
            }
            Section {
                if let song {
                    Menu("Lyric source", systemImage: "square.stack") {
                        Picker("Lyric source", selection: $preferences.values.preferredSources[song.uri]) {
                            Text("Automatic").tag(Optional<LyricSource>.none)
                            ForEach(settings.enabledSources) { source in
                                Text(source.title).tag(Optional(source))
                            }
                        }
                    }
                    if settings.showLyricCacheButton {
                        Button(settings.lyricCacheAction.title, systemImage: "arrow.clockwise") {
                            session.performCacheAction(settings.lyricCacheAction)
                        }
                    }
                    if let alternate = session.alternateSync {
                        Button("Switch to \(alternate.title)", systemImage: "arrow.left.arrow.right",
                               action: session.switchSyncVersion)
                    }
                }
                if includingEffects {
                    Menu("Lyric effects", systemImage: "sparkle") {
                        ForEach(LyricEffect.allCases.filter { $0 != .romanization && $0 != .translations }) { effect in
                            Toggle(effect.rawValue, systemImage: effect.icon, isOn: Binding(
                                get: { settings.effects.contains(effect) },
                                set: { if $0 != settings.effects.contains(effect) { toggle(effect) } }
                            ))
                        }
                        wordingPickers
                        if canTranslate {
                            Button("Translate missing lines", systemImage: "translate", action: translateMissing)
                                .disabled(translation != nil)
                        }
                    }
                }
                Button("Lyssna settings", systemImage: "slider.horizontal.3") { show(.settings) }
            }
        } label: {
            LyricControlGlyph(icon: "ellipsis")
                .glassSurface(true, active: true, radius: 22)
                .overlay(alignment: .topTrailing) {
                    if (unreadNotifications ?? 0) > 0 {
                        Circle().fill(LyssnaColor.accent).frame(width: 7, height: 7)
                            .offset(x: -3, y: 3).accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Lyrics menu")
        .accessibilityValue((unreadNotifications ?? 0) > 0 ? "\(unreadNotifications ?? 0) unread notifications" : "")
    }

    private func quickPanel(_ menu: QuickMenu, maxHeight: CGFloat) -> some View {
        let rows: Int
        switch menu {
        case .layout: rows = StageMode.allCases.count + (session.preview && separateWindow ? 1 : 0)
        case .effects: rows = LyricEffect.allCases.count + 3 + (canTranslate ? 1 : 0)
        case .timing: rows = 4
        }
        return LyssnaActionPanel(title: menu.rawValue, height: min(CGFloat(rows * 46 + 10), maxHeight),
                                 close: { quickMenu = nil }) {
            switch menu {
            case .layout:
                ForEach(StageMode.allCases) { layout in
                    menuRow(layout.title, layout.icon, selected: mode == layout) {
                        if layout == .floating, let float { float() }
                        else {
                            keyboardMode = nil
                            preferences.values.mode = layout
                            rememberFullscreen(layout)
                        }
                    }
                }
                if session.preview && separateWindow {
                    menuRow("Open Cinema window", "macwindow.badge.plus") { openWindow(id: "lyssna-cinema") }
                }
            case .effects:
                ForEach(LyricEffect.allCases.filter { $0 != .romanization && $0 != .translations }) { effect in
                    LyssnaActionRow(title: effect.rawValue, icon: effect.icon, selected: settings.effects.contains(effect)) {
                        toggle(effect)
                    }
                }
                wordingPickers
                    .padding(.horizontal, 12)
                if canTranslate {
                    menuRow(translation == nil ? "Translate missing lines" : "Translating…", "translate", action: translateMissing)
                        .disabled(translation != nil)
                }
            case .timing:
                if let song { SongSyncPanel(preferences: preferences, song: song) }
            }
        }
    }

    private var canTranslate: Bool {
        if #available(iOS 18.0, *) {
            return song != nil && session.document?.lines.contains { $0.translation.isEmpty } == true
        }
        return false
    }

    private var wordingPickers: some View {
        Group {
            ForEach(LyricQuickPicker.allCases) { quickPicker($0) }
            languagePicker(.romanization)
            languagePicker(.translations)
        }
    }

    @ViewBuilder private func quickPicker(_ picker: LyricQuickPicker) -> some View {
        switch picker {
        case .wordFilter:
            Picker("Word filter", selection: $preferences.values.wordCase) {
                ForEach(LyricWordCase.allCases) { Text($0.rawValue).tag($0) }
            }
        case .animator:
            Picker("Animator preset", selection: $preferences.values.animatorPreset) {
                ForEach(LyricAnimatorPreset.allCases) { Text($0.title).tag($0) }
            }
        case .font:
            LyssnaFontPicker(title: "Lyrics font", field: \.font, enabled: preferences.values.customLyricsFont,
                             preferences: preferences, library: preferences.fonts)
        }
    }

    private func languagePicker(_ effect: LyricEffect) -> some View {
        let selection = effect == .romanization ? $preferences.values.romanizationMode : $preferences.values.translationMode
        return Picker(effect.rawValue, selection: selection) {
            ForEach(LyricLanguageMode.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    private func translateMissing() {
        guard canTranslate, let song, let document = session.document else { return }
        translation = LyricTranslationRequest(songURI: song.uri, document: document, language: Locale.autoupdatingCurrent.language)
    }

    private func menuRow(_ title: String, _ icon: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        LyssnaActionRow(title: title, icon: icon, selected: selected) {
            quickMenu = nil
            action()
        }
    }

    private func compactLayout(gutter: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            lyricColumn
                .padding(.horizontal, gutter)
                .frame(maxWidth: 780)
            if song != nil || session.playback.narrating { transport(compact: height < 540).padding(.horizontal, gutter) }
        }
        .padding(toolbarPadding, 52)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
    }

    private func wideLayout(gutter: CGFloat, size: CGSize) -> some View {
        let width = min(size.width * (mode == .sidebar ? 0.50 : 0.43), 560)
        return HStack(spacing: 0) {
            if !settings.artworkOnRight { artworkLane(width: width, height: size.height, gutter: gutter) }
            lyricColumn
                .padding(toolbarPadding, 51)
                .padding(.horizontal, gutter)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            if settings.artworkOnRight { artworkLane(width: width, height: size.height, gutter: gutter) }
        }
    }

    private func artworkLane(width: CGFloat, height: CGFloat, gutter: CGFloat) -> some View {
        let clip = reduceMotion ? nil : artworkClip
        let mirror = settings.artworkOnRight
        return VStack(alignment: mirror ? .trailing : .leading, spacing: height < 500 ? 7 : 13) {
            Spacer(minLength: 0)
            if clip == nil {
                CoverArt(song: song, radius: 9, motion: albumMotionCover, playing: session.playback.playing,
                         fadeChanges: settings.coverCrossfade)
                    .frame(width: min(width - gutter * 2, height * (height < 500 ? 0.39 : 0.58), 466))
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, height < 500 ? 0 : 6)
            }
            if let song { songLabel(song, expanded: height >= 400, trailing: mirror) }
            transport(compact: height < 530)
            if clip == nil { Spacer(minLength: 0) }
        }
        .padding(.horizontal, gutter)
        .padding(.bottom, 9)
        .frame(width: width)
        .background {
            if let clip {
                StageVideoArtwork(url: clip, song: song, playing: session.playback.playing,
                                  edge: settings.artworkOnRight ? .trailing : .leading,
                                  heldFrame: clip == song?.canvas ? session.heldCanvasFrame(for: song) : nil)
            }
        }
    }

    private var albumMotionCover: URL? {
        settings.appleArtworkPlacement == .cover && !reduceMotion ? motionCover : nil
    }

    private var lyricColumn: some View {
        VStack(alignment: .leading, spacing: 5) {
            reader
            if let alternate = session.alternateSync {
                Button("Switch to \(alternate.title)", systemImage: "arrow.left.arrow.right",
                       action: session.switchSyncVersion)
                    .font(settings.effectiveInterfaceFont.styled(.caption, size: 12, weight: .medium))
                    .buttonStyle(.plain)
            }
            credits
            draftPreviewControls
            upcoming
        }
    }

    @ViewBuilder private var draftPreviewControls: some View {
        if let preview = session.stageDraft {
            HStack(spacing: 2) {
                Picker("Lyrics version", selection: Binding(get: { preview.showingDraft }, set: session.showStageDraft)) {
                    Text("Draft").tag(true)
                    Text("Original").tag(false)
                }
                .pickerStyle(.segmented)

                LyricControl(icon: "checkmark.bubble", label: "Reviewer mode", selected: preview.showingDraft && session.reviewingLyrics(settings),
                             action: session.toggleStageDraftReviewer)
                    .disabled(!preview.showingDraft)
                LyricControl(icon: "pencil", label: "Back to Creator") { show(.creator) }
                LyricControl(icon: "xmark", label: "Close lyrics preview", action: session.dismissStageDraft)
            }
        }
    }

    private func transport(compact: Bool) -> some View {
        StageTransport(playback: session.playback, interfaceFont: settings.effectiveInterfaceFont, compact: compact,
                       showsPlaybackControls: showControls || settings.cinemaControls.keepsControls,
                       showsTime: showControls || settings.cinemaControls.keepsTime,
                       volumePosition: settings.volumePosition, glassSeekBar: settings.glassSeekBar,
                       devices: useSpotifyDevicePicker ? hostActions[.devices] : nil,
                       action: { show(.track) }, onInteraction: revealControls,
                       onFailure: { playbackNotice = true })
    }

    @ViewBuilder private var upcoming: some View {
        if settings.showUpcoming, let song, song.duration > 35, let next = session.playback.queue.first {
            TimelineView(.animation(minimumInterval: 0.75, paused: !session.playback.playing)) { _ in
                if session.playback.elapsed >= song.duration - 30 {
                    Button { show(.track) } label: {
                        HStack(spacing: 6) {
                            Text("Up next:").foregroundStyle(.white.opacity(0.58))
                            Text(next.title).foregroundStyle(.white.opacity(0.9))
                            if !next.artist.isEmpty { Text("· \(next.artist)").foregroundStyle(.white.opacity(0.58)) }
                        }
                        .font(settings.effectiveInterfaceFont.styled(.footnote, size: 13, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var reader: some View {
        if session.playback.narrating {
            DJInterlude(playing: session.playback.playing)
        } else {
            lyricReader
        }
    }

    @ViewBuilder private var lyricReader: some View {
        switch session.state {
        case .ready:
            if let displayed = displayedLyrics {
                let document = displayed.document
                let settings = self.settings.applyingLyricFont(displayed.font)
                let offset = session.offset + document.offset
                let reviewing = session.reviewingLyrics(settings)
                let seek: ((TimeInterval) -> Void)? = session.playback.seekAction == nil ? nil : {
                    if !session.playback.seek($0 + offset) { playbackNotice = true }
                }
                Group {
                    if usesGravity && !reviewing && !document.instrumental && document.timing != .text {
                        let gravitySeek = seek.map { seek in
                            { (position: TimeInterval) in
                                let lead = session.playback.playing && settings.gravitySeekCompensation ? 0.3 : 0
                                seek(position - lead)
                            }
                        }
                        VStack(spacing: 4) {
                            LyricRainbowTimeline(enabled: rainbowLyrics, framesPerSecond: settings.animationFrameRate) { frame in
                                SpaceGravityLyrics(document: document, settings: settings,
                                                   position: { session.playback.elapsed - offset }, seek: gravitySeek, interact: revealControls,
                                                   spectrum: settings.effects.contains(.pulse) && settings.pulseOpacity > 0 && session.playback.playing
                                                       ? spectrumSurface : nil)
                                    .modifier(LyricRainbow(frame: frame))
                            }
                            .frame(maxHeight: .infinity)
                            SpaceGravityAnnotations(document: document, settings: settings, playback: session.playback,
                                                    offset: offset, rainbow: rainbowLyrics)
                        }
                    } else {
                        LyricPlaybackTimeline(playing: session.playback.playing, framesPerSecond: settings.animationFrameRate,
                                              animatesWhilePaused: rainbowLyrics) { frame in
                            LyricReader(document: document, time: session.playback.time(at: frame) - offset,
                                        settings: settings, frame: frame, reviewing: reviewing, showsEndCredits: true,
                                        playback: session.playback, seek: seek)
                        }
                    }
                }
                .id(song?.uri)
            }
        case .loading:
            if settings.showLoadingLyrics {
                LoadingLyrics(fontSize: settings.fontSize)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityLabel("Loading lyrics")
            }
        case .noSong:
            LyssnaMessage("Play something you love", icon: "music.note", detail: "Your lyrics will appear here.")
        case .unavailable:
            if settings.showUnavailableLyrics {
                LyssnaMessage(title: "Lyrics unavailable", icon: "text.quote", detail: "Load a file or try another source.") {
                    VStack(spacing: 8) {
                        Button("Load lyrics") { show(.files) }.buttonStyle(LyssnaButtonStyle(primary: true))
                        if !session.preview, let song, song.spotifyID != nil {
                            MissingLyricActions(session: session, song: song).id(song.uri)
                        }
                    }
                }
            } else {
                Color.clear.accessibilityHidden(true)
            }
        case .failed(let message):
            LyssnaMessage(title: "Lyrics couldn’t load", icon: "wifi.exclamationmark", detail: message) {
                Button("Retry") { session.reload() }.buttonStyle(LyssnaButtonStyle())
            }
        }
    }

    @ViewBuilder private var credits: some View {
        if let document = displayedLyrics?.document, settings.pinnedCredits || document.instrumental || usesGravity {
            let alignment = settings.creditAlignment(for: document)
            LyricRainbowTimeline(enabled: rainbowLyrics, framesPerSecond: settings.animationFrameRate) { frame in
                LyricCredits(document: document, interfaceFont: settings.effectiveInterfaceFont,
                             showsWriters: settings.pinnedWriters, alignment: alignment, playback: session.playback,
                             discordUsernames: settings.discordCreditUsernames, rainbowFrame: frame)
                    .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
            }
        }
    }

    private var effects: some View {
        let count = settings.pinnedEffects.count + settings.pinnedPickers.count
        return HStack(spacing: 0) {
            if count > 3 {
                ScrollView(.horizontal) { pinnedControls }
                    .scrollIndicators(.hidden)
                    .frame(width: 132)
            } else if count > 0 {
                pinnedControls
            }
            LyricControl(icon: "sparkle", label: "Lyric effects") { quickMenu = .effects }
        }
    }

    private var pinnedControls: some View {
        HStack(spacing: 0) {
            ForEach(LyricEffect.allCases.filter { settings.pinnedEffects.contains($0) }) { effect in
                if effect == .romanization || effect == .translations {
                    Menu { languagePicker(effect) } label: {
                        LyricControlGlyph(icon: effect.icon, selected: settings.effects.contains(effect))
                    }
                    .accessibilityLabel(effect.rawValue)
                } else {
                    LyricControl(icon: effect.icon, label: effect.rawValue,
                                 selected: settings.effects.contains(effect)) { toggle(effect) }
                }
            }
            ForEach(LyricQuickPicker.allCases.filter { settings.pinnedPickers.contains($0) }) { picker in
                Menu { quickPicker(picker) } label: { LyricControlGlyph(icon: picker.icon) }
                    .accessibilityLabel(picker.title)
            }
        }
        .buttonStyle(.plain)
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

    private func songLabel(_ song: Song, expanded: Bool, trailing: Bool = false) -> some View {
        LyricRainbowTimeline(enabled: rainbowLyrics, framesPerSecond: settings.animationFrameRate) { frame in
            StageSongMetadata(song: song, font: settings.effectiveInterfaceFont, expanded: expanded, trailing: trailing,
                              yearPosition: settings.yearPosition) { show(.track) }
                .modifier(LyricRainbow(frame: frame))
        }
    }

    private func floating(in size: CGSize) -> some View {
        let width = min(max(1, size.width - 32), 360)
        let maxX = max(0, (size.width - width) / 2 - 12)
        let maxY = max(0, (size.height - 240) / 2 - 18)
        return ZStack {
            if let song, settings.showArtwork {
                CoverArt(song: song, radius: 9, motion: albumMotionCover, playing: session.playback.playing,
                         fadeChanges: settings.coverCrossfade)
                    .frame(width: min(size.width * 0.70, size.height * 0.53))
                    .opacity(0.55)
            }
            LyricPanel(session: session, preferences: preferences, onOpen: { preferences.values.mode = .stage }) {
                VStack(spacing: 0) {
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
                    draftPreviewControls
                }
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

    private var millisecondDelay: Int {
        Int(((preferences.values.songOffsets[song.uri] ?? 0) * 1_000).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(song.title).font(preferences.values.effectiveInterfaceFont.styled(.subheadline, size: 15, weight: .semibold))
                .foregroundStyle(LyssnaSurface.muted).lineLimit(2)
            Text(String(format: "%+d ms", millisecondDelay))
                .font(preferences.values.effectiveInterfaceFont.styled(.title2, size: 21, weight: .bold).monospacedDigit())
                .accessibilityLabel("Song delay")
                .accessibilityValue(Text(String(format: "%+d milliseconds", millisecondDelay)))
            HStack {
                Button("Earlier", systemImage: "minus") { nudge(-50) }
                    .disabled(millisecondDelay <= -10_000)
                Spacer()
                Button("Later", systemImage: "plus") { nudge(50) }
                    .disabled(millisecondDelay >= 10_000)
            }
            .buttonStyle(LyssnaButtonStyle())
            .accessibilityHint("Adjust by 50 milliseconds")
            Button("Reset song timing") { setDelay(0) }
                .disabled(millisecondDelay == 0)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(preferences.values.effectiveInterfaceFont.styled(.subheadline, size: 15))
        .tint(LyssnaColor.accent)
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
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var captionSize = 20.0
    @State private var showsPlayback = false

    private var settings: LyssnaSettings { preferences.values }
    private var rainbowLyrics: Bool { settings.effects.contains(.rainbow) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            handle()
            HStack(spacing: 9) {
                if settings.showArtwork {
                    CoverArt(song: session.playback.song, radius: 7, fadeChanges: settings.coverCrossfade)
                        .frame(width: 33, height: 33)
                }
                LyricRainbowTimeline(enabled: rainbowLyrics && session.playback.song != nil, framesPerSecond: settings.animationFrameRate) { frame in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.playback.song?.title ?? "Lyrics")
                            .font(settings.effectiveInterfaceFont.styled(.subheadline, size: 15, weight: .semibold)).lineLimit(1)
                        if let song = session.playback.song, !song.byline.isEmpty {
                            Text(song.byline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .modifier(LyricRainbow(frame: frame))
                }
                Spacer()
                if session.playback.song != nil || session.playback.playing {
                    LyricControl(icon: "play.circle", label: showsPlayback ? "Hide playback controls" : "Show playback controls",
                                 selected: showsPlayback) { showsPlayback.toggle() }
                }
                Button(action: onOpen) { Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open lyrics")
            }
            caption
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            if let document = session.lyricsForDisplay(settings), settings.pinnedCredits || document.instrumental {
                LyricRainbowTimeline(enabled: rainbowLyrics, framesPerSecond: settings.animationFrameRate) { frame in
                    LyricCredits(document: document, interfaceFont: settings.effectiveInterfaceFont, showsWriters: false,
                                 playback: session.playback, discordUsernames: settings.discordCreditUsernames, rainbowFrame: frame)
                }
            }
            if showsPlayback, session.playback.song != nil || session.playback.playing {
                FloatingPlaybackControls(playback: session.playback)
                    .id(session.playback.song?.uri)
            }
        }
        .padding(.horizontal, 15)
        .padding(.bottom, 14)
        .glassSurface(settings.glass, radius: 12)
        .foregroundStyle(LyssnaColor.paper)
    }

    @ViewBuilder private var caption: some View {
        if session.playback.narrating {
            DJInterlude(playing: session.playback.playing, compact: true)
        } else {
            captionLyrics
        }
    }

    @ViewBuilder private var captionLyrics: some View {
        switch session.state {
        case .loading:
            LoadingLyrics(compact: true)
        case .noSong:
            Text("Play a song to see lyrics").font(.callout)
        case .unavailable, .failed:
            Text("Lyrics unavailable").font(.callout)
        case .ready:
            if let displayed = session.displayedLyrics(settings) {
                let document = displayed.document
                if document.instrumental {
                    LyricRainbowTimeline(enabled: rainbowLyrics, framesPerSecond: settings.animationFrameRate) { frame in
                        Text("Instrumental").font(.callout).modifier(LyricRainbow(frame: frame))
                    }
                } else {
                    let sectionVoices = LyricSectionVoices(document.lines)
                    LyricPlaybackTimeline(playing: session.playback.playing, framesPerSecond: settings.animationFrameRate,
                                          animatesWhilePaused: rainbowLyrics) { frame in
                        let time = session.playback.time(at: frame) - session.offset - document.offset
                        if let line = currentLine(in: document, time: time) {
                            captionLine(line, time: LyricAnimationTime(position: time, frame: frame),
                                        timed: document.timing != .text, estimated: document.estimated, font: displayed.font,
                                        namedVoices: sectionVoices.rows[line.id])
                                .modifier(LyricRainbow(frame: rainbowLyrics ? frame : nil))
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

    private func captionLine(_ line: LyricLine, time: LyricAnimationTime, timed: Bool,
                             estimated: Bool, font choice: StageFont, namedVoices: LyricSectionVoices.Row?) -> some View {
        let text = line.text
        let font = choice.sized(captionSize, weight: .bold)
        let tint = settings.showSingerColors ? LyssnaColor.singer(line.singer) : .white
        let end = line.vocalEnd
        let voiceTint = timed && settings.showSingerColors
            ? LyricVoiceTint(line: line, end: end, position: time.position, reduceMotion: reduceMotion,
                             showsGlow: !settings.simpleLyrics && !reduceMotion && !settings.effects.contains(.rainbow),
                             namedVoices: namedVoices)
            : nil
        let past = time.position >= end
        let live = line.start <= time.position && time.position < end + 1.2
        let style = LyricAnimatorStyle(values: settings.activeMotion, legacy: settings.animatorPreset == .legacy,
                                       appleStyle: timed && settings.usesAppleStyleMotion,
                                       simple: settings.simpleLyrics, reduceMotion: reduceMotion, strength: 0.35)
        let sung = style.appleStyle ? 1.0 : 0.85
        let unsung = style.appleStyle ? 0.42 : 0.5
        return VStack(alignment: .leading, spacing: 4) {
            if timed, !line.words.isEmpty {
                if #available(iOS 18.0, *) {
                    VStack {
                        TimedLine(words: line.words, time: live ? time : nil, font: font, em: captionSize, accent: tint,
                                  alignment: .leading, highlight: settings.effects.contains(.highlighter),
                                  style: style, estimated: estimated, sung: past,
                                  markerRGB: settings.markerRGB, sungOpacity: sung, unsungOpacity: unsung, lineLimit: 3,
                                  voiceTint: settings.effects.contains(.highlighter) ? nil : voiceTint, namedVoices: namedVoices)
                    }
                        .accessibilityElement()
                        .accessibilityLabel(text)
                } else {
                    Text(text).font(font).foregroundStyle(voiceTint?.ink() ?? .white).lineLimit(3)
                }
            } else {
                let progress = timed && !style.simple && !past
                    ? LyricMotionCue.progress(time.position, start: line.start, end: end) : nil
                LyricLineFill(text: text, font: font, color: timed ? .white : tint, progress: progress,
                              sungOpacity: sung, unsungOpacity: unsung, feather: style.feather, voiceTint: voiceTint).lineLimit(3)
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

private struct ImmersiveControls: ViewModifier {
    let visible: Bool
    @Environment(\.lyssnaReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: visible)
    }
}

private struct StageSongMetadata: View {
    let song: Song
    let font: StageFont
    let expanded: Bool
    let trailing: Bool
    let yearPosition: StageYearPosition
    var action: () -> Void

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: expanded ? 5 : 2) {
            Button(action: action) {
                Text(song.title)
                    .font(font.styled(expanded ? .title : .subheadline, size: expanded ? 27 : 15, weight: .bold))
                    .lineLimit(expanded ? 2 : 1)
                    .multilineTextAlignment(trailing ? .trailing : .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Track details and sharing")
            if !byline.characters.isEmpty {
                Text(byline)
                    .font(font.styled(expanded ? .subheadline : .caption, size: expanded ? 15 : 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .tint(.white.opacity(0.8))
                    .lineLimit(1)
            }
        }
    }

    private var byline: AttributedString {
        let year = song.releaseYear.map(String.init) ?? ""
        var result = AttributedString(yearPosition == .left ? year : "")
        let artists = song.artistCredits ?? [SongArtist(name: song.artist)]
        for (index, artist) in artists.filter({ !$0.name.isEmpty }).enumerated() {
            if !result.characters.isEmpty { result += AttributedString(index == 0 ? " · " : ", ") }
            var name = AttributedString(artist.name)
            if let link = artist.link { name.link = link }
            result += name
        }
        if yearPosition == .right, !year.isEmpty {
            if !result.characters.isEmpty { result += AttributedString(" · ") }
            result += AttributedString(year)
        }
        return result
    }
}

struct StageTransport: View {
    let playback: Playback
    let interfaceFont: StageFont
    let compact: Bool
    let showsPlaybackControls: Bool
    let showsTime: Bool
    let volumePosition: StageVolumePosition
    let glassSeekBar: Bool
    let devices: (() -> Void)?
    var action: () -> Void
    var onInteraction: () -> Void
    var onFailure: () -> Void

    @State private var scrub: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.17, paused: !playback.playing)) { _ in
            let total = max(0, playback.song?.duration ?? 0)
            let elapsed = scrub ?? playback.elapsed
            VStack(spacing: 0) {
                HStack(spacing: compact ? 0 : 6) {
                    if let devices {
                        LyricControl(icon: "hifispeaker", label: "Spotify Connect", action: devices)
                    } else {
                        AirPlayRoutePicker().frame(width: 44, height: 44)
                    }
                    if volumePosition == .left { volume }
                    Spacer(minLength: 0)
                    command(.previous, icon: "backward.end.fill", label: "Previous track")
                    command(.toggle, icon: playback.playing ? "pause.fill" : "play.fill",
                            label: playback.playing ? "Pause" : "Play", emphasized: true)
                    command(.next, icon: "forward.end.fill", label: "Next track")
                    Spacer(minLength: 0)
                    if volumePosition == .right { volume }
                    LyricControl(icon: "list.bullet", label: "Queue and track details", action: action)
                }
                .modifier(ImmersiveControls(visible: showsPlaybackControls))
                if volumePosition == .below {
                    volume.frame(maxWidth: .infinity)
                        .modifier(ImmersiveControls(visible: showsPlaybackControls))
                }
                if total > 0 {
                    HStack(spacing: 7) {
                        Text(clockText(elapsed)).frame(minWidth: 32, alignment: .trailing)
                        StageSeekBar(value: min(total, elapsed), duration: total, enabled: playback.seekAction != nil) { value in
                            if scrub == nil { onInteraction() }
                            scrub = value
                        } commit: { value in
                            onInteraction()
                            if !playback.seek(value) { onFailure() }
                            scrub = nil
                        } cancel: {
                            scrub = nil
                        }
                        Text(clockText(total)).frame(minWidth: 32, alignment: .leading)
                    }
                    .font(interfaceFont.styled(.caption2, size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.59))
                    .padding(.horizontal, glassSeekBar ? 7 : 0)
                    .glassSurface(glassSeekBar, radius: 16)
                    .modifier(ImmersiveControls(visible: showsTime))
                }
            }
        }
        .onChange(of: playback.song?.uri) { _, _ in scrub = nil }
    }

    private var volume: some View {
        StageVolumeSlider().frame(width: compact ? 58 : 85, height: 28)
    }

    private func command(_ command: PlaybackCommand, icon: String, label: String, emphasized: Bool = false) -> some View {
        Button {
            onInteraction()
            if !playback.command(command) { onFailure() }
        } label: {
            if emphasized {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(LyssnaColor.ink)
                    .frame(width: 38, height: 38)
                    .background(.white, in: .circle)
                    .frame(width: 48, height: 44)
            } else {
                LyricControlGlyph(icon: icon, size: 15)
            }
        }
        .buttonStyle(.plain)
        .disabled(playback.commandAction == nil)
        .accessibilityLabel(label)
    }
}
