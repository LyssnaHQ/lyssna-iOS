import Combine
import Foundation

enum LyricReviewerMode: String, CaseIterable, Codable, Identifiable {
    case off, temporary, always

    var id: Self { self }

    var title: String {
        switch self {
        case .off: return "Off"
        case .temporary: return "Temporary imports"
        case .always: return "Always"
        }
    }
}

enum PinnedCreditMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case contributors = "Without songwriters"
    case full = "Full credits"

    var id: Self { self }
}

struct LyssnaSettings: Codable, Equatable {
    static let defaultMarkerRGB = 0xd4b80f
    var mode: StageMode = .stage
    var background: StageBackground = .animated
    var backgroundBrightness = 1.0
    var backgroundBlur = 0.0
    var font: StageFont = .inter
    var interfaceFont: StageFont = .metropolis
    var customLyricsFont = true
    var customInterfaceFont = true
    var recentFonts = [StageFont]()
    private var fontDefaultsRevision = 1
    var fontSize = 1.0
    var glass = false
    var glassSeekBar = false
    var reduceLyricMotion = false
    var follow = true
    var showFollowButton = true
    var followLead = 0.2
    var smoothScroll = true
    var lyricAlignment: LyricAlignment = .natural
    var flipDuet = false
    var wideDuet = true
    var wordCase: LyricWordCase = .original
    var artworkOnRight = false
    var showArtwork = true
    var coverCrossfade = true
    var nowPlayingAmbience = true
    var hideNowPlayingLyrics = false
    var hideEmptyNowPlayingLyrics = false
    var showCanvas = true
    var showMotionCovers = true
    var motionCoversReplaceAlbum = false
    var showUpcoming = true
    var snowfall = true
    var compactLyrics = false
    var showSectionHeaders = false
    var showSingerColors = true
    var creditsFollowLyrics = true
    var showLyricHover = false
    var showLoadingLyrics = true
    var showUnavailableLyrics = true
    var toolbarAtBottom = false
    var yearPosition: StageYearPosition = .left
    var cinemaControls: CinemaControlVisibility = .none
    var rememberFullscreenMode = false
    var fullscreenKeyboardShortcut = false
    var escapeClosesLyrics = false
    var animateFullscreenClose = false
    var volumePosition: StageVolumePosition = .off
    var animationFrameRate = 60
    var showLyricCacheButton = true
    var lyricCacheAction: LyricCacheAction = .song
    var simpleLyrics = false
    var minimalLyrics = false
    var keepOverlaps = true
    var highlighterRGB = Self.defaultMarkerRGB
    var useSingerColors = false
    var pulseOpacity = 0.4
    var gravityLinks = true
    var gravitySeekCompensation = true
    var gravityDensity = 100.0
    var gravityLinkWidth = 100.0
    var pinnedCredits = true
    var pinnedWriters = false
    var offset: TimeInterval = 0
    var songOffsets = [String: TimeInterval]()
    var effects = Set<LyricEffect>()
    var pinnedEffects = Set<LyricEffect>()
    var pinnedPickers = Set<LyricQuickPicker>()
    var romanizationBelow = true
    var romajiAsWritten = true
    var discordCreditUsernames = false
    var translationBelow = true
    var onlineLyricTranslations = false
    var sourceOrder = LyricSource.defaultOrder
    var disabledSources: Set<LyricSource> = [.lrclib, .netease]
    var preferredSources = [String: LyricSource]()
    var displayUncuratedLyrics = false
    var autoMatchLocalRecordings = true
    var allowLrcRedModelTiming = false
    var syncPreference: LyricSyncPreference = .off
    var estimatePlainLines = false
    var estimateWords = false
    var animatorPreset: LyricAnimatorPreset = .lyssna
    var motion = MotionPreset()
    var motionPresets = [String: MotionPreset]()
    var declutter: Set<DeclutterItem> = [.homePromos, .homePreviews, .playerExtras, .playerAssistant, .searchPreviews]
    var cleanLinks = true
    var spotifyShareActions = true
    var collectLyricDiagnostics = false
    var performancePauseCoverArt = false
    var performancePauseOffscreen = false
    var reportLyssnaActivity = false
    var rememberSettingsPage = true
    var allowHiddenSettings = false
    var hiddenSettingsPages = Set<String>()
    var hiddenSettingsControls = [String: String]()
    var showSettingsHideButtons = true
    var reviewer: LyricReviewerMode = .off

