import Foundation
import Observation

enum PlaybackCommand: String {
    case toggle, previous, next, jumpDJ, toggleShuffle, cycleRepeat
}

struct HostPlaybackOptions: Equatable {
    enum RepeatMode: String {
        case off, context, track

        var title: String {
            switch self {
            case .off: return "Repeat off"
            case .context: return "Repeat all"
            case .track: return "Repeat track"
            }
        }
    }

    var shuffle: Bool
    var repeatMode: RepeatMode
    var canShuffle: Bool
    var canRepeat: Bool
}

enum HostAction: String {
    case queue, devices, dj
}

@MainActor @Observable final class Playback {
    private(set) var song: Song?
    private(set) var queue = [Song]()
    private(set) var rate: Double = 0
    private(set) var narrating = false
    private(set) var djActive = false
    private(set) var canJumpDJ = false
    private(set) var djPromptSession: String?
    private(set) var hostOptions: HostPlaybackOptions?
    private(set) var playlistURI: String?
    @ObservationIgnored var loadPlaylist: ((String, @escaping ([PlaylistTrack]) -> Void) -> Bool)?
    @ObservationIgnored var loadPlaylistLibrary: ((String, @escaping ([PlaylistLibraryEntry]) -> Void) -> Bool)?
    @ObservationIgnored var searchRecordings: ((String, @escaping ([[String: String]]) -> Void) -> Bool)?
    @ObservationIgnored var wrappedPlaylistLibrary: ((String, Bool, @escaping (Int) -> Void) -> Bool)?
    @ObservationIgnored var playPlaylist: ((String, [PlaylistTrack], Int, Bool) -> Bool)?
    @ObservationIgnored var playTrack: ((String) -> Bool)?
    @ObservationIgnored var trackLibrary: ((String, NSNumber?, @escaping (NSNumber?) -> Void) -> Bool)?
    @ObservationIgnored var setRepeatMode: ((HostPlaybackOptions.RepeatMode) -> Bool)?
    @ObservationIgnored var promptDJ: ((String, String) -> Bool)?
    @ObservationIgnored var startDJPlaylist: ((String) -> Bool)?
    private(set) var hostPlaybackID: String?
    private var position: TimeInterval = 0
    private var anchor: TimeInterval = 0
    private var pendingSeek: TimeInterval?

    var seekAction: ((TimeInterval) -> Bool)?
    var commandAction: ((PlaybackCommand) -> Bool)?
    @ObservationIgnored var trackChanged: ((Song?) -> Void)?
    @ObservationIgnored var playbackRestarted: (() -> Void)?

    var playing: Bool { rate > 0 }

    func searchLyricTracks(_ query: String) async -> [Song] {
        guard let searchRecordings, !query.stripped.isEmpty else { return [] }
        let rows: [[String: String]] = await withCheckedContinuation { continuation in
            if !searchRecordings(String(query.stripped.prefix(512)), { continuation.resume(returning: $0) }) {
                continuation.resume(returning: [])
            }
        }
        guard !Task.isCancelled else { return [] }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let uri = row["uri"]?.spotifyTrackURI, let title = row["title"], seen.insert(uri).inserted else { return nil }
            let duration = row["duration_ms"].flatMap(Double.init).flatMap { (0...86_400_000).contains($0) ? $0 / 1_000 : nil }
            return Song(uri: uri, title: title, artist: row["artist"] ?? "", album: row["album"] ?? "",
                        duration: duration ?? 0, isrc: row["isrc"]?.normalizedISRC)
        }
    }

    func likedTrack(_ uri: String, setting liked: Bool? = nil) async -> Bool? {
        guard let trackLibrary, let uri = uri.spotifyTrackURI else { return nil }
        let result: NSNumber? = await withCheckedContinuation { continuation in
            if !trackLibrary(uri, liked.map { NSNumber(value: $0) }, { continuation.resume(returning: $0) }) {
                continuation.resume(returning: nil)
            }
        }
        return result?.boolValue
    }
    var elapsed: TimeInterval { time(at: ProcessInfo.processInfo.systemUptime) }

    func time(at now: TimeInterval) -> TimeInterval {
        limit(position + max(0, now - anchor) * rate)
    }

    func timingPosition(at uptime: TimeInterval) -> TimeInterval {
        let timestamp = max(pendingSeek ?? uptime, uptime)
        return limit(position + (timestamp - anchor) * rate)
    }

    func receive(_ song: Song?, time: TimeInterval, rate: Double, queue: [Song] = [],
                 narrating: Bool = false, djActive: Bool = false, canJumpDJ: Bool = false, playbackID: String? = nil,
                 hostOptions: HostPlaybackOptions? = nil, playlistURI: String? = nil, djPromptSession: String? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        let changed = self.song?.id != song?.id
        let current = self.time(at: now)
        if self.narrating != narrating { self.narrating = narrating }
        if self.djActive != djActive { self.djActive = djActive }
        if self.canJumpDJ != canJumpDJ { self.canJumpDJ = canJumpDJ }
        if self.djPromptSession != djPromptSession { self.djPromptSession = djPromptSession }
        if self.hostOptions != hostOptions { self.hostOptions = hostOptions }
        if self.playlistURI != playlistURI { self.playlistURI = playlistURI }
        if changed { hostPlaybackID = playbackID }
        else if let playbackID {
            if let previous = hostPlaybackID, previous != playbackID { playbackRestarted?() }
            hostPlaybackID = playbackID
        }
        if self.song != song { self.song = song }
        if changed { trackChanged?(song) }
        if self.queue != queue { self.queue = queue }
        let reported = time.isFinite && time >= 0 ? limit(time) : (changed ? 0 : current)
        let nextRate = (song != nil || narrating) && rate.isFinite ? min(8, max(0, rate)) : 0
        if !changed, let pendingSeek, now - pendingSeek < 0.8, abs(reported - current) > 0.9 {
            position = current
        } else if !changed, nextRate > 0, rate == self.rate, abs(reported - current) < 0.25 {
            position = current + (reported - current) * 0.16
            pendingSeek = nil
        } else {
            position = song == nil && !narrating ? 0 : reported
            pendingSeek = nil
        }
        anchor = now
        if self.rate != nextRate { self.rate = nextRate }
    }

    @discardableResult
    func seek(_ target: TimeInterval) -> Bool {
        let seconds = limit(target)
        guard !narrating, song != nil, seekAction?(seconds) == true else { return false }
        position = seconds
        anchor = ProcessInfo.processInfo.systemUptime
        pendingSeek = anchor
        return true
    }

    @discardableResult
    func command(_ command: PlaybackCommand) -> Bool {
        commandAction?(command) == true
    }

    private func limit(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return 0 }
        let duration = song?.duration ?? 0
        return max(0, duration > 0 ? min(value, duration) : value)
    }
}
