import Foundation
import ObjectiveC.runtime
import SwiftUI
import UIKit

@MainActor
@objc(LyssnaSpotifyBridge)
final class LyssnaSpotifyBridge: NSObject {
    private static let session = LyssnaSession()
    private static var lyricsMountKey: UInt8 = 0
    private static let modals = NSMapTable<UIWindow, UIViewController>.weakToWeakObjects()
    private static let queueButton: AnyClass? = NSClassFromString("_TtCOOOE27Queue_QueueButtonElementKitO19LegacyUI_ECMCoreKit10Components21QueueButtonNowPlaying2UI7Private7Control")
    private static let connectButton: AnyClass? = NSClassFromString("_TtC23Connect_EntryPointsImpl17ConnectButtonView")
    private static let connectHolder: AnyClass? = NSClassFromString("_TtC23Connect_EntryPointsImpl37ConnectButtonOutputSwitcherViewHolder")

    @objc(bindSeek:command:)
    static func bindSeek(_ seek: @escaping (Double) -> Bool, command: @escaping (String) -> Bool) {
        session.playback.seekAction = seek
        session.playback.commandAction = { command($0.rawValue) }
    }

    @objc(bindCreatorPlaybackRefresh:)
    static func bindCreatorPlaybackRefresh(_ refresh: @escaping () -> Void) {
        session.autoCapture.refreshPlayback = refresh
    }

    @objc(bindRepeatMode:)
    static func bindRepeatMode(_ action: @escaping (String) -> Bool) {
        session.playback.setRepeatMode = { action($0.rawValue) }
    }

    @objc(bindPlaylistLoad:play:)
    static func bindPlaylist(load: @escaping (String, @escaping ([[String: String]]) -> Void) -> Bool,
                             play: @escaping (String, [[String: String]], Int, Bool) -> Bool) {
        session.playback.loadPlaylist = { uri, completion in
            load(uri) { rows in completion(rows.compactMap(PlaylistTrack.init)) }
        }
        session.playback.loadPlaylistLibrary = { uri, completion in
            load(uri) { rows in completion(rows.compactMap(PlaylistLibraryEntry.init)) }
        }
        session.playback.playPlaylist = { uri, rows, index, preserveOptions in
            play(uri, rows.map(\.hostRow), index, preserveOptions)
        }
    }

    @objc(bindRecordingSearch:)
    static func bindRecordingSearch(_ search: @escaping (String, @escaping ([[String: String]]) -> Void) -> Bool) {
        session.playback.searchRecordings = search
    }

    @objc(bindWrappedPlaylistLibrary:)
    static func bindWrappedPlaylistLibrary(_ library: @escaping (String, Bool, @escaping (Int) -> Void) -> Bool) {
        session.playback.wrappedPlaylistLibrary = library
    }

    @objc(installPlaylistPickerShortcuts:)
    static func installPlaylistPickerShortcuts(_ controller: UIViewController) {
        guard let read = session.playback.loadPlaylistLibrary else { return }
        PlaylistPickerShortcuts.install(in: controller.view, read: read)
    }

    @objc(bindTrackPlayback:)
    static func bindTrackPlayback(_ play: @escaping (String) -> Bool) {
        session.playback.playTrack = play
    }

    @objc(bindTrackLibrary:)
    static func bindTrackLibrary(_ library: @escaping (String, NSNumber?, @escaping (NSNumber?) -> Void) -> Bool) {
        session.playback.trackLibrary = library
    }

    @objc(bindDJPrompt:start:)
    static func bindDJPrompt(_ send: @escaping (String, String) -> Bool, start: @escaping (String) -> Bool) {
        session.playback.promptDJ = send
        session.playback.startDJPlaylist = start
    }

    @objc(isDJPlaylistURI:)
    static func isDJPlaylistURI(_ uri: String) -> Bool { DJPlaylist.contains(uri) }

