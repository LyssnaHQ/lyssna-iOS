import Foundation

struct LocalRecordingMatch: Sendable {
    struct Identity: Codable, Equatable {
        let title: String
        let artist: String
        let album: String
        let milliseconds: Int

        init?(_ song: Song) {
            guard song.uri.hasPrefix("spotify:local:") else { return nil }
            let fields = song.uri.dropFirst("spotify:local:".count).split(separator: ":", omittingEmptySubsequences: false)
            func tag(_ index: Int) -> String {
                guard fields.count == 4 else { return "" }
                let raw = fields[index].replacingOccurrences(of: "+", with: " ")
                return raw.removingPercentEncoding ?? raw
            }
            title = song.title.stripped.isEmpty ? tag(2).stripped : song.title.stripped
            artist = song.artist.stripped.isEmpty ? tag(0).stripped : song.artist.stripped
            album = song.album.stripped.isEmpty ? tag(1).stripped : song.album.stripped
            let seconds = Double(tag(3)).flatMap { $0 > 0 ? $0 : nil } ?? song.duration
            guard !title.isEmpty, !artist.isEmpty, seconds.isFinite, (0.001...86_400).contains(seconds) else { return nil }
            milliseconds = Int((seconds * 1_000).rounded())
        }

        func fits(_ track: Candidate) -> Bool {
            Self.name(track.title) == Self.name(title) &&
                track.artists?.contains { Self.name($0) == Self.name(artist) } == true &&
                track.durationMS.map { $0.isFinite && $0 > 0 && abs($0 - Double(milliseconds)) <= 2_000 } == true
        }

        func sameAlbum(_ track: Candidate) -> Bool {
            let expected = Self.albumName(album)
            return !expected.isEmpty && Self.albumName(track.album) == expected
        }

        static func name(_ text: String?) -> String {
            (text ?? "").precomposedStringWithCompatibilityMapping
                .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }

        private static func albumName(_ text: String?) -> String {
            name(text).replacingOccurrences(of: #"\s+-\s+(single|ep)$"#, with: "", options: .regularExpression)
        }

        func matches(_ other: Identity) -> Bool {
            milliseconds == other.milliseconds && Self.name(title) == Self.name(other.title) &&
                Self.name(artist) == Self.name(other.artist) && Self.albumName(album) == Self.albumName(other.album)
        }
    }

    struct Candidate: Decodable, Sendable {
        let title: String?
        let artists: [String]?
        let album: String?
        let durationMS: Double?
        let isrcs: [String]?

        enum CodingKeys: String, CodingKey {
            case title, artists, album, isrcs
            case durationMS = "duration_ms"
        }
    }

    let track: Candidate
    let code: String

    private struct Response: Decodable { let tracks: [Candidate]? }
    private struct Saved: Codable {
        let identity: Identity
        let code: String
    }

    static func find(_ song: Song, input: String, service: LyssnaService) async throws -> Self? {
        guard let identity = Identity(song) else { return nil }
        let value = input.stripped
        let requestedCode = value.normalizedISRC
        let query: String
        if value.isEmpty {
            query = "\(identity.title) \(identity.artist)"
        } else if let requestedCode {
            query = requestedCode
        } else if value.isSpotifyTrackID {
            query = value
        } else if let uri = value.spotifyTrackURI {
            query = String(uri.dropFirst("spotify:track:".count))
        } else {
            throw LyricsServiceError.unavailable("Enter an ISRC, Spotify track link, or track ID.")
        }
        guard await service.configuration().lyricsAvailable else {
            throw LyricsServiceError.unavailable("Connect Lyssna to search the recording catalogue.")
        }
        let reply = try await service.lookup("/v1/tracks/resolve", query: [URLQueryItem(name: "q", value: query)])
        let matches = try reply?.decode(Response.self).tracks?.filter(identity.fits) ?? []
        let sameAlbum = value.isEmpty ? matches.filter(identity.sameAlbum) : []
        let candidates = sameAlbum.isEmpty ? matches : sameAlbum
        if value.isEmpty, candidates.count > 5 { return nil }
        let candidateCodes = candidates.map { ($0.isrcs ?? []).compactMap(\.normalizedISRC) }
        let codes = Set(candidateCodes.joined())
        let unambiguous = codes.count == 1 && candidateCodes.allSatisfy { !$0.isEmpty }
        guard let code = requestedCode ?? (unambiguous ? codes.first : nil), codes.contains(code),
              let track = candidates.first(where: { $0.isrcs?.contains { $0.normalizedISRC == code } == true }) else { return nil }
        return Self(track: track, code: code)
    }

    static func savedCode(for song: Song) -> String? {
        guard let identity = Identity(song), let data = UserDefaults.standard.data(forKey: key(song)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              identity.matches(saved.identity) else { return nil }
        return saved.code.normalizedISRC
    }

    static func save(_ code: String, for song: Song) throws {
        guard let identity = Identity(song), let code = code.normalizedISRC else {
            throw LyricsServiceError.unavailable("This local file needs a title, artist, and duration to save a recording match.")
        }
        let data = try JSONEncoder().encode(Saved(identity: identity, code: code))
        UserDefaults.standard.set(data, forKey: key(song))
    }

    static func remove(for song: Song) {
        UserDefaults.standard.removeObject(forKey: key(song))
    }

    private static func key(_ song: Song) -> String { "Lyssna.localRecordingMatch.\(song.uri)" }
}
