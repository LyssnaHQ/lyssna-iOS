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
}
