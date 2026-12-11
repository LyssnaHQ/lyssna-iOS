import Foundation
import Observation

@MainActor @Observable final class CreatorRepeat {
    typealias Mode = HostPlaybackOptions.RepeatMode

    private static let recoveryKey = "Lyssna.creator.restoreRepeat"
    private weak var playback: Playback?
    private var requests = [UUID: String]()
    private var requestedSong: String?
    private var attemptedSong: String?
    private var previous: Mode?
    private var confirmed = false
    private var pendingUntil = 0.0
    private var restoreSentAt = -Double.infinity
    private var recoveryChecked = false
    private var expiration: Task<Void, Never>?
    private(set) var unavailable = false

    func update(owner: UUID, song: String?, playback: Playback) {
        requests[owner] = song
        receive(playback)
    }

    func receive(_ playback: Playback) {
        self.playback = playback
        let target: String? = playback.song.flatMap { requests.values.contains($0.uri) ? $0.uri : nil }
        if requestedSong != target {
            requestedSong = target
            attemptedSong = nil
            unavailable = false
        }
        guard let song = playback.song, !playback.narrating, let options = playback.hostOptions else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !recoveryChecked {
            recoveryChecked = true
            previous = UserDefaults.standard.string(forKey: Self.recoveryKey).flatMap(Mode.init(rawValue:))
            if previous == .track { previous = nil }
            if let previous, previous != options.repeatMode, options.repeatMode == .track {
                confirmed = true
            } else {
                clearRestore()
            }
        }
        if let previous {
            if options.repeatMode == .track {
                confirmed = true
                if requestedSong != song.uri, options.canRepeat, now - restoreSentAt >= 0.8 {
                    restoreSentAt = now
                    _ = playback.setRepeatMode?(previous)
                }
                return
            }
            if confirmed || now >= pendingUntil {
                if !confirmed, requestedSong == song.uri { unavailable = true }
                clearRestore()
            } else {
                return
            }
        }
        guard requestedSong == song.uri, attemptedSong != song.uri else { return }
        attemptedSong = song.uri
        if options.repeatMode == .track { return }
        guard options.canRepeat, let setRepeat = playback.setRepeatMode else { unavailable = true; return }
        previous = options.repeatMode
        pendingUntil = now + 2
        UserDefaults.standard.set(options.repeatMode.rawValue, forKey: Self.recoveryKey)
        guard setRepeat(.track) else {
            unavailable = true
            clearRestore()
            return
        }
        expiration = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let playback = self.playback else { return }
            self.receive(playback)
        }
    }

    private func clearRestore() {
        expiration?.cancel()
        expiration = nil
        previous = nil
        confirmed = false
        restoreSentAt = -.infinity
        UserDefaults.standard.removeObject(forKey: Self.recoveryKey)
    }
}