    @objc(receiveTrack:position:rate:queue:context:)
    static func receiveTrack(_ track: [String: Any]?, position: Double, rate: Double, queue: [[String: Any]],
                             context: [String: Any]) {
        let narrating = context["narrating"] as? Bool ?? false
        let options: HostPlaybackOptions?
        if let shuffle = context["shuffle"] as? Bool, let raw = context["repeat"] as? String,
           let mode = HostPlaybackOptions.RepeatMode(rawValue: raw) {
            options = HostPlaybackOptions(shuffle: shuffle, repeatMode: mode,
                                          canShuffle: context["canShuffle"] as? Bool ?? false,
                                          canRepeat: context["canRepeat"] as? Bool ?? false)
        } else {
            options = nil
        }
        let current = narrating ? nil : track.flatMap(song)
        let playbackID = context["playback"] as? String
        session.playback.receive(current, time: position, rate: rate,
                                 queue: queue.compactMap(song), narrating: narrating,
                                 djActive: context["dj"] as? Bool ?? false, canJumpDJ: context["jump"] as? Bool ?? false,
                                 playbackID: playbackID, hostOptions: options,
                                 playlistURI: (context["playlist"] as? String).flatMap(PlaylistTrack.playlistURI),
                                 djPromptSession: context["djPromptSession"] as? String)
        session.autoCapture.receive(song: current, position: position, rate: rate, playbackID: playbackID)
        session.creatorRepeat.receive(session.playback)
    }

    @objc(receiveCreatorPlayback:position:rate:playbackID:)
    static func receiveCreatorPlayback(_ track: [String: Any]?, position: Double, rate: Double, playbackID: String?) {
        session.autoCapture.receive(song: track.flatMap(song), position: position, rate: rate, playbackID: playbackID)
    }

    @objc(openSettings:from:)
    static func openSettings(_ settings: Bool, from source: UIViewController) {
        guard let window = source.viewIfLoaded?.window else { return }
        present(settings: settings, in: window, origin: source)
    }

    @objc(openPlaybackShortcut:from:)
    static func openPlaybackShortcut(_ shortcut: String, from source: UIViewController) {
        guard let window = source.viewIfLoaded?.window else { return }
        switch shortcut {
        case "cinema": present(settings: false, in: window, origin: source, modeOverride: .cinema)
        case "creator":
            guard session.playback.song != nil else { return }
            present(settings: false, in: window, origin: source, initialSheet: .creator)
        default: return
        }
    }

    @objc(receiveHardwareKeyboardEvent:)
    static func receiveHardwareKeyboardEvent(_ event: UIPressesEvent) {
        CreatorKeyClock.receive(event)
    }

    @objc(openFullscreenFromHardwareKey)
    static func openFullscreenFromHardwareKey() -> Bool {
        guard session.preferences.values.fullscreenKeyboardShortcut, session.playback.song != nil else { return false }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .filter { $0.isKeyWindow && $0.windowLevel == .normal }
        guard windows.count == 1, let window = windows.first,
              modals.object(forKey: window)?.presentingViewController == nil,
              let presenter = visiblePresenter(in: window),
              !(presenter is UIAlertController), presenter.modalPresentationStyle != .popover,
              !presenter.isBeingDismissed, !presenter.isBeingPresented else { return false }
        var views = [window as UIView]
        while let view = views.popLast() {
            if view.isFirstResponder && view is any UITextInput { return false }
            views.append(contentsOf: view.subviews)
        }
        present(settings: false, in: window, origin: presenter, modeOverride: .stage)
        return true
    }

    @objc(openRandomPlaylist:inWindow:)
    static func openRandomPlaylist(_ uri: String, in window: UIWindow?) {
        presentPlaylistOrder(uri, localTrack: nil, in: window)
    }

    @objc(openLocalPlaylistTrack:inPlaylist:)
    static func openLocalPlaylistTrack(_ track: String, inPlaylist playlist: String) {
        guard track.spotifyCatalogLink(kind: "track") != nil, PlaylistTrack.playlistURI(playlist) != nil else { return }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .filter(\.isKeyWindow)
        guard windows.count == 1, let window = windows.first else { return }
        presentPlaylistOrder(playlist, localTrack: track, in: window)
    }

    @objc(showPlaylistListeningNote:)
    static func showPlaylistListeningNote(_ note: String) {
        Task { @MainActor in
            // Let Spotify finish dismissing the track menu before presenting.
            try? await Task.sleep(for: .milliseconds(400))
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }
                .flatMap(\.windows).filter(\.isKeyWindow)
            guard windows.count == 1, let window = windows.first,
                  let presenter = visiblePresenter(in: window),
                  !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
            let alert = UIAlertController(title: "Why this track?", message: note, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Done", style: .cancel))
            presenter.present(alert, animated: true)
        }
    }

