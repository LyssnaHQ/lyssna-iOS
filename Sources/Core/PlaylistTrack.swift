import Foundation

struct PlaylistTrack: Equatable {
    let uri: String
    let title: String
    let artist: String
    let uid: String
    let listenCount: Int?
    let listeningNote: String?

    init?(_ row: [String: String]) {
        guard let uri = row["uri"],
              uri.spotifyCatalogLink(kind: "track") != nil || uri.hasPrefix("spotify:local:") else { return nil }
        self.uri = uri
        title = row["title"]?.stripped ?? ""
        artist = row["artist"]?.stripped ?? ""
        uid = row["uid"] ?? ""
        listenCount = row["playCount"].flatMap(Int.init).flatMap { (0...9_007_199_254_740_991).contains($0) ? $0 : nil }
        let note = row["recsplanation"]?.stripped
        listeningNote = listenCount == nil ? nil : note.flatMap { (1...300).contains($0.count) ? $0 : nil }
    }

    var hostRow: [String: String] { ["uri": uri, "uid": uid] }

    static func playlistURI(_ input: String) -> String? {
        let value = input.stripped
        if value.spotifyCatalogLink(kind: "playlist") != nil { return value }
        guard let url = URL(string: value), url.scheme == "https", url.host == "open.spotify.com",
              let kind = url.pathComponents.firstIndex(of: "playlist"), url.pathComponents.indices.contains(kind + 1),
              url.pathComponents[kind + 1].isSpotifyTrackID else { return nil }
        return "spotify:playlist:" + url.pathComponents[kind + 1]
    }
}