    var enabledSources: [LyricSource] { sourceOrder.filter { !disabledSources.contains($0) } }
    var markerRGB: Int? { useSingerColors ? nil : highlighterRGB }
    var activeMotion: MotionPreset { animatorPreset.values(custom: motion) }
    var usesAppleStyleMotion: Bool {
        animatorPreset == .appleStyle && !simpleLyrics && !effects.contains(.highlighter)
    }
    var appleArtworkPlacement: AppleArtworkPlacement {
        get { showMotionCovers ? (motionCoversReplaceAlbum ? .cover : .canvas) : .off }
        set {
            showMotionCovers = newValue != .off
            motionCoversReplaceAlbum = newValue == .cover
        }
    }
    var sectionDisplay: LyricSectionDisplay {
        get { showSectionHeaders ? .on : showSingerColors ? .colors : .off }
        set {
            showSectionHeaders = newValue == .on
            showSingerColors = newValue != .off
        }
    }
    var romanizationMode: LyricLanguageMode {
        get { languageMode(.romanization, below: romanizationBelow) }
        set { setLanguageMode(newValue, for: .romanization, below: \.romanizationBelow) }
    }
    var translationMode: LyricLanguageMode {
        get { languageMode(.translations, below: translationBelow) }
        set { setLanguageMode(newValue, for: .translations, below: \.translationBelow) }
    }
    var pinnedCreditMode: PinnedCreditMode {
        get { !pinnedCredits ? .off : (pinnedWriters ? .full : .contributors) }
        set {
            pinnedCredits = newValue != .off
            pinnedWriters = newValue == .full
        }
    }

    var effectiveLyricFont: StageFont { customLyricsFont ? font : .system }
    var effectiveInterfaceFont: StageFont { customInterfaceFont ? interfaceFont : .system }

    func applyingLyricFont(_ font: StageFont) -> Self {
        var copy = self
        copy.font = font
        return copy
    }

    init() {}