    private static func presentPlaylistOrder(_ uri: String, localTrack: String?, in window: UIWindow?) {
        guard let window, let playlist = PlaylistTrack.playlistURI(uri),
              window.windowScene?.activationState == .foregroundActive,
              modals.object(forKey: window)?.presentingViewController == nil,
              let presenter = visiblePresenter(in: window),
              !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
        let relay = DismissRelay()
        let root = PlaylistOrderScreen(session: session, initialPlaylist: playlist,
                                       initialLocalTrack: localTrack, onClose: { relay.dismiss() })
            .environment(\.lyssnaInterfaceFont, session.preferences.values.effectiveInterfaceFont)
        let controller = UIHostingController(rootView: root)
        relay.controller = controller
        controller.overrideUserInterfaceStyle = .dark
        controller.modalPresentationStyle = window.traitCollection.horizontalSizeClass == .regular ? .formSheet : .pageSheet
        controller.preferredContentSize = CGSize(width: 620, height: 720)
        controller.sheetPresentationController?.prefersGrabberVisible = true
        modals.setObject(controller, forKey: window)
        presenter.present(controller, animated: true)
    }

    @objc(replaceLyricsInView:container:fromController:compact:)
    static func replaceLyrics(in view: UIView, container: UIView, from controller: UIViewController, compact: Bool) {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return }
        let mount: SpotifyLyricsMount
        if let existing = objc_getAssociatedObject(view, &lyricsMountKey) as? SpotifyLyricsMount {
            mount = existing
        } else {
            mount = SpotifyLyricsMount(session: session, compact: compact) { [weak controller] in
                if let controller { openSettings(false, from: controller) }
            }
            objc_setAssociatedObject(view, &lyricsMountKey, mount, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        mount.place(replacing: view, in: container, controller: controller)
    }

    @objc(resetLyricsInCell:)
    static func resetLyrics(in cell: UICollectionViewCell) {
        for case let mount as SpotifyLyricsMount in cell.contentView.subviews { mount.detach() }
    }

    @objc(openMenuFrom:atBottom:)
    static func openMenu(from source: UIViewController, atBottom: Bool) {
        guard let window = source.viewIfLoaded?.window, window.windowScene?.activationState == .foregroundActive,
              modals.object(forKey: window)?.presentingViewController == nil,
              let presenter = visiblePresenter(in: window),
              !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }
        let relay = DismissRelay()
        let root = LyssnaEntryMenu(atBottom: atBottom, close: { relay.dismiss() }) { [weak window, weak source] settings in
            relay.dismiss {
                guard let window else { return }
                present(settings: settings, in: window, origin: source)
            }
        }
        .environment(\.lyssnaInterfaceFont, session.preferences.values.effectiveInterfaceFont)
        let controller = UIHostingController(rootView: root)
        relay.controller = controller
        controller.view.backgroundColor = .clear
        controller.overrideUserInterfaceStyle = .dark
        controller.modalTransitionStyle = .crossDissolve
        controller.modalPresentationStyle = .overFullScreen
        modals.setObject(controller, forKey: window)
        presenter.present(controller, animated: true)
    }

    private static func present(settings: Bool, in window: UIWindow, origin: UIViewController? = nil,
                                modeOverride: StageMode? = nil, initialSheet: StageSheet? = nil) {
        guard window.windowScene?.activationState == .foregroundActive,
              modals.object(forKey: window)?.presentingViewController == nil,
              let presenter = visiblePresenter(in: window),
              !presenter.isBeingDismissed, !presenter.isBeingPresented else { return }

        let relay = DismissRelay()
        let float: () -> Void = { [weak window] in
            relay.dismiss {
                guard let window else { return }
                LyssnaFloatingOverlay.show(in: window, session: session) { [weak window] in
                    if let window { present(settings: false, in: window, modeOverride: .stage) }
                }
            }
        }
        let hostActions = settings ? [:] : nativeActions(in: window, origin: origin, presenter: presenter, relay: relay)
        let root = LyssnaRoot(session: session, initialScreen: settings ? .settings : .lyrics,
                              onClose: { relay.dismiss() }, onFloat: float, modeOverride: modeOverride,
                              hostActions: hostActions, initialSheet: initialSheet)
        let controller = UIHostingController(rootView: root)
        relay.controller = controller
        controller.view.backgroundColor = .black
        controller.overrideUserInterfaceStyle = .dark
        if settings {
            controller.modalPresentationStyle = window.traitCollection.horizontalSizeClass == .regular ? .formSheet : .pageSheet
            controller.preferredContentSize = CGSize(width: 840, height: 740)
            controller.sheetPresentationController?.prefersGrabberVisible = true
        } else {
            controller.modalPresentationStyle = .fullScreen
        }
        modals.setObject(controller, forKey: window)
        presenter.present(controller, animated: true)
    }

