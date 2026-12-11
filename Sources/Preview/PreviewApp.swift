import SwiftUI

@main struct PreviewApp: App {
    @State private var demo = PreviewPlayback()
    @State private var showCreator = false
    @State private var menuVisible = ProcessInfo.processInfo.arguments.contains("--menu")
    @State private var menuOpenedSettings = false
    @State private var showConfirmation = ProcessInfo.processInfo.arguments.contains("--confirmation")
    private let arguments = ProcessInfo.processInfo.arguments

    private var demoTime: TimeInterval {
        guard let index = arguments.firstIndex(of: "--time"), arguments.indices.contains(index + 1),
              let value = Double(arguments[index + 1]), value.isFinite else { return 8.2 }
        return max(0, value)
    }

    private var initialSheet: StageSheet? {
        if arguments.contains("--files") { return .files }
        if arguments.contains("--track") { return .track }
        return nil
    }

    private var mode: StageMode? {
        if arguments.contains("--cinema") { return .cinema }
        if arguments.contains("--floating") { return .floating }
        return nil
    }

    var body: some Scene {
        WindowGroup {
            LyssnaRoot(session: demo.session, initialScreen: arguments.contains("--settings") ? .settings : .lyrics,
                       modeOverride: mode, initialSheet: initialSheet, opensSongTiming: arguments.contains("--timing"))
                .overlay {
                    if arguments.contains("--loading") {
                        LoadingLyrics().padding(.horizontal, 20).padding(.vertical, 60)
                            .background(LyssnaColor.panel.ignoresSafeArea())
                    }
                    if menuVisible {
                        LyssnaEntryMenu(atBottom: false, close: { menuVisible = false }) { settings in
                            menuVisible = false
                            menuOpenedSettings = settings
                        }
                    }
                }
                .lyssnaPrompt(showConfirmation
                    ? LyssnaPrompt(title: "Remove saved lyrics?", message: "Afterlight", button: "Remove",
                                  cancel: "Cancel", destructive: true)
                    : nil) { showConfirmation = false }
                .sheet(isPresented: $menuOpenedSettings) { SettingsScreen(session: demo.session) }
                .task {
                    demo.start(playing: arguments.contains("--play"), time: demoTime,
                               gravity: arguments.contains("--gravity"), snowfall: arguments.contains("--snow"))
                    if arguments.contains("--creator") {
                        await demo.session.load(demo.session.request)
                        if !Task.isCancelled { showCreator = true }
                    }
                }
                .sheet(isPresented: $showCreator) { CreatorSheet(session: demo.session) }
        }
        WindowGroup(id: "lyssna-cinema") {
            LyssnaRoot(session: demo.session, modeOverride: .cinema)
                .onAppear { demo.start(playing: arguments.contains("--play"), time: demoTime) }
        }
    }
}

@MainActor private final class PreviewPlayback {
    let session = LyssnaSession(preview: true)

    private let songs = [
        Song(uri: "preview:afterlight", title: "Afterlight", artist: "June Current", album: "Low Orbit", duration: 61, releaseYear: 2026),
        Song(uri: "preview:shore", title: "A Second Shore", artist: "June Current", album: "Low Orbit", duration: 49),
        Song(uri: "preview:interlude", title: "Transit · Interlude", artist: "June Current", album: "Low Orbit", duration: 24)
    ]
    private var index = 0
    private var started = false

    func start(playing: Bool, time: TimeInterval, gravity: Bool = false, snowfall: Bool = false) {
        guard !started else { return }
        started = true
        if gravity { session.preferences.values.effects.insert(.gravity) }
        let afterlight = [
            line("When the blue goes quiet", 0, 4.9, translation: "Quand le bleu se tait"),
            line("We trace the coast in silver", 5.2, 10.6, translation: "On dessine la côte en argent"),
            line("In silver", 8.0, 11.2, singer: .duet, backing: true),
            line("Window down, the air comes in", 11.7, 17.4),
            line("I wrote your name on moving water", 18, 23, singer: .duet),
            line("And let it find the sea", 23.8, 29.4, singer: .duet),
            line("Afterlight, afterlight", 34, 39.5, section: "Chorus"),
            line("Even the dark remembers", 40.3, 45.9),
            line("灯りはまだここに", 46, 52.5, singer: .third, translation: "The light is still here",
                 romanization: "Akari wa mada koko ni"),
            line("All the way back home", 53.4, 60)
        ]
        let shore = [
            LyricLine(text: "The shore grows farther as I walk", start: 0, end: 6),
            LyricLine(text: "The tide unthreads the footprints", start: 7, end: 13),
            LyricLine(text: "I turn and see a hundred windows", start: 14, end: 20.5, singer: .duet),
            LyricLine(text: "Where the sea used to be", start: 21, end: 26.9),
            LyricLine(text: "There is room to start again", start: 31, end: 38),
            LyricLine(text: "On a second shore", start: 40, end: 48)
        ]
        var afterlightLyrics = LyricDocument(lines: afterlight, timing: .word, contributors: ["June Current"],
                                            writers: ["June Current"])
        if snowfall {
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            afterlightLyrics.winterSchedule = WinterSchedule(fits: true,
                starts: date.string(from: Date().addingTimeInterval(-3600)),
                ends: date.string(from: Date().addingTimeInterval(3600)))
        }
        session.acceptPreviewLyrics(afterlightLyrics, for: songs[0])
        session.acceptPreviewLyrics(LyricDocument(lines: shore, timing: .line, contributors: ["June Current"]), for: songs[1])
        session.acceptPreviewLyrics(LyricDocument(instrumental: true), for: songs[2])

        let playback = session.playback
        playback.commandAction = { [weak self] command in
            guard let self else { return false }
            switch command {
            case .toggle:
                let time = self.session.playback.elapsed
                self.select(self.index, time: time >= self.songs[self.index].duration ? 0 : time,
                            rate: self.session.playback.playing ? 0 : 1)
            case .previous:
                self.select((self.index + self.songs.count - 1) % self.songs.count, time: 0, rate: 1)
            case .next:
                self.select((self.index + 1) % self.songs.count, time: 0, rate: 1)
            case .jumpDJ, .toggleShuffle, .cycleRepeat:
                return false
            }
            return true
        }
        playback.seekAction = { _ in true }
        select(0, time: time, rate: playing ? 1 : 0)
    }

    private func select(_ index: Int, time: Double, rate: Double) {
        self.index = index
        session.playback.receive(songs[index], time: time, rate: rate, queue: Array(songs.dropFirst(index + 1)))
    }

    private func line(_ text: String, _ start: Double, _ end: Double, singer: Singer = .lead,
                      backing: Bool = false, section: String? = nil, translation: String = "", romanization: String = "") -> LyricLine {
        let tokens = text.split(separator: " ")
        let span = (end - start) / Double(max(tokens.count, 1))
        let words = tokens.enumerated().map { index, token in
            LyricWord(text: (index == 0 ? "" : " ") + token, start: start + Double(index) * span,
                      end: start + Double(index + 1) * span)
        }
        return LyricLine(text: text, start: start, end: end, words: words, translation: translation,
                         romanization: romanization, singer: singer, backing: backing, section: section)
    }
}
