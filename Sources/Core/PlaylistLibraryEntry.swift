import Foundation

struct PlaylistLibraryEntry: Identifiable {
    static let libraryURI = "spotify:collection:playlists"
    static let showArtworkKey = "Lyssna.playlists.showArtwork"

    let uri: String
    let title: String
    let artwork: URL?
    let isFolder: Bool

    var id: String { uri }

    init?(_ row: [String: String]) {
        guard let uri = row["uri"], let title = row["title"], !title.stripped.isEmpty else { return nil }
        let folder = Self.isFolderURI(uri)
        guard folder || PlaylistTrack.playlistURI(uri) != nil else { return nil }
        self.uri = uri
        self.title = title
        artwork = Self.media(row["image"])
        isFolder = folder
    }

    static func isFolderURI(_ uri: String) -> Bool {
        uri.utf8.count <= 256 && uri.wholeMatch(of: #/spotify:user:[^:\s]+:folder:[a-zA-Z0-9_-]+/#) != nil
    }

    private static func media(_ value: String?) -> URL? {
        guard let value, value.utf8.count <= 500 else { return nil }
        if value.hasPrefix("spotify:image:") {
            let image = value.dropFirst("spotify:image:".count)
            guard image.wholeMatch(of: #/[A-Fa-f0-9]+/#) != nil else { return nil }
            return LyricsHTTP.url(host: "i.scdn.co", path: "/image/\(image)")
        }
        if value.hasPrefix("spotify:mosaic:") {
            let image = value.dropFirst("spotify:mosaic:".count).replacingOccurrences(of: ":", with: "")
            guard image.wholeMatch(of: #/[A-Fa-f0-9]{160}/#) != nil else { return nil }
            return LyricsHTTP.url(host: "mosaic.scdn.co", path: "/640/\(image)")
        }
        guard let url = URL(string: value), url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        if host == "scdn.co" || host.hasSuffix(".scdn.co") ||
            host == "spotifycdn.com" || host.hasSuffix(".spotifycdn.com") ||
            host == "spotify.com" || host.hasSuffix(".spotify.com") { return url }
        return nil
    }
}

enum PlaylistLibraryPins {
    static let key = "Lyssna.playlists.pinnedFolders"
    private static let titleKey = "Lyssna.playlists.pinnedFolderTitles"

    static func decode(_ value: String) -> Set<String> {
        Set(value.split(separator: "\n").map(String.init).filter(PlaylistLibraryEntry.isFolderURI))
    }

    static var current: Set<String> {
        decode(UserDefaults.standard.string(forKey: key) ?? "")
    }

    static var titles: [String: String] {
        UserDefaults.standard.dictionary(forKey: titleKey) as? [String: String] ?? [:]
    }

    static func remember(_ entries: [PlaylistLibraryEntry]) {
        let pins = current
        let saved = titles
        var updated = saved.filter { pins.contains($0.key) }
        for folder in entries where folder.isFolder && pins.contains(folder.uri) {
            updated[folder.uri] = folder.title
        }
        if updated != saved { UserDefaults.standard.set(updated, forKey: titleKey) }
    }
}