    @objc(receiveLyrics:forURI:)
    static func receiveLyrics(_ data: Data, forURI uri: String) {
        switch SpotifyLyricsPacket.decode(data) {
        case .available(let normalized):
            session.acceptNativeLyrics(normalized, for: uri)
        case .restricted:
            invalidateLyrics(forURI: uri)
        case nil:
            break
        }
    }

    @objc(invalidateLyricsForURI:)
    static func invalidateLyrics(forURI uri: String) {
        session.invalidateNativeLyrics(for: uri)
    }

    @objc(receiveArtwork:source:)
    static func receiveArtwork(_ image: UIImage, source: String) {
        if LocalArtwork.source(source) != nil {
            LocalArtwork.shared.receive(image, source: source)
        } else if let url = artworkURL(source) {
            ArtworkColors.shared.receive(image, from: .spotify(url))
        }
    }

    private static func song(_ track: [String: Any]) -> Song? {
        guard let uri = track["uri"] as? String,
              uri.spotifyTrackURI != nil || uri.hasPrefix("spotify:local:") else { return nil }

        var song = Song(uri: uri, title: track["title"] as? String ?? "Unknown track", artist: track["artist"] as? String ?? "")
        song.album = track["album"] as? String ?? ""
        song.duration = track["duration"] as? Double ?? 0
        song.isrc = track["isrc"] as? String
        song.upc = track["upc"] as? String
        song.albumURI = track["albumURI"] as? String
        if let date = track["releaseYear"] as? String,
           let year = Int(date.stripped.prefix(4)), (1800...2200).contains(year) {
            song.releaseYear = year
        }
        if let artists = track["artists"] as? [[String: String]] {
            var seen = Set<String>()
            song.artistCredits = artists.compactMap { entry in
                guard let name = entry["name"], seen.insert(name).inserted else { return nil }
                return SongArtist(name: name, uri: entry["uri"])
            }
        }
        let nativeArtwork = track["artwork"] as? String
        if uri.hasPrefix("spotify:local:") {
            song.localArtworkSource = LocalArtwork.source(nativeArtwork)
            if song.localArtworkSource == nil {
                song.artwork = artworkURL(nativeArtwork)
                if song.artwork == nil { song.localArtworkSource = LocalArtwork.source(uri) }
            }
        } else {
            song.artwork = artworkURL(nativeArtwork)
        }
        song.canvas = webURL(track["canvas"])
        song.artistArtwork = artworkURL(track["artistArtwork"])
        return song
    }

