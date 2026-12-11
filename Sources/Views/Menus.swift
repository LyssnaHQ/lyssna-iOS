import ReplayKit
import SwiftUI
import UniformTypeIdentifiers

struct LyssnaFile: FileDocument {
    static let readableContentTypes = lyricTypes + [.png, .mpeg4Movie, .json]
    var data: Data

    init(_ data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsScreen: View {
    private static let defaults = LyssnaSettings()
    let session: LyssnaSession
    var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences: LyssnaPreferences

    init(session: LyssnaSession, onClose: (() -> Void)? = nil) {
        self.session = session
        self.onClose = onClose
        _preferences = ObservedObject(wrappedValue: session.preferences)
    }

    @AppStorage(LyssnaPreferences.settingsPageKey) private var lastPage = ""
    @AppStorage(LyssnaPreferences.playbackLyricsButtonKey) private var playbackLyricsButton = true
    @AppStorage(LyssnaPreferences.playbackCinemaKey) private var playbackCinema = true
    @AppStorage(LyssnaPreferences.playbackCreatorKey) private var playbackCreator = true
    @State private var selection = SettingsPage.appearance
    @State private var compactPath = [SettingsPage]()
    @State private var filter = ""
    @State private var restored = false
    @State private var settingsPrompt: LyssnaPrompt?

    private var listedPages: [SettingsPage] {
        SettingsPage.allCases.filter {
            !isHidden($0) && (filter.stripped.isEmpty || $0.searchText.localizedCaseInsensitiveContains(filter.stripped))
        }
    }

    var body: some View {
        GeometryReader { bounds in
            if bounds.size.width >= 700 {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        LyssnaHeader(title: "Settings", leadingLabel: "Close", leadingIcon: "xmark", goBack: close) {
                            EmptyView()
                        }
                        ScrollView {
                            VStack(spacing: 3) {
                                searchField
                                ForEach(listedPages) { page in
                                    Button { selection = page } label: {
                                        LyssnaTabRow(title: page.rawValue, icon: page.icon, selected: selection == page, badges: page.badges)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu { hideAction(page) }
                                }
                            }
                            .padding(12)
                        }
                    }
                    .frame(width: 239)
                    .background(LyssnaColor.ink)
                    Rectangle().fill(LyssnaSurface.rule).frame(width: 1)
                    NavigationStack {
                        page(selection).environment(\.lyssnaPageBack, false)
                    }
                    .id(selection)
                }
            } else {
                NavigationStack(path: $compactPath) {
                    ScrollView {
                        VStack(spacing: 4) {
                            searchField
                            ForEach(listedPages) { item in
                                NavigationLink(value: item) {
                                    LyssnaTabRow(title: item.rawValue, icon: item.icon, arrow: true, badges: item.badges)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { hideAction(item) }
                            }
                        }
                        .padding(14)
                    }
                    .background {
                        if preferences.values.rememberSettingsPage, filter.stripped.isEmpty {
                            SettingsScrollPosition(page: "Settings home").allowsHitTesting(false)
                        }
                    }
                    .lyssnaPage("Settings", close: close)
                    .navigationDestination(for: SettingsPage.self) { page($0) }
                }
            }
        }
        .onAppear(perform: restorePage)
        .onChange(of: selection) { _, page in remember(page) }
        .onChange(of: compactPath) { _, path in remember(path.last) }
        .environment(\.lyssnaInterfaceFont, preferences.values.effectiveInterfaceFont)
        .background(LyssnaColor.ink.ignoresSafeArea())
        .lyssnaPrompt(settingsPrompt) { settingsPrompt = nil }
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var searchField: some View {
        LyssnaSearchField(prompt: "Find settings", text: $filter).padding(.bottom, 5)
    }

    private func isHidden(_ page: SettingsPage) -> Bool {
        page != .advanced && preferences.values.allowHiddenSettings && preferences.values.hiddenSettingsPages.contains(page.rawValue)
    }

    @ViewBuilder private func hideAction(_ page: SettingsPage) -> some View {
        if page != .advanced, preferences.values.allowHiddenSettings {
            Button("Hide \(page.rawValue)", systemImage: "eye.slash") {
                preferences.values.hiddenSettingsPages.insert(page.rawValue)
                if selection == page { selection = .advanced }
                if compactPath.last == page { compactPath.removeLast() }
                if lastPage == page.rawValue { lastPage = "" }
            }
        }
    }

    private func restorePage() {
        guard !restored else { return }
        restored = true
        guard preferences.values.rememberSettingsPage, let saved = SettingsPage(rawValue: lastPage), !isHidden(saved) else {
            if isHidden(selection) { selection = .advanced }
            return
        }
        selection = saved
        compactPath = [saved]
    }

    private func remember(_ page: SettingsPage?) {
        if preferences.values.rememberSettingsPage { lastPage = page?.rawValue ?? "" }
    }

    private func page(_ page: SettingsPage) -> some View {
        pageContents(page)
            .background {
                if preferences.values.rememberSettingsPage, page != .wrapped {
                    SettingsScrollPosition(page: page.rawValue).allowsHitTesting(false)
                }
            }
            .onAppear { SettingsBadge.startCountdown(page.badges) }
            .id(page)
    }

    @ViewBuilder private func pageContents(_ page: SettingsPage) -> some View {
        switch page {
        case .appearance: appearance
        case .timing: timing
        case .sources: sources
        case .library: LyricFilesView(session: session)
        case .storage: StoredDataScreen(session: session)
        case .diagnostics: LyricDiagnosticsScreen(session: session, preferences: preferences)
        case .declutter: declutter
        case .connect: ConnectSettingsScreen()
        case .account: LyssnaAccountScreen(session: session)
        case .transfer: SettingsTransferScreen(session: session)
        case .wrapped: WrappedScreen(session: session)
        case .playlists: PlaylistOrderScreen(session: session)
        case .advanced: advanced
        }
    }

    private enum SettingsPage: String, CaseIterable, Identifiable {
        case appearance = "Appearance", timing = "Timing and review", sources = "Sources"
        case library = "Lyrics library", declutter = "Spotify declutter"
        case storage = "Manage stored data"
        case diagnostics = "Diagnostics"
        case connect = "Spotify Connect"
        case account = "Account and providers", transfer = "Settings transfer"
        case wrapped = "Wrapped"
        case playlists = "Playlist order"
        case advanced = "Advanced"
        var id: Self { self }

        var badges: [SettingsBadgeID] {
            switch self {
            case .appearance: return [.romanization, .romajiAsWritten, .translations, .rainbow]
            case .sources: return [.unison]
            default: return []
            }
        }

        var icon: String {
            switch self {
            case .appearance: return "paintpalette"
            case .timing: return "metronome"
            case .sources: return "square.stack"
            case .library: return "folder"
            case .storage: return "internaldrive"
            case .diagnostics: return "stethoscope"
            case .declutter: return "line.3.horizontal.decrease"
            case .connect: return "hifispeaker"
            case .account: return "person.crop.circle"
            case .transfer: return "arrow.left.arrow.right"
            case .wrapped: return "sparkles.tv"
            case .playlists: return "shuffle"
            case .advanced: return "gearshape.2"
            }
        }

        var searchText: String {
            switch self {
            case .appearance: return rawValue + " stage font typography effects artwork colors"
            case .timing: return rawValue + " seek offset follow translation"
            case .sources: return rawValue + " providers order Apple Music Unison"
            case .library: return rawValue + " import TTML LRC saved files"
            case .storage: return rawValue + " disk recordings cache"
            case .declutter: return rawValue + " home search promos hide links sharing"
            case .connect: return rawValue + " devices AirPlay routes"
            case .account: return rawValue + " sign in keys submissions feedback review"
            case .diagnostics: return rawValue + " logs activity"
            case .transfer: return rawValue + " backup export import desktop"
            case .wrapped: return rawValue + " recap stories"
            case .playlists: return rawValue + " shuffle random sort tracks music"
            case .advanced: return rawValue + " reset defaults hidden remember navigation"
            }
        }
    }

    private var advanced: some View {
        LyssnaList {
            if !session.preview {
                LyssnaSection("Creator") {
                    NavigationLink("Auto Record") { CreatorAutoRecordScreen(session: session) }
                }
            }
            LyssnaSection("Settings navigation") {
                Toggle("Remember settings location", isOn: $preferences.values.rememberSettingsPage)
                    .onChange(of: preferences.values.rememberSettingsPage) { _, enabled in
                        if !enabled {
                            lastPage = ""
                            UserDefaults.standard.removeObject(forKey: LyssnaPreferences.settingsScrollKey)
                        }
                    }
                Toggle("Allow hiding settings", isOn: $preferences.values.allowHiddenSettings)
                if preferences.values.allowHiddenSettings {
                    Toggle("Show hide buttons", isOn: $preferences.values.showSettingsHideButtons)
                    NavigationLink("Hidden settings") {
                        hiddenSettings.environment(\.lyssnaPageBack, true)
                    }
                }
            }
            LyssnaSection("Reset") {
                Button("Restore default settings", systemImage: "arrow.counterclockwise") { confirmReset(data: false) }
                Button("Reset settings and delete saved lyrics data", systemImage: "trash", role: .destructive) {
                    confirmReset(data: true)
                }
            }
        }
        .lyssnaPage("Advanced")
    }

    private var hiddenSettings: some View {
        let pages = SettingsPage.allCases.filter(isHidden)
        let controls = preferences.values.hiddenSettingsControls
        return LyssnaList {
            if pages.isEmpty && controls.isEmpty {
                Text("No hidden settings").foregroundStyle(.secondary)
            }
            if !pages.isEmpty {
                LyssnaSection("Pages") {
                    ForEach(pages) { page in
                        Button("Restore \(page.rawValue)", systemImage: "eye") {
                            preferences.values.hiddenSettingsPages.remove(page.rawValue)
                        }
                    }
                }
            }
            if !controls.isEmpty {
                LyssnaSection("Controls") {
                    ForEach(controls.keys.sorted { (controls[$0] ?? $0) < (controls[$1] ?? $1) }, id: \.self) { id in
                        Button("Restore \(controls[id] ?? id)", systemImage: "eye") {
                            preferences.values.hiddenSettingsControls.removeValue(forKey: id)
                        }
                    }
                }
            }
        }
        .lyssnaPage("Hidden settings")
    }

    private func setting<Content: View>(_ id: String, _ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        HideableSetting(id: id, title: title, preferences: preferences, content: content)
    }

    private func settingToggle(_ id: String, _ title: String, isOn: Binding<Bool>) -> some View {
        setting(id, title) { Toggle(title, isOn: isOn) }
    }

    private func confirmReset(data: Bool) {
        settingsPrompt = LyssnaPrompt(
            title: data ? "Reset settings and lyrics data?" : "Restore default settings?",
            message: data ? "Deletes saved lyric files, Creator drafts, recordings, animated covers, Wrapped recaps, and animator presets from this device."
                          : "Restores Lyssna preferences and Spotify controls. Saved lyrics, drafts, and presets stay available.",
            button: "Reset", cancel: "Cancel", destructive: data
        ) {
            Task {
                do {
                    if data {
                        guard !RPScreenRecorder.shared().isRecording else {
                            throw LyricsServiceError.unavailable("Finish the current recording before resetting lyrics data.")
                        }
                        try await session.deleteMotionArtwork()
                        try session.library.resetStoredLyricsAndAudio()
                        session.resetLyricSession()
                    }
                    preferences.reset(keepingPresets: !data)
                    session.reload(clearSavedLookups: true)
                    filter = ""
                    compactPath = []
                    selection = .appearance
                } catch {
                    settingsPrompt = LyssnaPrompt(title: "Couldn’t reset Lyssna", message: error.localizedDescription)
                }
            }
        }
    }

    private var appearance: some View {
        LyssnaList {
            LyssnaSection("Stage") {
                setting("ios:layout", "Layout") {
                    Picker("Layout", selection: $preferences.values.mode) {
                        ForEach(StageMode.allCases) { Text($0.title).tag($0) }
                    }
                }
                setting("lyrics_background", "Background") {
                    Picker("Background", selection: $preferences.values.background) {
                        ForEach(StageBackground.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                setting("lyrics_pinned_footer", "Pinned credits") {
                    Picker("Pinned credits", selection: $preferences.values.pinnedCreditMode) {
                        ForEach(PinnedCreditMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                settingToggle("lyrics_hide_artwork", "Show artwork", isOn: $preferences.values.showArtwork)
                settingToggle("cover_animation", "Crossfade artwork", isOn: $preferences.values.coverCrossfade)
                settingToggle("npv_ambience", "Artwork backdrop in Now Playing", isOn: $preferences.values.nowPlayingAmbience)
                settingToggle("lyrics_hide_npv", "Hide Lyssna lyrics in Now Playing", isOn: $preferences.values.hideNowPlayingLyrics)
                if !preferences.values.hideNowPlayingLyrics {
                    settingToggle("lyrics_hide_npv_empty", "Hide Lyssna card without lyrics", isOn: $preferences.values.hideEmptyNowPlayingLyrics)
                }
                settingToggle("canvas_lyrics", "Show Canvas beside lyrics", isOn: $preferences.values.showCanvas)
                if let song = session.playback.song, let canvas = song.canvas {
                    setting("canvas-frame", "Canvas frame") {
                        CanvasFramePicker(url: canvas, heldFrame: Binding(
                            get: { session.heldCanvasFrame(for: song) },
                            set: { session.holdCanvasFrame($0, for: song) }
                        ))
                        .id(canvas)
                    }
                }
                setting("apple_animated_artwork", "Apple Music animated artwork") {
                    Picker("Apple Music animated artwork", selection: $preferences.values.appleArtworkPlacement) {
                        ForEach(AppleArtworkPlacement.allCases) { Text($0.title).tag($0) }
                    }
                }
                settingToggle("lyrics_artwork_right", "Artwork on right on wide screens", isOn: $preferences.values.artworkOnRight)
                settingToggle("lyrics_up_next", "Show up next", isOn: $preferences.values.showUpcoming)
                settingToggle("lyrics_toolbar_bottom", "Put lyrics toolbar at bottom", isOn: $preferences.values.toolbarAtBottom)
                setting("lyrics_year_position", "Release year") {
                    Picker("Release year", selection: $preferences.values.yearPosition) {
                        ForEach(StageYearPosition.allCases) { Text($0.title).tag($0) }
                    }
                }
                setting("fullscreen_always_show", "Always show in Cinema") {
                    Picker("Always show in Cinema", selection: $preferences.values.cinemaControls) {
                        ForEach(CinemaControlVisibility.allCases) { Text($0.title).tag($0) }
                    }
                }
                setting("fullscreen_volume", "Stage volume slider") {
                    Picker("Stage volume slider", selection: $preferences.values.volumePosition) {
                        ForEach(StageVolumePosition.allCases) { Text($0.title).tag($0) }
                    }
                }
                settingToggle("fullscreen_remember_state", "Remember fullscreen mode", isOn: $preferences.values.rememberFullscreenMode)
                settingToggle("fullscreen_f_shortcut", "Press F for fullscreen", isOn: $preferences.values.fullscreenKeyboardShortcut)
                setting("escape", "Escape key function") {
                    Picker("Escape key function", selection: $preferences.values.escapeClosesLyrics) {
                        Text("Exit full screen").tag(false)
                        Text("Close lyrics").tag(true)
                    }
                }
                settingToggle("fullscreen_animate_close", "Animate closing full screen", isOn: $preferences.values.animateFullscreenClose)
                settingToggle("glass_seek", "Glass seek bar", isOn: $preferences.values.glassSeekBar)
                settingToggle("reduce_motion", "Reduce lyric motion", isOn: $preferences.values.reduceLyricMotion)
                setting("lyrics_background_brightness", "Background brightness") {
                    LyssnaRange(title: "Background brightness", value: $preferences.values.backgroundBrightness,
                                range: 0.2...1.5, inputScale: 100, unit: "%",
                                resetValue: Self.defaults.backgroundBrightness, format: percent)
                }
                setting("lyrics_background_blur", "Background blur") {
                    LyssnaRange(title: "Background blur", value: $preferences.values.backgroundBlur, range: 0...1,
                                inputScale: 100, unit: "%", resetValue: Self.defaults.backgroundBlur, format: percent)
                }
            }
            LyssnaSection("Floating lyrics") {
                settingToggle("liquid_glass", "Liquid Glass", isOn: $preferences.values.glass)
            }

            LyssnaSection("Type") {
                FontChoices(preferences: preferences, library: preferences.fonts)
                setting("lyric_size", "Lyrics size") {
                    LyssnaRange(title: "Lyrics size", value: $preferences.values.fontSize,
                                range: 0.7...1.7, step: 0.05, inputScale: 100, unit: "%",
                                resetValue: Self.defaults.fontSize, format: percent)
                }
                setting("lyrics_word_filter", "Word filter") {
                    Picker("Word filter", selection: $preferences.values.wordCase) {
                        ForEach(LyricWordCase.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }

            LyssnaSection("Lyrics layout") {
                setting("lyrics_right_align", "Align lyrics") {
                    Picker("Align lyrics", selection: $preferences.values.lyricAlignment) {
                        ForEach(LyricAlignment.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                settingToggle("lyrics_flip_duet", "Flip duet sides", isOn: $preferences.values.flipDuet)
                setting("lyrics_section_display", "Sections and singers") {
                    Picker("Sections and singers", selection: $preferences.values.sectionDisplay) {
                        ForEach(LyricSectionDisplay.allCases) { Text($0.title).tag($0) }
                    }
                }
                settingToggle("lyrics_credits_follow", "Credits follow lyric alignment", isOn: $preferences.values.creditsFollowLyrics)
                settingToggle("lyrics_discord_usernames", "Discord usernames in Spicy Lyrics credits", isOn: $preferences.values.discordCreditUsernames)
                settingToggle("lyrics_line_hover", "Highlight lyrics on pointer hover", isOn: $preferences.values.showLyricHover)
                settingToggle("lyrics_skeleton", "Show loading animation", isOn: $preferences.values.showLoadingLyrics)
                settingToggle("lyrics_no_lyrics_notice", "Show unavailable lyrics notice", isOn: $preferences.values.showUnavailableLyrics)
                settingToggle("lyrics_wide_duet", "Wide duet lines", isOn: $preferences.values.wideDuet)
                settingToggle("lyrics_compact", "Compact spacing", isOn: $preferences.values.compactLyrics)
                settingToggle("lyrics_simple", "Simple word animation", isOn: $preferences.values.simpleLyrics)
                settingToggle("lyrics_minimal", "Fade completed lines", isOn: $preferences.values.minimalLyrics)
                if preferences.values.minimalLyrics {
                    settingToggle("lyrics_keep_overlaps", "Keep overlapping lines", isOn: $preferences.values.keepOverlaps)
                }
            }

            LyssnaSection("Effects") {
                ForEach(LyricEffect.allCases.filter { $0 != .romanization && $0 != .translations }) { effect in
                    let title = effect == .pulse ? "Audio visualizer" : effect.rawValue
                    setting(effectSettingID(effect), title) {
                        HStack {
                            Toggle(isOn: membership($preferences.values.effects, effect)) {
                                Label(title, systemImage: effect.icon)
                            }
                            if effect == .rainbow { SettingsBadge(ids: [.rainbow], settingName: title) }
                        }
                    }
                }
                setting("romanized", "Romanization") {
                    HStack {
                        Picker("Romanization", selection: $preferences.values.romanizationMode) {
                            ForEach(LyricLanguageMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        SettingsBadge(ids: [.romanization], settingName: "Romanization")
                    }
                }
                setting("lyrics_translations", "Translations") {
                    HStack {
                        Picker("Translations", selection: $preferences.values.translationMode) {
                            ForEach(LyricLanguageMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        SettingsBadge(ids: [.translations], settingName: "Translations")
                    }
                }
                if preferences.values.romanizationMode != .off {
                    setting("romaji_as_written", "Romaji as written") {
                        HStack {
                            Toggle("Romaji as written", isOn: $preferences.values.romajiAsWritten)
                            SettingsBadge(ids: [.romajiAsWritten], settingName: "Romaji as written")
                        }
                    }
                }
                if preferences.values.translationMode != .off {
                    setting("ios:onlineLyricTranslations", "Translate online lyrics with Google") {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("Translate online lyrics with Google", isOn: $preferences.values.onlineLyricTranslations)
                            Text("Sends lyric lines with missing translations to Google Translate.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                setting("lyrics_snowfall", "Seasonal snowfall") {
                    Toggle("Seasonal snowfall", systemImage: "snowflake", isOn: $preferences.values.snowfall)
                }
                if preferences.values.effects.contains(.gravity) {
                    settingToggle("lyrics_seek_compensation", "Seek early when tapping floating words", isOn: $preferences.values.gravitySeekCompensation)
                    setting("gravity_word_density", "Word density") {
                        LyssnaRange(title: "Word density", value: $preferences.values.gravityDensity, range: 50...150,
                                    step: 5, unit: "%", resetValue: Self.defaults.gravityDensity) {
                            "\(Int($0))%"
                        }
                    }
                }
                if preferences.values.effects.contains(.highlighter) {
                    if preferences.values.effects.contains(.gravity) {
                        settingToggle("gravity_links", "Connect sung words with ink", isOn: $preferences.values.gravityLinks)
                        if preferences.values.gravityLinks {
                            setting("gravity_link_width", "Connecting line thickness") {
                                LyssnaRange(title: "Connecting line thickness", value: $preferences.values.gravityLinkWidth,
                                            range: 10...100, step: 5, unit: "%", resetValue: Self.defaults.gravityLinkWidth) {
                                    "\(Int($0))%"
                                }
                            }
                        }
                    }
                    settingToggle("ios:useSingerColors", "Use singer colors", isOn: $preferences.values.useSingerColors)
                    if !preferences.values.useSingerColors {
                        setting("lyrics_highlighter_color", "Highlighter color") {
                            ColorPicker("Highlighter color", selection: markerColor, supportsOpacity: false)
                        }
                    }
                }
                if preferences.values.effects.contains(.pulse) {
                    setting("lyrics_visualiser_opacity", "Visualizer opacity") {
                        LyssnaRange(title: "Visualizer opacity", value: $preferences.values.pulseOpacity,
                                    range: 0...1, step: 0.05, inputScale: 100, unit: "%",
                                    resetValue: Self.defaults.pulseOpacity, format: percent)
                    }
                }
                NavigationLink("Pinned effects") {
                    LyssnaList {
                        ForEach(LyricEffect.allCases) { effect in
                            Toggle(effect.rawValue, systemImage: effect.icon,
                                   isOn: membership($preferences.values.pinnedEffects, effect))
                        }
                        ForEach(LyricQuickPicker.allCases) { picker in
                            Toggle(picker.title, systemImage: picker.icon,
                                   isOn: membership($preferences.values.pinnedPickers, picker))
                        }
                    }
                    .lyssnaPage("Pinned effects")
                    .environment(\.lyssnaPageBack, true)
                }
                NavigationLink("Animator presets") {
                    MotionSettings(preferences: preferences).environment(\.lyssnaPageBack, true)
                }
            }
        }
        .lyssnaPage("Appearance")
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func effectSettingID(_ effect: LyricEffect) -> String {
        switch effect {
        case .highlighter: return "lyrics_highlighter"
        case .gravity: return "space_gravity"
        case .pulse: return "lyrics_visualiser"
        case .translations: return "lyrics_translations"
        case .romanization: return "romanized"
        case .rainbow: return "lyrics_rainbow"
        }
    }

    private var markerColor: Binding<Color> {
        Binding(get: { LyssnaColor.rgb(preferences.values.highlighterRGB) }, set: { color in
            if let rgb = LyssnaColor.rgb(of: color) { preferences.values.highlighterRGB = rgb }
        })
    }

    private var timing: some View {
        LyssnaList {
            LyssnaSection("Sync") {
                settingToggle("ios:follow", "Follow current line", isOn: $preferences.values.follow)
                settingToggle("lyrics_follow_button", "Show resume follow button", isOn: $preferences.values.showFollowButton)
                setting("animation_fps_cap", "Animation frame rate limit") {
                    LyssnaRange(title: "Animation frame rate limit", value: Binding(
                        get: { Double(preferences.values.animationFrameRate) },
                        set: { preferences.values.animationFrameRate = Int($0.rounded()) }
                    ), range: 15...60, step: 1, unit: "fps", resetValue: Double(Self.defaults.animationFrameRate)) {
                        "\(Int($0)) fps"
                    }
                }
                settingToggle("lyrics_smooth_scroll", "Spring scrolling", isOn: $preferences.values.smoothScroll)
                setting("lyrics_early_scroll_ms", "Scroll lead") {
                    LyssnaRange(title: "Scroll lead", value: $preferences.values.followLead, range: 0...1,
                                step: 0.05, inputScale: 1_000, unit: "ms", resetValue: Self.defaults.followLead) {
                        "\(Int(($0 * 1_000).rounded())) ms"
                    }
                }
                settingToggle("ios:estimatePlainLines", "Estimate timing for plain lyrics", isOn: $preferences.values.estimatePlainLines)
                settingToggle("experimental_word_sync", "Estimate missing word timing", isOn: $preferences.values.estimateWords)
                setting("lyric_offset_ms", "Global delay") {
                    VStack(alignment: .leading) { OffsetControl(title: "Global delay", value: $preferences.values.offset) }
                }
                if let song = session.playback.song {
                    setting("lyric_song_offsets", "Per-song delay") {
                        VStack(alignment: .leading) {
                            OffsetControl(title: "Delay for \(song.title)", value: Binding(
                                get: { preferences.values.songOffsets[song.uri] ?? 0 },
                                set: { preferences.values.songOffsets[song.uri] = $0 }
                            ))
                        }
                    }
                }
            }
            LyssnaSection("Reviewer") {
                setting("ttml_reviewer", "Default rendering") {
                    Picker("Default rendering", selection: $preferences.values.reviewer) {
                        Text("Off").tag(LyricReviewerMode.off)
                        Text("Temporary imports").tag(LyricReviewerMode.temporary)
                        Text("Always").tag(LyricReviewerMode.always)
                    }
                }
            }
        }
        .lyssnaPage("Timing and review")
    }

    private var sources: some View {
        LyssnaList {
            LyssnaSection {
                ForEach(preferences.values.sourceOrder) { source in
                    HStack {
                        Toggle(isOn: Binding(
                            get: { !preferences.values.disabledSources.contains(source) },
                            set: { enabled in
                                if enabled { preferences.values.disabledSources.remove(source) }
                                else { preferences.values.disabledSources.insert(source) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(source.title)
                                Text(source.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if source == .unison { SettingsBadge(ids: [.unison], settingName: source.title) }
                    }
                }
                .onMove { preferences.values.sourceOrder.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("Sources run in order. Edit to rearrange them.")
            }
            LyssnaSection {
                setting("lyrics_apple_sync_preference", "Lyssna and Apple Music") {
                    Picker("Lyssna and Apple Music", selection: $preferences.values.syncPreference) {
                        ForEach(LyricSyncPreference.allCases) { Text($0.title).tag($0) }
                    }
                }
                settingToggle("lyrics_display_uncurated", "Show uncurated Lyssna syncs", isOn: $preferences.values.displayUncuratedLyrics)
                settingToggle("lrcred_allow_ai_syncs", "Allow lrc.red AI timing", isOn: $preferences.values.allowLrcRedModelTiming)
                settingToggle("ios:autoMatchLocalRecordings", "Find recording matches for local files", isOn: $preferences.values.autoMatchLocalRecordings)
            } header: {
                Text("Provider options")
            } footer: {
                Text("Local recording matching searches Lyssna and Spotify by title and artist. MusicBrainz is a fallback and also uses the duration.")
            }
            LyssnaSection("Cache") {
                settingToggle("lyrics_cache_button", "Show cache action in lyrics menu", isOn: $preferences.values.showLyricCacheButton)
                if preferences.values.showLyricCacheButton {
                    setting("lyrics_cache_action", "Lyrics menu action") {
                        Picker("Lyrics menu action", selection: $preferences.values.lyricCacheAction) {
                            ForEach(LyricCacheAction.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }
                Button("Reload current song", systemImage: "arrow.clockwise") { session.reload() }
                Button("Clear source cache", systemImage: "tray") { session.reload(clearSavedLookups: true) }
            }
        }
        .lyssnaPage("Sources") { EditButton().buttonStyle(LyssnaButtonStyle()) }
    }

    private var declutter: some View {
        LyssnaList {
            LyssnaSection {
                Toggle("Show Lyssna microphone in Now Playing", isOn: $playbackLyricsButton)
                if playbackLyricsButton {
                    Toggle("Cinema shortcut", isOn: $playbackCinema)
                    Toggle("TTML Creator shortcut", isOn: $playbackCreator)
                }
            } header: {
                Text("Playback buttons")
            } footer: {
                Text("Press and hold the microphone to open shortcuts.")
            }
            LyssnaSection("Home and Search") {
                declutterRows([.homePromos, .homePreviews, .homePills, .homeEpisodeShelves, .searchPreviews])
            }
            LyssnaSection {
                declutterRows([.playerExtras, .playerAssistant, .playerArtistInfo, .playerPromotions, .playerStockLyrics, .canvas])
            } header: {
                Text("Now Playing")
            } footer: {
                Text("Reopen the Spotify page to refresh its layout.")
            }
            LyssnaSection("Sharing") {
                settingToggle("ios:cleanLinks", "Clean Spotify links", isOn: $preferences.values.cleanLinks)
                settingToggle("ios:spotifyShareActions", "Show copy actions in Spotify share sheets", isOn: $preferences.values.spotifyShareActions)
            }
            LyssnaSection("Performance") {
                settingToggle("ios:performancePauseCoverArt", "Pause animated artwork", isOn: $preferences.values.performancePauseCoverArt)
                settingToggle("ios:performancePauseOffscreen", "Pause offscreen animations", isOn: $preferences.values.performancePauseOffscreen)
            }
        }
        .lyssnaPage("Declutter")
    }

    private func declutterRows(_ items: [DeclutterItem]) -> some View {
        ForEach(items) { item in
            Toggle(item.title, isOn: membership($preferences.values.declutter, item))
        }
    }
}

private func membership<Value: Hashable>(_ values: Binding<Set<Value>>, _ item: Value) -> Binding<Bool> {
    Binding(get: { values.wrappedValue.contains(item) }, set: { enabled in
        if enabled { values.wrappedValue.insert(item) }
        else { values.wrappedValue.remove(item) }
    })
}

private struct OffsetControl: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        LyssnaRange(title: title, value: $value, range: -10...10, step: 0.05, typedStep: 0.001,
                    inputScale: 1_000, unit: "ms", resetValue: 0) {
            String(format: "%+.0f ms", $0 * 1_000)
        }
    }
}

private struct MotionSettings: View {
    @ObservedObject var preferences: LyssnaPreferences
    @State private var name = ""
    @State private var shareCode = ""
    @State private var notice: String?
    @AppStorage("Lyssna.animator.showSprings") private var showSprings = true

    var body: some View {
        LyssnaList {
            LyssnaSection("Current preset") {
                Picker("Animator", selection: $preferences.values.animatorPreset) {
                    ForEach(LyricAnimatorPreset.allCases) { Text($0.title).tag($0) }
                }
                if preferences.values.animatorPreset != .custom {
                    Button("Customize this preset") {
                        preferences.values.motion = preferences.values.activeMotion
                        preferences.values.animatorPreset = .custom
                    }
                }
            }
            if preferences.values.animatorPreset == .custom {
                LyssnaSection("Motion") {
                    ForEach(MotionParameter.allCases.prefix(5)) { slider($0) }
                    Toggle("Show spring controls", isOn: $showSprings)
                }
                if showSprings {
                    LyssnaSection("Springs") {
                        ForEach(MotionParameter.allCases.dropFirst(5)) { slider($0) }
                    }
                }
                Button("Reset custom motion") { preferences.values.motion = MotionPreset() }
                Button("Randomize visible controls", systemImage: "shuffle", action: randomize)
            }
            LyssnaSection("Save as preset") {
                TextField("Preset name", text: $name)
                Button("Save preset") {
                    let label = String(name.stripped.prefix(80))
                    let existing = preferences.values.motionPresets.keys.first { $0.localizedCaseInsensitiveCompare(label) == .orderedSame }
                    if let existing, existing != label { preferences.values.motionPresets.removeValue(forKey: existing) }
                    preferences.values.motionPresets[label] = preferences.values.activeMotion
                    name = ""
                }
                .disabled(name.stripped.isEmpty)
            }
            LyssnaSection("Share presets") {
                Button("Copy current preset code", systemImage: "doc.on.doc") {
                    let label = name.stripped.isEmpty ? preferences.values.animatorPreset.title : name.stripped
                    copy(name: label, values: preferences.values.activeMotion)
                }
                TextField("Animator preset code", text: $shareCode, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Import preset", systemImage: "square.and.arrow.down") { importPreset(shareCode) }
                    .disabled(shareCode.stripped.isEmpty)
                PasteButton(payloadType: String.self) { values in
                    if let first = values.first { importPreset(first) }
                }
            }
            LyssnaSection("Saved presets") {
                ForEach(preferences.values.motionPresets.keys.sorted(), id: \.self) { key in
                    Button(key) {
                        if let preset = preferences.values.motionPresets[key] {
                            preferences.values.motion = preset
                            preferences.values.animatorPreset = .custom
                        }
                    }
                    .contextMenu {
                        Button("Copy preset code", systemImage: "doc.on.doc") {
                            if let preset = preferences.values.motionPresets[key] { copy(name: key, values: preset) }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { preferences.values.motionPresets.removeValue(forKey: key) }
                    }
                }
            }
        }
        .lyssnaPage("Animator presets")
        .lyssnaNotice("Animator presets", message: $notice)
    }

    private func copy(name: String, values: MotionPreset) {
        UIPasteboard.general.string = AnimatorShareCode(name: name, preset: values).encoded
        notice = "Preset code copied."
    }

    private func importPreset(_ code: String) {
        do {
            let imported = try AnimatorShareCode.decode(code)
            let label = imported.uniqueName(in: preferences.values.motionPresets)
            var updated = preferences.values
            updated.motionPresets[label] = imported.preset
            updated.motion = imported.preset
            updated.animatorPreset = .custom
            preferences.values = updated
            shareCode = ""
            notice = "Imported \(label)."
        } catch {
            notice = error.localizedDescription
        }
    }

    private func randomize() {
        var motion = preferences.values.motion
        let parameters = showSprings ? MotionParameter.allCases : Array(MotionParameter.allCases.prefix(5))
        for parameter in parameters {
            let range = parameter == .verticalStrength ? 0...3 : parameter.range
            motion[keyPath: parameter.key] = (Double.random(in: range) * 100).rounded() / 100
        }
        preferences.values.motion = motion
    }

    private func slider(_ parameter: MotionParameter) -> some View {
        let value = Binding {
            preferences.values.motion[keyPath: parameter.key]
        } set: { next in
            preferences.values.motion[keyPath: parameter.key] = next
        }
        return LyssnaRange(title: parameter.title, value: value, range: parameter.range,
                           resetValue: MotionPreset()[keyPath: parameter.key]) {
            $0.formatted(.number.precision(.fractionLength(2...4)))
        }
    }
}

struct TrackScreen: View {
    let session: LyssnaSession
    var hostActions: [HostAction: () -> Void] = [:]
    @Environment(\.dismiss) private var dismiss
    @State private var exportingBeatSaber = false
    @State private var beatSaberFile: LyssnaFile?
    @State private var exportError: String?

    var body: some View {
        NavigationStack {
            LyssnaList {
                if let song = session.playback.song {
                    LyssnaSection {
                        HStack(alignment: .center, spacing: 15) {
                            CoverArt(song: song, radius: 6).frame(width: 64, height: 64)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(song.title).font(session.preferences.values.effectiveInterfaceFont.styled(.headline, size: 17, weight: .bold))
                                if !song.byline.isEmpty { Text(song.byline).foregroundStyle(.secondary) }
                                if !song.album.isEmpty {
                                    if let url = song.albumLink {
                                        Link(destination: url) { Text(song.album).underline() }
                                            .font(.caption)
                                    } else {
                                        Text(song.album).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if let isrc = song.recordingCode {
                            LabeledContent("ISRC", value: isrc)
                                .textSelection(.enabled)
                        }
                        if let id = song.spotifyID { LabeledContent("Track ID", value: id).textSelection(.enabled) }
                    }
                    if !session.preview, song.uri.hasPrefix("spotify:local:") {
                        LocalRecordingMatchSection(session: session, song: song).id(song.uri)
                    }
                    LyssnaSection("Share") {
                        if let url = song.link {
                            ShareLink(item: url, subject: Text(song.displayName)) {
                                Label("Share clean link", systemImage: "square.and.arrow.up")
                            }
                        }
                        DisclosureGroup {
                            TrackCopyActions(song: session.identifiedSong ?? song)
                        } label: { Label("Copy", systemImage: "doc.on.doc") }
                        let identified = session.identifiedSong ?? song
                        if let document = session.timedLyrics(for: song.uri),
                           song.spotifyID != nil || identified.recordingCode != nil || document.isrc?.normalizedISRC != nil {
                            Button("Export lyrics for Beat Saber", systemImage: "square.and.arrow.up") {
                                guard let data = LyricFiles.beatSaber(document, song: identified, playbackOffset: session.offset) else {
                                    exportError = "Couldn’t export timed lyrics for this track."
                                    return
                                }
                                beatSaberFile = LyssnaFile(data)
                                exportingBeatSaber = true
                            }
                        }
                    }
                }
                LyssnaSection("Audio routes") {
                    LabeledContent {
                        AirPlayRoutePicker().frame(width: 44, height: 44)
                    } label: {
                        Label("AirPlay", systemImage: "airplay.audio")
                    }
                    if let action = hostActions[.devices] {
                        Button("Spotify Connect", systemImage: "hifispeaker", action: action)
                    }
                }
                if !session.playback.queue.isEmpty || hostActions[.queue] != nil {
                    LyssnaSection("Up next") {
                        ForEach(Array(session.playback.queue.prefix(16).enumerated()), id: \.offset) { _, song in
                            VStack(alignment: .leading) {
                                Text(song.title)
                                Text(song.artist).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let action = hostActions[.queue] {
                            Button("Open Spotify queue", systemImage: "list.bullet", action: action)
                        }
                        if session.playback.playlistURI != nil {
                            NavigationLink("Random playlist order") { PlaylistOrderScreen(session: session) }
                        }
                    }
                }
                if let document = session.lyricsForDisplay(session.preferences.values) {
                    LyssnaSection("Lyrics credits") {
                        LyricCredits(document: document, interfaceFont: session.preferences.values.effectiveInterfaceFont,
                                     playback: session.playback, discordUsernames: session.preferences.values.discordCreditUsernames)
                    }
                } else if !session.preview, session.state == .unavailable,
                          let song = session.playback.song, song.spotifyID != nil {
                    LyssnaSection("Community lyrics") { MissingLyricActions(session: session, song: song).id(song.uri) }
                }
            }
            .lyssnaPage("Track", close: { dismiss() })
        }
        .fileExporter(isPresented: $exportingBeatSaber, document: beatSaberFile, contentType: .json,
                      defaultFilename: "Beat Saber Lyrics") { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .lyssnaNotice("Export lyrics", message: $exportError)
    }

}

struct TrackCopyActions: View {
    let song: Song

    var body: some View {
        if !song.title.isEmpty {
            Button("Song name") { UIPasteboard.general.string = song.title }
            if !song.artist.isEmpty {
                Button("Song and artist") { UIPasteboard.general.string = song.displayName }
            }
        }
        if let id = song.spotifyID { Button("Track ID") { UIPasteboard.general.string = id } }
        if let url = song.link { Button("Clean link") { UIPasteboard.general.url = url } }
        if let id = song.spotifyID {
            Button("Embed code") {
                UIPasteboard.general.string = """
                <iframe src="https://open.spotify.com/embed/track/\(id)" width="100%" height="152" allow="autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture" loading="lazy"></iframe>
                """
            }
        }
        if let isrc = song.recordingCode { Button("ISRC") { UIPasteboard.general.string = isrc } }
    }
}

struct LyricFilesScreen: View {
    let session: LyssnaSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LyricFilesView(session: session, onClose: { dismiss() })
        }
    }
}

private struct LyricFilesView: View {
    let session: LyssnaSession
    let onClose: (() -> Void)?
    @ObservedObject private var library: LyricLibrary
    @State private var scope: ImportScope = .persistent
    @State private var picking = false
    @State private var bulk = false
    @State private var importSong: Song?
    @State private var submissionSong: Song?
    @State private var submission: FileSubmission?
    @State private var submitting = false
    @StateObject private var firstUpload = FirstUploadNotice()
    @State private var notice: String?
    @State private var filter = ""
    @State private var exporting = false
    @State private var export: LyssnaFile?
    @State private var exportName = "Lyrics"
    @State private var exportType = UTType.xml
    @State private var removal: SavedLyrics?
    @State private var unassigned = [BulkImportIssue]()
    @State private var assignment: BulkImportIssue?
    @State private var bulkImport: Task<Void, Never>?

    private struct FileSubmission {
        let song: Song
        let document: LyricDocument
        let filename: String
        let delegation: LyssnaDelegation?
    }

    init(session: LyssnaSession, onClose: (() -> Void)? = nil) {
        self.session = session
        self.onClose = onClose
        _library = ObservedObject(wrappedValue: session.library)
    }

    var body: some View {
        LyssnaList {
            LyssnaSection {
                Picker("Keep lyrics", selection: $scope) {
                    ForEach(ImportScope.allCases) { Text($0.title).tag($0) }
                }
                Button("Load for current song", systemImage: "doc.badge.plus") {
                    submissionSong = nil
                    importSong = session.playback.song
                    bulk = false
                    picking = true
                }
                    .disabled(session.playback.song == nil)
                Button("Bulk load files", systemImage: "tray.and.arrow.down") {
                    submissionSong = nil
                    bulk = true
                    picking = true
                }
                NavigationLink {
                    BeatSaberLyricsScreen(session: session).environment(\.lyssnaPageBack, true)
                } label: {
                    Label("Beat Saber lyrics", systemImage: "music.note.list")
                }
                if !session.preview {
                    Button("Submit TTML to Lyssna", systemImage: "arrow.up.doc") {
                        submissionSong = session.identifiedSong
                        bulk = false
                        picking = true
                    }
                    .disabled(session.playback.song == nil || submitting)
                }
                if submitting { ProgressView("Submitting lyrics") }
                if bulkImport != nil { ProgressView("Matching lyric files") }
            } header: {
                Text("Lyric files")
            } footer: {
                Text("Supports TTML, XML, LRC, QRC, YRC, LYS, ESLyric and Lyssna for Windows JSON. Bulk load matches track IDs and ISRCs. Search Spotify to assign any files left over.")
            }
            if !unassigned.isEmpty {
                LyssnaSection("Unmatched files") {
                    ForEach(unassigned) { issue in
                        Button(issue.name, systemImage: "link.badge.plus") { assignment = issue }
                    }
                }
            }
            LyssnaSection("Saved lyrics · \(library.saved.count)") {
                LyssnaSearchField(prompt: "Search saved lyrics", text: $filter)
                if library.saved.isEmpty { Text("No saved lyrics").foregroundStyle(LyssnaSurface.muted) }
                else if !library.saved.contains(where: matches) { Text("No matching lyrics").foregroundStyle(LyssnaSurface.muted) }
                ForEach(library.saved.filter(matches)) { record in
                    DisclosureGroup {
                        Button("Export TTML", systemImage: "square.and.arrow.up") {
                            exportName = record.song.title.isEmpty ? record.name : record.song.title
                            export = LyssnaFile(Data(LyricFiles.ttml(record.document, song: record.song).utf8))
                            exportType = UTType(filenameExtension: "ttml", conformingTo: .xml) ?? .xml
                            exporting = true
                        }
                        if record.document.timing != .text, !record.document.instrumental,
                           record.song.spotifyID != nil || record.song.recordingCode != nil ||
                           record.document.isrc?.normalizedISRC != nil {
                            Button("Export lyrics for Beat Saber", systemImage: "square.and.arrow.up") {
                                let settings = session.preferences.values
                                let offset = settings.offset + (settings.songOffsets[record.song.uri] ?? 0)
                                guard let data = LyricFiles.beatSaber(record.document, song: record.song, playbackOffset: offset) else {
                                    notice = "Couldn’t export timed lyrics for this track."
                                    return
                                }
                                exportName = "Beat Saber Lyrics"
                                export = LyssnaFile(data)
                                exportType = .json
                                exporting = true
                            }
                        }
                        if record.original != nil {
                            Button("Export original file", systemImage: "doc") {
                                let file = URL(fileURLWithPath: record.filename)
                                exportName = file.deletingPathExtension().lastPathComponent
                                let format = TimedLyricFormat(rawValue: file.pathExtension.lowercased())
                                exportType = format?.contentType ?? UTType(filenameExtension: file.pathExtension) ?? .data
                                export = LyssnaFile(record.fileData)
                                exporting = true
                            }
                        }
                        Button("Remove saved lyrics", systemImage: "trash", role: .destructive) { removal = record }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.song.title.isEmpty ? record.name : record.song.title)
                                    .foregroundStyle(.primary)
                                Text(record.song.artist.isEmpty ? record.name : record.song.artist)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .lyssnaPage("Lyrics library", close: onClose)
        .fileImporter(isPresented: $picking, allowedContentTypes: importTypes, allowsMultipleSelection: bulk) { result in
            if let submissionSong {
                prepareSubmission(result, for: submissionSong)
                self.submissionSong = nil
            } else {
                handleImport(result)
            }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: exportType, defaultFilename: exportName) { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .lyssnaPrompt(prompt) {
            if removal != nil { removal = nil }
            else if submission != nil { submission = nil }
            else { notice = nil }
        }
        .firstUploadNotice(firstUpload, presented: $firstUpload.presented)
        .sheet(item: $assignment) { issue in
            TrackAssignment(issue: issue, playback: session.playback) { track, songs in
                guard let file = issue.file else { return }
                if songs.isEmpty { try library.assign(file, to: track, candidates: candidateSongs) }
                else { try library.assign(file, to: songs) }
                unassigned.removeAll { $0.id == issue.id }
                session.localLyricsChanged()
            }
        }
        .onDisappear { bulkImport?.cancel() }
    }

    private var prompt: LyssnaPrompt? {
        if let submission {
            let title = submission.delegation.map { "Submit lyrics as \($0.account.username)?" } ?? "Submit lyrics to Lyssna?"
            let cover = LocalArtwork.shared.image(for: submission.song).map { _ in
                LyssnaPrompt.Alternative(title: "Submit with cover") { submit(submission, includeCover: true) }
            }
            return LyssnaPrompt(title: title,
                                message: "\(submission.filename) · \(submission.song.displayName)",
                                button: "Submit", cancel: "Cancel", alternative: cover) { submit(submission) }
        }
        if let record = removal {
            let name = record.song.title.stripped.isEmpty ? record.name : record.song.title
            return LyssnaPrompt(title: "Remove saved lyrics?", message: name, button: "Remove",
                                cancel: "Cancel", destructive: true) {
                do {
                    try library.remove(record.id)
                    session.localLyricsChanged()
                } catch {
                    notice = error.localizedDescription
                }
            }
        }
        return notice.map { LyssnaPrompt(title: "Lyrics library", message: $0) }
    }

    private func matches(_ record: SavedLyrics) -> Bool {
        filter.stripped.isEmpty || [record.name, record.song.title, record.song.artist, record.song.uri]
            .contains { $0.localizedCaseInsensitiveContains(filter) }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        defer { importSong = nil }
        do {
            let files = try result.get()
            if bulk {
                guard bulkImport == nil else { return }
                let candidates = candidateSongs
                bulkImport = Task {
                    defer { bulkImport = nil }
                    do {
                        let report = try await library.importFiles(files, matching: candidates) { code in
                            await session.lyricImportTrack(for: code)
                        }
                        for issue in report.issues where issue.file != nil {
                            unassigned.removeAll { $0.file == issue.file }
                            unassigned.append(issue)
                        }
                        session.localLyricsChanged()
                        notice = importReport(report)
                    } catch is CancellationError {
                        return
                    } catch { notice = error.localizedDescription }
                }
                return
            } else if let song = importSong, let file = files.first {
                if scope == .temporary, session.playback.song?.uri != song.uri {
                    notice = "Return to \(song.title) to load temporary lyrics."
                    return
                }
                try library.loadFile(file, for: song, scope: scope)
                notice = "Loaded lyrics for \(song.title)."
            }
            session.localLyricsChanged()
        } catch { notice = error.localizedDescription }
    }

    private var importTypes: [UTType] {
        submissionSong == nil ? lyricTypes : [.xml, UTType(filenameExtension: "ttml") ?? .xml]
    }

    private func prepareSubmission(_ result: Result<[URL], Error>, for song: Song) {
        do {
            guard let url = try result.get().first else { return }
            let data = try externalData(url, maxBytes: LyricFiles.byteLimit)
            let document = try LyricFiles.parse(data, duration: song.duration)
            guard document.timing != .text, !document.instrumental else {
                notice = "Choose a TTML file with line or word timing."
                return
            }
            Task {
                let delegation = await session.service.activeDelegation()
                submission = FileSubmission(song: song, document: document, filename: url.lastPathComponent, delegation: delegation)
            }
        } catch {
            notice = error.localizedDescription
        }
    }

    private func submit(_ upload: FileSubmission, includeCover: Bool = false) {
        guard !submitting else { return }
        let cover = includeCover ? LocalArtwork.shared.submissionPNG(for: upload.song) : nil
        if includeCover && cover == nil {
            notice = "The embedded cover is unavailable. Try again after Spotify loads it."
            return
        }
        submission = nil
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let result = try await session.service.submit(upload.document, for: upload.song, coverPNG: cover,
                                                              as: upload.delegation,
                                                              confirmFirstUpload: { await firstUpload.confirm() })
                if result.approved { session.refreshCommunityLyrics(for: upload.song) }
                notice = result.message
            } catch is CancellationError {
                return
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private var candidateSongs: [Song] { [session.playback.song].compactMap { $0 } + session.playback.queue }
}

private struct TrackAssignment: View {
    let issue: BulkImportIssue
    let playback: Playback
    let apply: (String, [Song]) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var track = ""
    @State private var query = ""
    @State private var results = [Song]()
    @State private var selected = [Song]()
    @State private var searching = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    LabeledContent("File", value: issue.name)
                    TextField("Spotify track link or ID", text: $track)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                if playback.searchRecordings != nil {
                    LyssnaSection("Search Spotify") {
                        LyssnaSearchField(prompt: "Song and artist", text: $query)
                        if searching { ProgressView("Searching Spotify") }
                        else if results.isEmpty, !query.stripped.isEmpty { Text("No matching tracks").foregroundStyle(.secondary) }
                        ForEach(results) { song in
                            Button { toggle(song) } label: {
                                Label(song.displayName, systemImage: selected.contains(where: { $0.uri == song.uri })
                                    ? "checkmark.circle.fill" : "circle")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !selected.isEmpty {
                        LyssnaSection("Selected tracks") {
                            ForEach(selected) { song in
                                Button(song.displayName, systemImage: "xmark.circle") { toggle(song) }
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .lyssnaPage("Assign lyrics", close: { dismiss() }) {
                Button("Save") {
                    do { try apply(track, selected); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(LyssnaButtonStyle(primary: true))
                .disabled(track.spotifyTrackURI == nil && selected.isEmpty)
            }
        }
        .onAppear { if query.isEmpty { query = issue.query } }
        .task(id: query) { [query] in
            results = []
            searching = !query.stripped.isEmpty && playback.searchRecordings != nil
            guard searching else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let songs = await playback.searchLyricTracks(query)
            guard !Task.isCancelled else { return }
            results = songs
            searching = false
        }
    }

    private func toggle(_ song: Song) {
        if let index = selected.firstIndex(where: { $0.uri == song.uri }) { selected.remove(at: index) }
        else { selected.append(song) }
    }
}

private struct SettingsTransferScreen: View {
    let session: LyssnaSession
    @State private var importing = false
    @State private var exporting = false
    @State private var export: LyssnaFile?
    @State private var notice: String?

    var body: some View {
        LyssnaList {
            LyssnaSection {
                Button("Import settings", systemImage: "square.and.arrow.down") { importing = true }
                Button("Export settings", systemImage: "square.and.arrow.up") {
                    do {
                        export = LyssnaFile(try session.library.transferData(settings: session.preferences.values))
                        exporting = true
                    } catch { notice = error.localizedDescription }
                }
            } footer: {
                Text("Transfer compatible preferences, timing offsets, and saved lyrics with Lyssna for Desktop.")
            }
        }
        .lyssnaPage("Settings transfer")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let data = try externalData(url, maxBytes: 100_000_000)
                let songs = [session.playback.song].compactMap { $0 } + session.playback.queue
                let report = try session.library.importTransfer(data, into: session.preferences, matching: songs)
                session.localLyricsChanged()
                notice = importReport(report)
            } catch { notice = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: .json, defaultFilename: "Lyssna Settings") { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .lyssnaNotice("Settings transfer", message: $notice)
    }
}

let lyricTypes: [UTType] = [.xml, .plainText, .json] + ["ttml"].compactMap { UTType(filenameExtension: $0) }
    + TimedLyricFormat.allCases.map(\.contentType)

extension TimedLyricFormat {
    var contentType: UTType { UTType(filenameExtension: rawValue, conformingTo: .plainText) ?? .plainText }
}

func externalData(_ url: URL, maxBytes: Int) throws -> Data {
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
    guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
    return data
}

private func importReport(_ report: BulkImportResult) -> String {
    let summary = "Saved \(report.imported) lyric files."
    let issues = report.issues.prefix(5).map { "\($0.name) · \($0.reason)" }
    let more = report.issues.count > issues.count ? ["\(report.issues.count - issues.count) more skipped"] : []
    return ([summary] + issues + more).joined(separator: "\n")
}
