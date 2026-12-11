import Foundation

struct WrappedRecap: Decodable, Equatable {
    var format: String
    var version: Int
    var stories: [Story]

    struct Story: Decodable, Equatable {
        var id: String
        var label: String?
        var summary: String?
        var background: String?
        var accent: String?
        var number: Int?
        var texture: String?
        var lines: [Line]?
        var facts: [Fact]?
        var songs: [Track]?
        var pictures: [Picture]?
        var tiers: [Line]?
        var quiz: Quiz?
        var pack: Pack?
        var audio: Track?
        var audioUrl: String?
        var video: Video?
        var scene: Scene?
        var save: Playlist?
        var cards: [Pack.Card]?

        enum CodingKeys: String, CodingKey {
            case id, label, summary, background, accent, number, texture, lines, facts, songs, pictures, tiers
            case quiz, pack, audio, video, scene, save, cards
            case audioUrl = "audio_url"
        }

        var preview: URL? {
            [audioUrl, audio?.preview, songs?.first(where: { $0.preview != nil })?.preview]
                .compactMap(WrappedRecap.media).first
        }
        var artwork: URL? { pictures?.first.flatMap { WrappedRecap.media($0.url) } ?? WrappedRecap.media(texture) }
        var videoURL: URL? { WrappedRecap.media(scene?.video?.url ?? video?.url) }
        var artistCards: [Pack.Card] { cards ?? pack?.cards ?? [] }
        var duration: TimeInterval {
            if let milliseconds = scene?.video?.ms ?? video?.ms, (1_000...120_000).contains(milliseconds) {
                return milliseconds / 1_000
            }
            return 12
        }
    }

    struct Line: Decodable, Equatable {
        var text: String
        var size: Double?
        var boxed: String?
        var colour: String?
    }

    struct Fact: Decodable, Equatable {
        var name: String
        var value: Double
    }

    struct Picture: Decodable, Equatable {
        var url: String
        var alt: String?
    }

    struct Track: Decodable, Equatable, Identifiable {
        var uri: String
        var title: String
        var artists: String?
        var image: String?
        var preview: String?
        var startMs: Double?

        enum CodingKeys: String, CodingKey {
            case uri, title, artists, image, preview
            case startMs = "start_ms"
        }

        var id: String { uri }
        var link: URL? { uri.spotifyCatalogLink(kind: "track") }
    }

    struct Video: Decodable, Equatable {
        var url: String?
        var ms: Double?
    }
    struct Scene: Decodable, Equatable { var video: Video?; var tracks: [Track]? }
    struct Playlist: Decodable, Equatable {
        var uri: String
        var label: String?
        var name: String?
    }

    struct Quiz: Decodable, Equatable {
        struct Choice: Decodable, Equatable {
            var text: String
            var detail: String?
        }
        var choices: [Choice]
        var answer: Int?
        var right: [Line]?
        var wrong: [Line]?
        var reveal: [Line]?
        var revealSong: Track?

        enum CodingKeys: String, CodingKey {
            case choices, answer, right, wrong, reveal
            case revealSong = "reveal_song"
        }
    }

    struct Pack: Decodable, Equatable {
        struct Artwork: Decodable, Equatable {
            var url: String?

            init(from decoder: any Decoder) throws {
                if let value = try? decoder.singleValueContainer().decode(String.self) { url = value }
                else { url = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .url) }
            }

            enum CodingKeys: String, CodingKey { case url }
        }

        struct Card: Decodable, Equatable {
            struct Stat: Decodable, Equatable { var label: String; var value: String }
            var name: String
            var rank: Int
            var image: String?
            var colour: String?
            var stats: [Stat]?
        }
        var cards: [Card]?
        var wrapper: Artwork?

        enum CodingKeys: String, CodingKey {
            case cards
            case wrapper = "wrapper_image"
        }
    }

    static let byteLimit = 1_048_576
    private static var cacheURL: URL {
        URL.applicationSupportDirectory.appending(path: "Lyssna/Wrapped", directoryHint: .isDirectory)
            .appending(path: "recap.json")
    }

    static func restore() throws -> Self? {
        guard FileManager.default.fileExists(atPath: cacheURL.path) else { return nil }
        let handle = try FileHandle(forReadingFrom: cacheURL)
        defer { try? handle.close() }
        return try parse(handle.read(upToCount: byteLimit + 1) ?? Data())
    }

    static func save(_ data: Data) throws -> Self {
        let recap = try parse(data)
        let folder = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return recap
    }

    static func removeSaved() throws {
        if FileManager.default.fileExists(atPath: cacheURL.path) { try FileManager.default.removeItem(at: cacheURL) }
    }

    static func parse(_ data: Data) throws -> WrappedRecap {
        guard data.count <= byteLimit,
              var recap = try? JSONDecoder().decode(Self.self, from: data),
              recap.format == "lyssna-wrapped", recap.version == 1 else {
            throw LyricsServiceError.unavailable("Choose a valid Lyssna Wrapped recap.")
        }
        recap.stories = Array(recap.stories.prefix(100).filter { !$0.id.stripped.isEmpty })
        guard !recap.stories.isEmpty else { throw LyricsServiceError.unavailable("This recap has no stories.") }
        return recap
    }

    static func media(_ value: String?) -> URL? {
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