    private static func artworkURL(_ value: Any?) -> URL? {
        guard let text = value as? String else { return nil }
        let prefix = "spotify:image:"
        guard text.hasPrefix(prefix) else { return webURL(text) }
        let id = text.dropFirst(prefix.count)
        guard id.wholeMatch(of: #/[a-fA-F0-9]{40}/#) != nil else { return nil }
        return LyricsHTTP.url(host: "i.scdn.co", path: "/image/\(id)")
    }

    private static func webURL(_ value: Any?) -> URL? {
        guard let text = value as? String, let url = URL(string: text), url.scheme == "https", url.host != nil else {
            return nil
        }
        return url
    }

    private static func visiblePresenter(in window: UIWindow) -> UIViewController? {
        var current = window.rootViewController
        while let controller = current {
            if let presented = controller.presentedViewController, !presented.isBeingDismissed {
                current = presented
            } else if let navigation = controller as? UINavigationController, let visible = navigation.visibleViewController {
                current = visible
            } else if let tabs = controller as? UITabBarController, let selected = tabs.selectedViewController {
                current = selected
            } else if let split = controller as? UISplitViewController,
                      let detail = split.viewControllers.last, detail.viewIfLoaded?.window === window {
                current = detail
            } else {
                return controller
            }
        }
        return nil
    }

    private static func nativeActions(in window: UIWindow, origin: UIViewController?, presenter: UIViewController,
                                      relay: DismissRelay) -> [HostAction: () -> Void] {
        var actions = [HostAction: () -> Void]()
        let roots = [origin?.viewIfLoaded, presenter.viewIfLoaded].compactMap { $0 }
        var pending = roots.map { ($0, false) }
        var seen = Set<ObjectIdentifier>()
        var index = 0
        var holderControl: (UIControl, UIControl.Event)?
        var ambiguousHolder = false

        func action(for control: UIControl, event: UIControl.Event) -> () -> Void {
            { [weak window, weak control, weak relay] in
                relay?.dismiss {
                    guard let window, let control, window.isKeyWindow,
                          window.windowScene?.activationState == .foregroundActive,
                          activationEvent(for: control, in: window) == event else { return }
                    control.sendActions(for: event)
                }
            }
        }

        while index < pending.count && index < 1_500 && actions.count < 2 {
            let (view, insideConnect) = pending[index]
            index += 1
            guard seen.insert(ObjectIdentifier(view)).inserted,
                  view.window === window, !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { continue }
            let identifier = view.accessibilityIdentifier
            let connectSwitcher = identifier == "Components.ConnectButtonOutputSwitcher"
            let devicePicker = insideConnect || (connectSwitcher && connectHolder.map { view.isKind(of: $0) } == true)
            if identifier == "Components.ConnectButtonOutputSwitcher.Lossless" { continue }
            if let control = view as? UIControl, let event = activationEvent(for: control, in: window) {
                if actions[.queue] == nil && (queueButton.map({ control.isKind(of: $0) }) == true || identifier == "QueueButtonNowPlaying") {
                    actions[.queue] = action(for: control, event: event)
                } else if actions[.devices] == nil && (connectButton.map({ control.isKind(of: $0) }) == true || connectSwitcher) {
                    actions[.devices] = action(for: control, event: event)
                } else if devicePicker {
                    if holderControl != nil { ambiguousHolder = true }
                    holderControl = (control, event)
                }
            }
            pending.append(contentsOf: view.subviews.map { ($0, devicePicker) })
        }
        if actions[.devices] == nil, !ambiguousHolder, let (control, event) = holderControl {
            actions[.devices] = action(for: control, event: event)
        }
        actions[.dj] = { [weak window, weak relay] in
            relay?.dismiss {
                guard let window, window.windowScene?.activationState == .foregroundActive,
                      session.playback.djActive, let url = URL(string: "spotify:internal:aidj:interactivity-container") else { return }
                UIApplication.shared.open(url)
            }
        }
        return actions
    }

    private static func activationEvent(for control: UIControl, in window: UIWindow) -> UIControl.Event? {
        guard control.isEnabled, control.window === window,
              window.bounds.intersects(control.convert(control.bounds, to: window)) else { return nil }
        var ancestor: UIView? = control
        while let view = ancestor, view !== window {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
            ancestor = view.superview
        }
        if control.allControlEvents.contains(.primaryActionTriggered) { return .primaryActionTriggered }
        if control.allControlEvents.contains(.touchUpInside) { return .touchUpInside }
        return nil
    }

    @MainActor
    private final class DismissRelay {
        weak var controller: UIViewController?

        func dismiss(then completion: (() -> Void)? = nil) {
            guard let controller, let presenter = controller.presentingViewController,
                  presenter.presentedViewController === controller, !controller.isBeingDismissed else { return }
            presenter.dismiss(animated: true, completion: completion)
        }
    }
}

// Spotify can deliver the same color-lyrics response as JSON or its native
// protobuf. Normalize the latter to the session's representation.
private enum SpotifyLyricsPacket {
    enum Result {
        case available(Data)
        case restricted
    }

    static func decode(_ data: Data) -> Result? {
        if data.first(where: { ![9, 10, 13, 32].contains($0) }) == 123 {
            guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return nil
            }
            let payload = envelope["lyrics"] as? [String: Any]
            if restricted(envelope["restriction"]) || restricted(payload?["restriction"]) { return .restricted }
            return .available(data)
        }

        var response = Cursor(data, data.startIndex..<data.endIndex)
        while !response.finished {
            guard let field = response.take() else { return nil }
            if field.tag == 1, case let .bytes(range) = field.value {
                return lyrics(data, range: range)
            }
        }
        return nil
    }