    init(from decoder: any Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? container.decode(T.self, forKey: key)) ?? fallback
        }
        mode = value(.mode, mode)
        background = value(.background, background)
        backgroundBrightness = value(.backgroundBrightness, backgroundBrightness)
        backgroundBlur = value(.backgroundBlur, backgroundBlur)
        font = value(.font, font)
        interfaceFont = value(.interfaceFont, interfaceFont)
        customLyricsFont = value(.customLyricsFont, customLyricsFont)
        customInterfaceFont = value(.customInterfaceFont, customInterfaceFont)
        recentFonts = value(.recentFonts, recentFonts)
        if value(.fontDefaultsRevision, 0) < 1 {
            if font == .rounded { font = .inter }
            if interfaceFont == .system { interfaceFont = .metropolis }
        }
        fontSize = value(.fontSize, fontSize)
        glass = value(.glass, glass)
        glassSeekBar = value(.glassSeekBar, glassSeekBar)
        reduceLyricMotion = value(.reduceLyricMotion, reduceLyricMotion)
        follow = value(.follow, follow)
        showFollowButton = value(.showFollowButton, showFollowButton)
        followLead = value(.followLead, followLead)
        smoothScroll = value(.smoothScroll, smoothScroll)
        lyricAlignment = value(.lyricAlignment, lyricAlignment)
        flipDuet = value(.flipDuet, flipDuet)
        wideDuet = value(.wideDuet, wideDuet)
        wordCase = value(.wordCase, wordCase)
        artworkOnRight = value(.artworkOnRight, artworkOnRight)
        showArtwork = value(.showArtwork, showArtwork)
        coverCrossfade = value(.coverCrossfade, coverCrossfade)
        nowPlayingAmbience = value(.nowPlayingAmbience, nowPlayingAmbience)
        hideNowPlayingLyrics = value(.hideNowPlayingLyrics, hideNowPlayingLyrics)
        hideEmptyNowPlayingLyrics = value(.hideEmptyNowPlayingLyrics, hideEmptyNowPlayingLyrics)
        showCanvas = value(.showCanvas, showCanvas)
        showMotionCovers = value(.showMotionCovers, showMotionCovers)
        motionCoversReplaceAlbum = value(.motionCoversReplaceAlbum, motionCoversReplaceAlbum)
        showUpcoming = value(.showUpcoming, showUpcoming)
        snowfall = value(.snowfall, snowfall)
        compactLyrics = value(.compactLyrics, compactLyrics)
        showSectionHeaders = value(.showSectionHeaders, showSectionHeaders)
        showSingerColors = value(.showSingerColors, showSingerColors)
        creditsFollowLyrics = value(.creditsFollowLyrics, creditsFollowLyrics)
        showLyricHover = value(.showLyricHover, showLyricHover)
        showLoadingLyrics = value(.showLoadingLyrics, showLoadingLyrics)
        showUnavailableLyrics = value(.showUnavailableLyrics, showUnavailableLyrics)
        toolbarAtBottom = value(.toolbarAtBottom, toolbarAtBottom)
        yearPosition = value(.yearPosition, yearPosition)
        cinemaControls = value(.cinemaControls, cinemaControls)
        rememberFullscreenMode = value(.rememberFullscreenMode, rememberFullscreenMode)
        fullscreenKeyboardShortcut = value(.fullscreenKeyboardShortcut, fullscreenKeyboardShortcut)
        escapeClosesLyrics = value(.escapeClosesLyrics, escapeClosesLyrics)
        animateFullscreenClose = value(.animateFullscreenClose, animateFullscreenClose)
        volumePosition = value(.volumePosition, volumePosition)
        animationFrameRate = value(.animationFrameRate, animationFrameRate)
        showLyricCacheButton = value(.showLyricCacheButton, showLyricCacheButton)
        lyricCacheAction = value(.lyricCacheAction, lyricCacheAction)
        simpleLyrics = value(.simpleLyrics, simpleLyrics)
        minimalLyrics = value(.minimalLyrics, minimalLyrics)
        keepOverlaps = value(.keepOverlaps, keepOverlaps)
        highlighterRGB = value(.highlighterRGB, highlighterRGB)
        useSingerColors = value(.useSingerColors, useSingerColors)
        pulseOpacity = value(.pulseOpacity, pulseOpacity)
        gravityLinks = value(.gravityLinks, gravityLinks)
        gravitySeekCompensation = value(.gravitySeekCompensation, gravitySeekCompensation)
        gravityDensity = value(.gravityDensity, gravityDensity)
        gravityLinkWidth = value(.gravityLinkWidth, gravityLinkWidth)
        pinnedCredits = value(.pinnedCredits, pinnedCredits)
        pinnedWriters = value(.pinnedWriters, pinnedWriters)
        offset = value(.offset, offset)
        songOffsets = value(.songOffsets, songOffsets)
        effects = value(.effects, effects)
        pinnedEffects = value(.pinnedEffects, pinnedEffects)
        pinnedPickers = value(.pinnedPickers, pinnedPickers)
        romanizationBelow = value(.romanizationBelow, romanizationBelow)
        romajiAsWritten = value(.romajiAsWritten, romajiAsWritten)
        discordCreditUsernames = value(.discordCreditUsernames, discordCreditUsernames)
        translationBelow = value(.translationBelow, translationBelow)
        onlineLyricTranslations = value(.onlineLyricTranslations, onlineLyricTranslations)
        sourceOrder = value(.sourceOrder, sourceOrder)
        if sourceOrder == LyricSource.allCases.filter({ $0 != .unison }) { sourceOrder = LyricSource.defaultOrder }
        disabledSources = value(.disabledSources, disabledSources)
        preferredSources = value(.preferredSources, preferredSources)
        displayUncuratedLyrics = value(.displayUncuratedLyrics, displayUncuratedLyrics)
        autoMatchLocalRecordings = value(.autoMatchLocalRecordings, autoMatchLocalRecordings)
        allowLrcRedModelTiming = value(.allowLrcRedModelTiming, allowLrcRedModelTiming)
        syncPreference = value(.syncPreference, syncPreference)
        estimatePlainLines = value(.estimatePlainLines, estimatePlainLines)
        estimateWords = value(.estimateWords, estimateWords)
        motion = value(.motion, motion)
        animatorPreset = value(.animatorPreset, motion == MotionPreset() ? .lyssna : .custom)
        motionPresets = value(.motionPresets, motionPresets)
        declutter = value(.declutter, declutter)
        cleanLinks = value(.cleanLinks, cleanLinks)
        spotifyShareActions = value(.spotifyShareActions, spotifyShareActions)
        collectLyricDiagnostics = value(.collectLyricDiagnostics, collectLyricDiagnostics)
        performancePauseCoverArt = value(.performancePauseCoverArt, performancePauseCoverArt)
        performancePauseOffscreen = value(.performancePauseOffscreen, performancePauseOffscreen)
        reportLyssnaActivity = value(.reportLyssnaActivity, reportLyssnaActivity)
        rememberSettingsPage = value(.rememberSettingsPage, rememberSettingsPage)
        allowHiddenSettings = value(.allowHiddenSettings, allowHiddenSettings)
        hiddenSettingsPages = value(.hiddenSettingsPages, hiddenSettingsPages)
        hiddenSettingsControls = value(.hiddenSettingsControls, hiddenSettingsControls)
        showSettingsHideButtons = value(.showSettingsHideButtons, showSettingsHideButtons)
        reviewer = value(.reviewer, reviewer)
        normalize()
    }

    mutating func normalize() {
        if !sourceOrder.contains(.unison), let apple = sourceOrder.firstIndex(of: .apple) {
            sourceOrder.insert(.unison, at: apple + 1)
        }
        var seen = Set<LyricSource>()
        sourceOrder = (sourceOrder + LyricSource.defaultOrder).filter { seen.insert($0).inserted }
        fontSize = bounded(fontSize, within: 0.5...2, fallback: 1)
        var seenFonts = Set<StageFont>()
        recentFonts = Array(recentFonts.filter { $0 != .system && seenFonts.insert($0).inserted }.prefix(12))
        hiddenSettingsControls = hiddenSettingsControls.filter {
            $0.key.utf8.count <= 100 && $0.key.wholeMatch(of: #/[A-Za-z0-9_.:-]+/#) != nil && $0.value.utf8.count <= 160
        }
        backgroundBrightness = bounded(backgroundBrightness, within: 0.2...1.5, fallback: 1)
        backgroundBlur = bounded(backgroundBlur, within: 0...1, fallback: 0)
        followLead = bounded(followLead, within: 0...1, fallback: 0.2)
        pulseOpacity = bounded(pulseOpacity, within: 0...1, fallback: 0.4)
        gravityDensity = bounded(gravityDensity, within: 50...150, fallback: 100)
        gravityLinkWidth = bounded(gravityLinkWidth, within: 10...100, fallback: 100)
        animationFrameRate = min(60, max(15, animationFrameRate))
        if !(0...0xffffff).contains(highlighterRGB) { highlighterRGB = Self.defaultMarkerRGB }
        offset = bounded(offset, within: -10...10, fallback: 0)
        songOffsets = songOffsets.filter { key, value in
            !key.isEmpty && key.utf8.count <= 512 && value.isFinite && abs(value) <= 10
        }
        motion.normalize()
        motionPresets = motionPresets.filter { !$0.key.stripped.isEmpty && $0.key.count <= 80 }
        for name in motionPresets.keys {
            motionPresets[name]?.normalize()
        }
    }

    private func bounded(_ value: Double, within range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }

    private func languageMode(_ effect: LyricEffect, below: Bool) -> LyricLanguageMode {
        guard effects.contains(effect) else { return .off }
        return below ? .inline : .replace
    }

    private mutating func setLanguageMode(_ mode: LyricLanguageMode, for effect: LyricEffect,
                                          below: WritableKeyPath<Self, Bool>) {
        if mode == .off {
            effects.remove(effect)
        } else {
            effects.insert(effect)
            self[keyPath: below] = mode == .inline
        }
    }
}

