import Foundation

struct BeatSaberRecording: Decodable, Equatable, Sendable {
    var uri: String?
    var isrc: String?
    var durationMs: Double?

    var song: Song? {
        let track = uri?.spotifyTrackURI
        let code = isrc?.normalizedISRC
        guard track != nil || code != nil else { return nil }
        let duration = durationMs.flatMap { (1...604_800_000).contains($0) ? $0 / 1_000 : nil } ?? 0
        return Song(uri: track ?? "spotify:local:::\(code ?? "")", title: "", artist: "", duration: duration, isrc: code)
    }

    init(_ entered: String) {
        uri = entered.spotifyTrackURI
        isrc = entered.normalizedISRC
    }
}