    private static func restricted(_ raw: Any?) -> Bool {
        if let number = raw as? Int { return !(0...2).contains(number) }
        guard let string = raw as? String else { return false }
        if let number = Int(string.stripped) { return !(0...2).contains(number) }
        let key = string.lowercased().filter(\.isLetter)
        return key.hasSuffix("monthlylimitreached") || ["restricted", "unauthorized", "forbidden"].contains(key)
    }

    private static func lyrics(_ data: Data, range: Range<Int>) -> Result? {
        var payload = Cursor(data, range)
        var synced = false
        var provider = "Spotify"
        var translation = [String]()
        var rawLines = [[String: String]?]()
        while !payload.finished {
            guard let field = payload.take() else { return nil }
            if field.tag == 1, case let .number(value) = field.value {
                synced = synced || value > 0
            } else if field.tag == 2, case let .bytes(range) = field.value, rawLines.count < 2_000 {
                rawLines.append(line(data, range: range))
            } else if field.tag == 5, case let .bytes(range) = field.value,
                      let credit = String(data: data[range], encoding: .utf8)?.stripped, !credit.isEmpty {
                provider = credit
            } else if field.tag == 9, case let .bytes(range) = field.value {
                translation = translatedLines(data, range: range)
            } else if field.tag == 14, case let .number(value) = field.value, value > 2 {
                // Spotify's restriction values 0–2 allow display. 3 is a reached lyric limit.
                return .restricted
            }
        }
        let alignedTranslation = translation.count == rawLines.count
        let lines = rawLines.enumerated().compactMap { index, value -> [String: String]? in
            guard var value else { return nil }
            if alignedTranslation, !translation[index].stripped.isEmpty { value["translation"] = translation[index] }
            return value
        }
        guard !lines.isEmpty else { return nil }
        synced = synced || lines.contains { $0["startTimeMs"] != "0" }
        let normalized = try? JSONSerialization.data(withJSONObject: [
            "lyrics": ["syncType": synced ? "LINE_SYNCED" : "UNSYNCED", "lines": lines, "providerDisplayName": provider]
        ], options: .sortedKeys)
        return normalized.map(Result.available)
    }

    private static func translatedLines(_ data: Data, range: Range<Int>) -> [String] {
        var packet = Cursor(data, range)
        var lines = [String]()
        while !packet.finished {
            guard let field = packet.take() else { return [] }
            if field.tag == 2, case let .bytes(text) = field.value, lines.count < 2_000 {
                lines.append(String(data: data[text], encoding: .utf8) ?? "")
            }
        }
        return lines
    }

    private static func line(_ data: Data, range: Range<Int>) -> [String: String]? {
        var packet = Cursor(data, range)
        var start: UInt64 = 0
        var words: String?
        while !packet.finished {
            guard let field = packet.take() else { return nil }
            if field.tag == 1, case let .number(value) = field.value {
                guard value <= UInt64(Int32.max) else { return nil }
                start = value
            } else if field.tag == 2, case let .bytes(text) = field.value {
                words = String(data: data[text], encoding: .utf8)
            }
        }
        guard let words, !words.stripped.isEmpty else { return nil }
        return ["startTimeMs": String(start), "words": words]
    }

    private struct Cursor {
        let data: Data
        let end: Int
        var position: Int

        init(_ data: Data, _ range: Range<Int>) {
            self.data = data
            position = range.lowerBound
            end = range.upperBound
        }

        var finished: Bool { position == end }

        enum Value {
            case number(UInt64)
            case bytes(Range<Int>)
            case skipped
        }

        mutating func take() -> (tag: UInt64, value: Value)? {
            guard let key = unsigned(), key >> 3 != 0 else { return nil }
            let tag = key >> 3
            switch key & 7 {
            case 0:
                return unsigned().map { (tag, .number($0)) }
            case 1, 5:
                let length = key & 7 == 1 ? 8 : 4
                guard length <= end - position else { return nil }
                position += length
                return (tag, .skipped)
            case 2:
                guard let count = unsigned(), count <= UInt64(end - position) else { return nil }
                let range = position..<(position + Int(count))
                position = range.upperBound
                return (tag, .bytes(range))
            default:
                return nil
            }
        }

        private mutating func unsigned() -> UInt64? {
            var result: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard position < end else { return nil }
                let byte = data[position]
                position += 1
                guard shift != 63 || byte <= 1 else { return nil }
                result |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return result }
            }
            return nil
        }
    }
}