@MainActor
final class LyssnaPreferences: ObservableObject {
    static let shared = LyssnaPreferences()
    private static let key = "Lyssna.preferences.v1"
    static var hasSavedPreferences: Bool { UserDefaults.standard.data(forKey: key) != nil }
    static let settingsPageKey = "Lyssna.settings.lastPage"
    static let settingsScrollKey = "Lyssna.settings.scrollPositions"
    static let fullscreenModeKey = "Lyssna.stage.lastFullscreenMode"
    static let playbackLyricsButtonKey = "Lyssna.playbar.lyrics"
    static let playbackCinemaKey = "Lyssna.playbar.cinema"
    static let playbackCreatorKey = "Lyssna.playbar.creator"
    static let pauseCoverArtKey = "Lyssna.performance.pauseCoverArt"
    static let pauseOffscreenKey = "Lyssna.performance.pauseOffscreen"
    private let defaults: UserDefaults
    let fonts = FontLibrary.shared

    @Published var values: LyssnaSettings {
        didSet { persist(values) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let settings = try? JSONDecoder().decode(LyssnaSettings.self, from: data) {
            var restored = settings
            if !fonts.contains(restored.font) { restored.font = .inter }
            if !fonts.contains(restored.interfaceFont) { restored.interfaceFont = .metropolis }
            values = restored
        } else {
            values = LyssnaSettings()
        }
        mirror(values)
    }

    func reset(keepingPresets: Bool) {
        var fresh = LyssnaSettings()
        if keepingPresets { fresh.motionPresets = values.motionPresets }
        values = fresh
        for key in [Self.settingsPageKey, Self.settingsScrollKey, Self.fullscreenModeKey, Self.playbackLyricsButtonKey, Self.playbackCinemaKey, Self.playbackCreatorKey,
                    ConnectPreferences.nameKey, ConnectPreferences.airPlayKey, ConnectPreferences.pickerKey] {
            defaults.removeObject(forKey: key)
        }
    }

    private func persist(_ settings: LyssnaSettings) {
        var settings = settings
        settings.normalize()
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.key)
        }
        mirror(settings)
    }

    private func mirror(_ settings: LyssnaSettings) {
        for (key, enabled) in [(Self.pauseCoverArtKey, settings.performancePauseCoverArt),
                               (Self.pauseOffscreenKey, settings.performancePauseOffscreen)] {
            if defaults.bool(forKey: key) != enabled { defaults.set(enabled, forKey: key) }
        }
        let hiddenItems = settings.declutter.map(\.rawValue).sorted()
        if defaults.stringArray(forKey: "Lyssna.declutter") != hiddenItems {
            defaults.set(hiddenItems, forKey: "Lyssna.declutter")
            NotificationCenter.default.post(name: Notification.Name("LyssnaDeclutterDidChange"), object: nil)
        }
        if defaults.object(forKey: "Lyssna.cleanLinks") as? Bool != settings.cleanLinks {
            defaults.set(settings.cleanLinks, forKey: "Lyssna.cleanLinks")
        }
        if defaults.object(forKey: "Lyssna.spotifyShareActions") as? Bool != settings.spotifyShareActions {
            defaults.set(settings.spotifyShareActions, forKey: "Lyssna.spotifyShareActions")
        }
    }
}

enum DesktopPreferences {
    private static let maximumBlur = 48.0
    private static let backgrounds: [String: StageBackground] = [
        "animated": .animated, "static": .staticArt, "cover": .cover, "artist": .artist, "color": .color, "none": .none
    ]
    private static let pluginBackgrounds = [
        "off": "animated", "artistHeader": "artist", "coverArt": "cover",
        "color": "color", "none": "none", "legacy": "static", "default": "animated", "auto": "artist"
    ]
    private static let effectKeys: [LyricEffect: String] = [
        .highlighter: "lyrics_highlighter", .gravity: "space_gravity", .translations: "lyrics_translations",
        .romanization: "romanized", .pulse: "lyrics_visualiser", .rainbow: "lyrics_rainbow"
    ]
    private static let desktopFonts: [StageFont: String] = [
        .inter: "Inter", .metropolis: "Metropolis", .system: "", .rounded: "Arial Rounded MT Bold",
        .serif: "Times New Roman", .mono: "Courier New"
    ]
    private static let wordCases: [String: LyricWordCase] = [
        "off": .original, "lower": .lower, "upper": .upper,
        "Off": .original, "all lowercase": .lower, "ALL UPPERCASE": .upper, "gibberish": .gibberish
    ]

