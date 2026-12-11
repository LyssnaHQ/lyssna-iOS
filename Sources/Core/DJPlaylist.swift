enum DJPlaylist {
    private static let uris: Set<String> = [
        "spotify:playlist:37i9dQZF1EYkqdzj48dyYq",
        "spotify:playlist:37i9dQZF1EYkqdzj8OSOas",
        "spotify:playlist:37i9dQZF1EYkqdzjdvy3mw",
        "spotify:playlist:37i9dQZF1EYkqdzjicdiyA",
        "spotify:playlist:37i9dQZF1EYkqdzjmSSxKE",
        "spotify:playlist:37i9dQZF1EYkqdzjrzxMWI"
    ]

    static func contains(_ uri: String) -> Bool { uris.contains(uri) }
}
