import Foundation

struct TTMLMetadataField: Codable, Equatable, Sendable {
    var key: String
    var value: String

    static let reserved: Set<String> = [
        "musicname", "title", "artists", "artist", "album", "songwriters", "credit", "spotifyid", "spotifyuri",
        "isrc", "ttmlauthorgithublogin", "contributor", "instrumental", "estimated", "lyssnaoffsetms"
    ]

    var normalized: Self? {
        let key = key.stripped
        let text = value.stripped
        guard key.utf8.count <= 80, key.wholeMatch(of: #/[A-Za-z][A-Za-z0-9_.:-]*/#) != nil,
              !Self.reserved.contains(key.lowercased()), !text.isEmpty, text.utf8.count <= 4_096,
              !text.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) else { return nil }
        return Self(key: key, value: text)
    }

    static func spotifyFields(for song: Song, track: [String: Any] = [:]) -> [Self] {
        func spotifyID(_ value: String?, kind: String) -> String? {
            value?.spotifyCatalogLink(kind: kind)?.lastPathComponent
        }
        func values(_ value: Any?) -> [String] {
            if let strings = value as? [String] { return strings }
            if let string = value as? String { return [string] }
            return []
        }
        func number(_ key: String, in fields: [String: Any]) -> [String] {
            guard let value = fields[key] as? Int, value > 0 else { return [] }
            return [String(value)]
        }
        let album = track["album"] as? [String: Any] ?? [:]
        let externalIDs = album["external_ids"] as? [String: Any] ?? [:]
        let artists = track["artists"] as? [[String: Any]] ?? []
        let albumArtists = album["artists"] as? [[String: Any]] ?? []
        let copyrights = album["copyrights"] as? [[String: Any]] ?? []
        let albumID = spotifyID(song.albumURI, kind: "album") ?? spotifyID(album["uri"] as? String, kind: "album")
        let artistIDs = (song.artistCredits ?? []).compactMap { spotifyID($0.uri, kind: "artist") }
        let fields: [(String, [String])] = [
            ("spotifyAlbumId", albumID.map { [$0] } ?? []),
            ("spotifyArtistId", artistIDs.isEmpty ? artists.compactMap { spotifyID($0["uri"] as? String, kind: "artist") } : artistIDs),
            ("albumArtists", albumArtists.compactMap { $0["name"] as? String }),
            ("releaseDate", values(album["release_date"] ?? track["release_date"] ?? song.releaseYear.map(String.init))),
            ("trackNumber", number("track_number", in: track)),
            ("discNumber", number("disc_number", in: track)),
            ("trackTotal", number("total_tracks", in: album)),
            ("albumType", values(album["album_type"])),
            ("genres", values(album["genres"])),
            ("label", values(album["label"])),
            ("upc", values(externalIDs["upc"] ?? album["upc"] ?? track["upc"] ?? track["album_upc"] ?? song.upc)),
            ("ean", values(externalIDs["ean"] ?? album["ean"] ?? track["ean"])),
            ("copyright", copyrights.filter { ($0["type"] as? String) == "C" }.compactMap { $0["text"] as? String }),
            ("phonographicCopyright", copyrights.filter { ($0["type"] as? String) == "P" }.compactMap { $0["text"] as? String }),
            ("explicit", (track["explicit"] as? Bool).map { [String($0)] } ?? [])
        ]
        return fields.flatMap { key, values in
            var seen = Set<String>()
            return values.compactMap { Self(key: key, value: $0).normalized }
                .filter { seen.insert($0.value).inserted }
        }
    }

    static func mergingSpotifyFields(_ spotify: [Self], into custom: [Self]) -> [Self] {
        let keys = Set(custom.map { $0.key.lowercased() })
        return custom + spotify.filter { !keys.contains($0.key.lowercased()) }.prefix(max(0, 128 - custom.count))
    }
}