    static func export(_ settings: LyssnaSettings) -> [String: Any] {
        let background: String
        switch settings.background {
        case .animated, .canvas, .motionCover: background = "animated"
        case .staticArt: background = "static"
        case .cover: background = "cover"
        case .artist: background = "artist"
        case .color: background = "color"
        case .none: background = "none"
        }
        let wordCase: String
        switch settings.wordCase {
        case .original: wordCase = "off"
        case .lower: wordCase = "lower"
        case .upper: wordCase = "upper"
        case .gibberish: wordCase = "gibberish"
        }
        // iOS stores lyric delays. Desktop offsets advance its lyric clock.
        var result: [String: Any] = [
            "liquid_glass": settings.glass,
            "glass_seek": settings.glassSeekBar,
            "reduce_motion": settings.reduceLyricMotion,
            "lyrics_follow_button": settings.showFollowButton,
            "lyrics_section_display": settings.sectionDisplay.rawValue,
            "lyrics_credits_follow": settings.creditsFollowLyrics,
            "lyrics_line_hover": settings.showLyricHover,
            "lyrics_skeleton": settings.showLoadingLyrics,
            "lyrics_no_lyrics_notice": settings.showUnavailableLyrics,
            "lyrics_toolbar_bottom": settings.toolbarAtBottom,
            "lyrics_year_position": settings.yearPosition.rawValue,
            "fullscreen_always_show": settings.cinemaControls.rawValue,
            "fullscreen_remember_state": settings.rememberFullscreenMode,
            "fullscreen_f_shortcut": settings.fullscreenKeyboardShortcut,
            "lyrics_escape_exits": settings.escapeClosesLyrics,
            "fullscreen_animate_close": settings.animateFullscreenClose,
            "fullscreen_volume": settings.volumePosition.rawValue,
            "animation_fps_cap_enabled": settings.animationFrameRate < 60,
            "animation_fps_cap": settings.animationFrameRate,
            "lyrics_cache_button": settings.showLyricCacheButton,
            "lyrics_cache_action": settings.lyricCacheAction.rawValue,
            "gravity_link_width": settings.gravityLinkWidth,
            "lyric_size": settings.fontSize * 36,
            "lyric_font": settings.font == .inter ? "" : (desktopFonts[settings.font] ?? ""),
            "ui_font": settings.interfaceFont == .metropolis ? "" : (desktopFonts[settings.interfaceFont] ?? ""),
            "lyrics_font_enabled": settings.customLyricsFont && settings.font != .system,
            "custom_fonts_enabled": settings.customInterfaceFont && settings.interfaceFont != .system,
            "font_history": settings.recentFonts.compactMap { desktopFonts[$0] },
            "settings_remember_place": settings.rememberSettingsPage,
            "settings_allow_hiding": settings.allowHiddenSettings,
            "settings_hide_buttons": settings.showSettingsHideButtons,
            "hidden_settings": settings.hiddenSettingsControls.keys.filter { !$0.hasPrefix("ios:") }.sorted(),
            "lyric_offset_ms": -settings.offset * 1_000,
            "lyric_song_offsets": settings.songOffsets.mapValues { -$0 * 1_000 },
            "lyrics_pinned_footer": !settings.pinnedCredits ? "off" : (settings.pinnedWriters ? "full" : "no_writers"),
            "lyrics_background": background,
            "lyrics_background_brightness": settings.backgroundBrightness * 100,
            "lyrics_background_blur": settings.backgroundBlur * maximumBlur,
            "lyrics_right_align": settings.lyricAlignment == .trailing,
            "lyrics_flip_duet": settings.flipDuet,
            "lyrics_wide_duet": settings.wideDuet,
            "lyrics_artwork_right": settings.artworkOnRight,
            "lyrics_up_next": settings.showUpcoming,
            "lyrics_word_filter": wordCase,
            "lyrics_display_uncurated": settings.displayUncuratedLyrics,
            "lrcred_allow_ai_syncs": settings.allowLrcRedModelTiming,
            "lyrics_apple_sync_preference": settings.syncPreference.rawValue,
            "romanization_below": settings.romanizationBelow,
            "romaji_as_written": settings.romajiAsWritten,
            "lyrics_discord_usernames": settings.discordCreditUsernames,
            "lyrics_translation_below": settings.translationBelow,
            "lyrics_early_scroll": settings.followLead > 0,
            "lyrics_early_scroll_ms": settings.followLead * 1_000,
            "lyrics_smooth_scroll": settings.smoothScroll,
            "lyrics_compact": settings.compactLyrics,
            "lyrics_simple": settings.simpleLyrics,
            "lyrics_minimal": settings.minimalLyrics,
            "lyrics_keep_overlaps": settings.keepOverlaps,
            "lyrics_visualiser_opacity": settings.pulseOpacity * 100,
            "lyrics_hide_artwork": !settings.showArtwork,
            "cover_animation": settings.coverCrossfade,
            "npv_ambience": settings.nowPlayingAmbience,
            "lyrics_hide_npv": settings.hideNowPlayingLyrics,
            "lyrics_hide_npv_empty": settings.hideEmptyNowPlayingLyrics,
            "canvas_lyrics": settings.showCanvas || settings.background == .canvas,
            "animated_covers": settings.showMotionCovers || settings.background == .motionCover,
            "apple_animated_artwork": settings.appleArtworkPlacement.rawValue,
            "lyrics_snowfall": settings.snowfall,
            "gravity_links": settings.gravityLinks,
            "lyrics_seek_compensation": settings.gravitySeekCompensation,
            "gravity_word_density": settings.gravityDensity,
            "ttml_reviewer": settings.reviewer.rawValue,
            "experimental_word_sync": settings.estimateWords,
            "lyrics_source_order": settings.sourceOrder.map(\.rawValue),
            "lyrics_sources_disabled": settings.disabledSources.map(\.rawValue).sorted(),
            "pinned_lyric_effects": (
                settings.pinnedEffects.compactMap { effectKeys[$0] } + settings.pinnedPickers.map(\.rawValue)
            ).sorted()
        ]
        if let color = settings.markerRGB { result["lyrics_highlighter_color"] = String(format: "#%06x", color) }
        result["lyrics_animator"] = [
            "preset": settings.animatorPreset.rawValue,
            "custom": desktopMotion(settings.motion),
            "saved": settings.motionPresets.keys.sorted().compactMap { name -> [String: Any]? in
                guard let values = settings.motionPresets[name] else { return nil }
                return ["id": name, "name": name, "values": desktopMotion(values)]
            }
        ]
        for (effect, key) in effectKeys { result[key] = settings.effects.contains(effect) }
        return result
    }

