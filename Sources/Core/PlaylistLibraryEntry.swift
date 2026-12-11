import Foundation

struct PlaylistLibraryEntry: Identifiable {
    static let libraryURI = "spotify:collection:playlists"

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
        artwork = WrappedRecap.media(row["image"])
        isFolder = folder
    }

    static func isFolderURI(_ uri: String) -> Bool {
        uri.utf8.count <= 256 && uri.wholeMatch(of: #/spotify:user:[^:\s]+:folder:[a-zA-Z0-9_-]+/#) != nil
    }
}