    static func update(_ base: LyssnaSettings, standalone: [String: Any], plugin: [String: Any]?) -> LyssnaSettings {
        var settings = base
        var values = standalone
        if let plugin {
            let pluginSettings = plugin["settings"] as? [String: Any] ?? [:]
            let state = plugin["uiState"] as? [String: Any] ?? [:]
            for (key, desktop) in [
                ("liquidGlassDialogs", "liquid_glass"), ("showScrollToActiveButton", "lyrics_follow_button"),
                ("playbackOffset", "lyric_offset_ms"), ("spaceGravityMode", "space_gravity"),
                ("enableExperimentalWordSync", "experimental_word_sync"), ("lyricsSourceOrder", "lyrics_source_order"),
                ("disabledLyricsSources", "lyrics_sources_disabled"), ("pinnedFooterMode", "lyrics_pinned_footer"),
                ("staticBackgroundBlur", "lyrics_background_blur"), ("rightAlignLyrics", "lyrics_right_align"),
                ("duetLinePadding", "lyrics_wide_duet"), ("memeFormat", "lyrics_word_filter"),
                ("scrollLeadEnabled", "lyrics_early_scroll"), ("scrollLeadMs", "lyrics_early_scroll_ms")
            ] {
                if let value = pluginSettings[key] { values[desktop] = value }
            }
            if let raw = pluginSettings["staticBackgroundMode"] as? String { values["lyrics_background"] = pluginBackgrounds[raw] }
            if let size = pluginSettings["lyricsSize"] as? Double { values["lyric_size"] = size * 36 / 100 }
            if let font = pluginSettings["customFont"] as? String { values["lyric_font"] = font }
            if let enabled = pluginSettings["customFontEnabled"] as? Bool { values["lyrics_font_enabled"] = enabled }
            if let romanized = state["romanization"] { values["romanized"] = romanized }
            if let compact = state["forceCompactMode"] { values["lyrics_compact"] = compact }
            if let offsets = plugin["songOffsets"] { values["lyric_song_offsets"] = offsets }
        }

        if let background = values["lyrics_background"] as? String, let mode = backgrounds[background] {
            settings.background = mode
        }
        if let brightness = values["lyrics_background_brightness"] as? Double { settings.backgroundBrightness = brightness / 100 }
        if let blur = values["lyrics_background_blur"] as? Double { settings.backgroundBlur = blur / maximumBlur }
        if let right = values["lyrics_right_align"] as? Bool { settings.lyricAlignment = right ? .trailing : .natural }
        if let flip = values["lyrics_flip_duet"] as? Bool { settings.flipDuet = flip }
        if let wide = values["lyrics_wide_duet"] as? Bool { settings.wideDuet = wide }
        if let right = values["lyrics_artwork_right"] as? Bool { settings.artworkOnRight = right }
        if let upcoming = values["lyrics_up_next"] as? Bool { settings.showUpcoming = upcoming }
        if let filter = values["lyrics_word_filter"] as? String { settings.wordCase = wordCases[filter] ?? .original }
        if let uncurated = values["lyrics_display_uncurated"] as? Bool { settings.displayUncuratedLyrics = uncurated }
        if let modelTiming = values["lrcred_allow_ai_syncs"] as? Bool { settings.allowLrcRedModelTiming = modelTiming }
        if let raw = values["lyrics_apple_sync_preference"] as? String, let preference = LyricSyncPreference(rawValue: raw) {
            settings.syncPreference = preference
        }
        if let below = values["romanization_below"] as? Bool { settings.romanizationBelow = below }
        if let written = values["romaji_as_written"] as? Bool { settings.romajiAsWritten = written }
        if let usernames = values["lyrics_discord_usernames"] as? Bool { settings.discordCreditUsernames = usernames }
        if let below = values["lyrics_translation_below"] as? Bool { settings.translationBelow = below }
        if values["lyrics_early_scroll"] as? Bool == false {
            settings.followLead = 0
        } else if let lead = values["lyrics_early_scroll_ms"] as? Double {
            settings.followLead = lead / 1_000
        } else if values["lyrics_early_scroll"] as? Bool == true, settings.followLead == 0 {
            settings.followLead = LyssnaSettings().followLead
        }
        if let compact = values["lyrics_compact"] as? Bool { settings.compactLyrics = compact }
        if let smooth = values["lyrics_smooth_scroll"] as? Bool { settings.smoothScroll = smooth }
        if let simple = values["lyrics_simple"] as? Bool { settings.simpleLyrics = simple }
        if let minimal = values["lyrics_minimal"] as? Bool { settings.minimalLyrics = minimal }
        if let overlaps = values["lyrics_keep_overlaps"] as? Bool { settings.keepOverlaps = overlaps }
        if let opacity = values["lyrics_visualiser_opacity"] as? Double { settings.pulseOpacity = opacity / 100 }
        if let color = values["lyrics_highlighter_color"] as? String, color.count == 7, color.hasPrefix("#"),
           let rgb = Int(color.dropFirst(), radix: 16) {
            settings.highlighterRGB = rgb
            settings.useSingerColors = false
        }
        if let hidden = values["lyrics_hide_artwork"] as? Bool { settings.showArtwork = !hidden }
        if let fade = values["cover_animation"] as? Bool { settings.coverCrossfade = fade }
        if let ambience = values["npv_ambience"] as? Bool { settings.nowPlayingAmbience = ambience }
        if let hidden = values["lyrics_hide_npv"] as? Bool { settings.hideNowPlayingLyrics = hidden }
        if let hidden = values["lyrics_hide_npv_empty"] as? Bool { settings.hideEmptyNowPlayingLyrics = hidden }
        if let canvas = values["canvas_lyrics"] as? Bool { settings.showCanvas = canvas }
        if let motion = values["animated_covers"] as? Bool { settings.showMotionCovers = motion }
        if let raw = values["apple_animated_artwork"] as? String, let placement = AppleArtworkPlacement(rawValue: raw) {
            settings.appleArtworkPlacement = placement
        }
        if let snowfall = values["lyrics_snowfall"] as? Bool { settings.snowfall = snowfall }
        if let links = values["gravity_links"] as? Bool { settings.gravityLinks = links }
        if let compensation = values["lyrics_seek_compensation"] as? Bool { settings.gravitySeekCompensation = compensation }
        if let density = values["gravity_word_density"] as? Double { settings.gravityDensity = density }
        if let value = values["liquid_glass"] as? Bool { settings.glass = value }
        if let value = values["glass_seek"] as? Bool { settings.glassSeekBar = value }
        if let value = values["reduce_motion"] as? Bool { settings.reduceLyricMotion = value }
        if let value = values["lyrics_follow_button"] as? Bool { settings.showFollowButton = value }
        if let raw = values["lyrics_section_display"] as? String, let display = LyricSectionDisplay(rawValue: raw) {
            settings.sectionDisplay = display
        } else if let headers = values["lyrics_section_display"] as? Bool {
            settings.sectionDisplay = headers ? .on : .off
        }
        if let value = values["lyrics_credits_follow"] as? Bool { settings.creditsFollowLyrics = value }
        if let value = values["lyrics_line_hover"] as? Bool { settings.showLyricHover = value }
        if let value = values["lyrics_skeleton"] as? Bool { settings.showLoadingLyrics = value }
        if let value = values["lyrics_no_lyrics_notice"] as? Bool { settings.showUnavailableLyrics = value }
        if let value = values["lyrics_toolbar_bottom"] as? Bool { settings.toolbarAtBottom = value }
        if let raw = values["lyrics_year_position"] as? String, let position = StageYearPosition(rawValue: raw) {
            settings.yearPosition = position
        }
        if let raw = values["fullscreen_always_show"] as? String, let controls = CinemaControlVisibility(rawValue: raw) {
            settings.cinemaControls = controls
        }
        if let remember = values["fullscreen_remember_state"] as? Bool { settings.rememberFullscreenMode = remember }
        if let shortcut = values["fullscreen_f_shortcut"] as? Bool { settings.fullscreenKeyboardShortcut = shortcut }
        if let escape = values["lyrics_escape_exits"] as? Bool { settings.escapeClosesLyrics = escape }
        if let animate = values["fullscreen_animate_close"] as? Bool { settings.animateFullscreenClose = animate }
        if let raw = values["fullscreen_volume"] as? String, let position = StageVolumePosition(rawValue: raw) {
            settings.volumePosition = position
        }
        if values["animation_fps_cap_enabled"] as? Bool == false { settings.animationFrameRate = 60 }
        else if let value = values["animation_fps_cap"] as? Int { settings.animationFrameRate = value }
        if let value = values["lyrics_cache_button"] as? Bool { settings.showLyricCacheButton = value }
        if let raw = values["lyrics_cache_action"] as? String, let action = LyricCacheAction(rawValue: raw) {
            settings.lyricCacheAction = action
        }
        if let value = values["gravity_link_width"] as? Double { settings.gravityLinkWidth = value }
        if let value = values["lyric_size"] as? Double { settings.fontSize = value / 36 }
        if let enabled = values["lyrics_font_enabled"] as? Bool { settings.customLyricsFont = enabled }
        if let enabled = values["custom_fonts_enabled"] as? Bool { settings.customInterfaceFont = enabled }
        if let font = font(from: values["lyric_font"], default: .inter) { settings.font = font }
        if let font = font(from: values["ui_font"], default: .metropolis) { settings.interfaceFont = font }
        if let history = strings(values["font_history"]) {
            let imported = history.prefix(12).compactMap { font(from: $0, default: .system) }
            settings.recentFonts = imported + settings.recentFonts
        }
        if let enabled = values["settings_remember_place"] as? Bool { settings.rememberSettingsPage = enabled }
        if let enabled = values["settings_allow_hiding"] as? Bool { settings.allowHiddenSettings = enabled }
        if let enabled = values["settings_hide_buttons"] as? Bool { settings.showSettingsHideButtons = enabled }
        if let hidden = strings(values["hidden_settings"]) {
            let existing = settings.hiddenSettingsControls
            settings.hiddenSettingsControls = existing.filter { $0.key.hasPrefix("ios:") }
            for id in hidden.prefix(200) where id != "source-order" && !id.hasPrefix("ios:") {
                settings.hiddenSettingsControls[id] = existing[id] ?? id.replacingOccurrences(of: "_", with: " ").capitalized
            }
        }
        if let value = values["lyric_offset_ms"] as? Double { settings.offset = -value / 1_000 }
        if let value = values["lyrics_pinned_footer"] as? String {
            switch value.lowercased() {
            case "off": settings.pinnedCreditMode = .off
            case "no_writers", "no writers": settings.pinnedCreditMode = .contributors
            case "full": settings.pinnedCreditMode = .full
            default: break
            }
        }
        if let raw = values["ttml_reviewer"] as? String, let value = LyricReviewerMode(rawValue: raw) { settings.reviewer = value }
        if let value = values["experimental_word_sync"] as? Bool { settings.estimateWords = value }
        if let animator = values["lyrics_animator"] as? [String: Any] {
            if let raw = animator["preset"] as? String, let preset = LyricAnimatorPreset(rawValue: raw == "Bloom" ? "AppleStyle" : raw) {
                settings.animatorPreset = preset
            }
            if let custom = animator["custom"] as? [String: Double] {
                settings.motion = importedMotion(custom)
            }
            if let saved = animator["saved"] as? [[String: Any]] {
                for entry in saved {
                    if let name = entry["name"] as? String, let values = entry["values"] as? [String: Double] {
                        settings.motionPresets[name] = importedMotion(values)
                    }
                }
            }
        }
        if let offsets = values["lyric_song_offsets"] as? [String: Double] {
            for (id, offset) in offsets {
                if let uri = id.spotifyTrackURI, offset.isFinite, abs(offset) <= 10_000 {
                    settings.songOffsets[uri] = -offset / 1_000
                }
            }
        }
        if let raw = strings(values["lyrics_source_order"]) {
            settings.sourceOrder = raw.compactMap { LyricSource(rawValue: $0) }
        }
        if let raw = strings(values["lyrics_sources_disabled"]) {
            settings.disabledSources = Set(raw.compactMap { LyricSource(rawValue: $0) })
        }
        if let pinned = strings(values["pinned_lyric_effects"]) {
            settings.pinnedEffects = Set(effectKeys.compactMap { pinned.contains($0.value) ? $0.key : nil })
            settings.pinnedPickers = Set(pinned.compactMap(LyricQuickPicker.init(rawValue:)))
        }
        for (effect, key) in effectKeys {
            guard let enabled = values[key] as? Bool else { continue }
            if enabled { settings.effects.insert(effect) }
            else { settings.effects.remove(effect) }
        }
        settings.normalize()
        return settings
    }

    private static func font(from value: Any?, default defaultFont: StageFont) -> StageFont? {
        guard let raw = value as? String else { return nil }
        let name = raw.stripped.lowercased()
        if name.isEmpty { return defaultFont }
        let family = name.hasPrefix("lyssna ") ? String(name.dropFirst("lyssna ".count)) : name
        return desktopFonts.first { $0.value.lowercased() == family }?.key
    }

    private static func desktopMotion(_ input: MotionPreset) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: MotionParameter.desktop.map { ($0.rawValue, input[keyPath: $0.key]) })
    }

    private static func importedMotion(_ input: [String: Double]) -> MotionPreset {
        var result = MotionPreset()
        for parameter in MotionParameter.desktop {
            if let value = input[parameter.rawValue] { result[keyPath: parameter.key] = value }
        }
        result.normalize()
        return result
    }

    private static func strings(_ value: Any?) -> [String]? {
        if let list = value as? [String] { return list }
        guard let text = value as? String, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String].self, from: data)
    }
}
