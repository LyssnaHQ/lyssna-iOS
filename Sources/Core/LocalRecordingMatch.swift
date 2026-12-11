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
            sameAlbum(track.album)
        }

        func sameAlbum(_ candidate: String?) -> Bool {
            let expected = Self.albumName(album)
            return !expected.isEmpty && Self.albumName(candidate) == expected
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

    @MainActor
    static func find(_ song: Song, input: String, service: LyssnaService, playback: Playback) async throws -> Self? {
        guard let identity = Identity(song) else { return nil }
        let value = input.stripped
        let requestedCode = value.normalizedISRC
        if value.isEmpty {
            let query = "\(identity.title) \(identity.artist)"
            let matches = (try? await catalogueMatches(query, identity: identity, service: service)) ?? []
            try Task.checkCancellation()
            let sameAlbum = matches.filter(identity.sameAlbum)
            let candidates = sameAlbum.isEmpty ? matches : sameAlbum
            if candidates.contains(where: { $0.isrcs?.contains { $0.normalizedISRC != nil } == true }) {
                return uniqueMatch(candidates)
            }
            if await service.configuration().lyricsAvailable, let search = playback.searchRecordings {
                let rows: [[String: String]] = await withCheckedContinuation { continuation in
                    if !search(query, { continuation.resume(returning: $0) }) {
                        continuation.resume(returning: [])
                    }
                }
                try Task.checkCancellation()
                let trackIDs = Set(rows.compactMap { row -> String? in
                    guard Identity.name(row["title"]) == Identity.name(identity.title),
                          let uri = row["uri"], uri.spotifyCatalogLink(kind: "track") != nil else { return nil }
                    return String(uri.dropFirst("spotify:track:".count))
                })
                if !trackIDs.isEmpty, trackIDs.count <= 5 {
                    let matches = await spotifyMatches(trackIDs, identity: identity, service: service)
                    try Task.checkCancellation()
                    let sameAlbum = matches.filter(identity.sameAlbum)
                    let candidates = sameAlbum.isEmpty ? matches : sameAlbum
                    if candidates.contains(where: { $0.isrcs?.contains { $0.normalizedISRC != nil } == true }) {
                        return uniqueMatch(candidates)
                    }
                }
            }
            if let album = song.albumURI, album.spotifyCatalogLink(kind: "album") != nil,
               await service.configuration().lyricsAvailable,
               let match = try await albumMatch(album, identity: identity, service: service, playback: playback) {
                return match
            }
            return try await MusicBrainz.shared.match(identity)
        }
        if let album = albumURI(value) {
            guard await service.configuration().lyricsAvailable else {
                throw LyricsServiceError.unavailable("Connect Lyssna to verify an ISRC from this album.")
            }
            guard let match = try await albumMatch(album, identity: identity, service: service, playback: playback) else {
                throw LyricsServiceError.unavailable("Couldn’t verify a single matching recording on this album.")
            }
            return match
        }
        let query: String
        if let requestedCode {
            query = requestedCode
        } else if value.isSpotifyTrackID {
            query = value
        } else if let uri = value.spotifyTrackURI {
            query = String(uri.dropFirst("spotify:track:".count))
        } else {
            throw LyricsServiceError.unavailable("Enter an ISRC, Spotify track ID, or a Spotify track or album link.")
        }
        guard await service.configuration().lyricsAvailable else {
            throw LyricsServiceError.unavailable("Connect Lyssna to search the recording catalogue.")
        }
        let candidates = try await catalogueMatches(query, identity: identity, service: service)
        if let requestedCode {
            return candidates.first { $0.isrcs?.contains { $0.normalizedISRC == requestedCode } == true }
                .map { Self(track: $0, code: requestedCode) }
        }
        return uniqueMatch(candidates, limit: .max)
    }

    private static func albumURI(_ value: String) -> String? {
        if value.spotifyCatalogLink(kind: "album") != nil { return value }
        guard let url = URL(string: value), url.scheme == "https", url.host?.lowercased() == "open.spotify.com",
              url.user == nil, url.password == nil, url.port == nil,
              let id = url.pathComponents.last, id.isSpotifyTrackID,
              url.pathComponents.dropLast().last == "album" else { return nil }
        return "spotify:album:" + id
    }

    @MainActor
    private static func albumMatch(_ album: String, identity: Identity, service: LyssnaService, playback: Playback) async throws -> Self? {
        guard let load = playback.loadPlaylist else { return nil }
        let tracks: [PlaylistTrack] = await withCheckedContinuation { continuation in
            if !load(album, { continuation.resume(returning: $0) }) {
                continuation.resume(returning: [])
            }
        }
        try Task.checkCancellation()
        let ids = Set(tracks.compactMap { track -> String? in
            guard Identity.name(track.title) == Identity.name(identity.title),
                  track.uri.spotifyCatalogLink(kind: "track") != nil else { return nil }
            return String(track.uri.dropFirst("spotify:track:".count))
        })
        guard !ids.isEmpty, ids.count <= 5 else { return nil }
        let candidates = await spotifyMatches(ids, identity: identity, service: service)
        try Task.checkCancellation()
        return uniqueMatch(candidates)
    }

    private static func catalogueMatches(_ query: String, identity: Identity, service: LyssnaService) async throws -> [Candidate] {
        let reply = try await service.lookup("/v1/tracks/resolve", query: [URLQueryItem(name: "q", value: query)])
        return try reply?.decode(Response.self).tracks?.filter(identity.fits) ?? []
    }

    private static func spotifyMatches(_ trackIDs: Set<String>, identity: Identity, service: LyssnaService) async -> [Candidate] {
        await withTaskGroup(of: [Candidate]?.self) { group in
            for id in trackIDs {
                group.addTask {
                    let reply = try? await service.lookup("/v1/tracks/resolve", query: [URLQueryItem(name: "q", value: id)])
                    guard let tracks = try? reply?.decode(Response.self).tracks, !tracks.isEmpty else { return nil }
                    return tracks.filter(identity.fits)
                }
            }
            var candidates: [Candidate] = []
            for await matches in group {
                guard let matches else {
                    group.cancelAll()
                    return []
                }
                candidates.append(contentsOf: matches)
            }
            return candidates
        }
    }

    private static func uniqueMatch(_ candidates: [Candidate], limit: Int = 5) -> Self? {
        guard let track = candidates.first, candidates.count <= limit else { return nil }
        let candidateCodes = candidates.map { ($0.isrcs ?? []).compactMap(\.normalizedISRC) }
        let codes = Set(candidateCodes.joined())
        guard codes.count == 1, candidateCodes.allSatisfy({ !$0.isEmpty }), let code = codes.first else { return nil }
        return Self(track: track, code: code)
    }

    static func playlistCopy(of track: PlaylistTrack, from localFiles: [PlaylistTrack], service: LyssnaService) async throws -> PlaylistTrack? {
        guard track.uri.spotifyCatalogLink(kind: "track") != nil else { return nil }
        let trackID = String(track.uri.dropFirst("spotify:track:".count))
        let title = Identity.name(track.title)
        guard !title.isEmpty else { return nil }
        var seen = Set<String>()
        let copies = localFiles.compactMap { row -> (PlaylistTrack, Identity, String)? in
            guard seen.insert(row.uri).inserted else { return nil }
            let song = Song(uri: row.uri, title: row.title, artist: row.artist)
            guard let identity = Identity(song), Identity.name(identity.title) == title,
                  let code = savedCode(for: song) else { return nil }
            return (row, identity, code)
        }
        guard !copies.isEmpty else { return nil }
        let reply = try await service.lookup("/v1/tracks/resolve", query: [URLQueryItem(name: "q", value: trackID)])
        let recordings = try reply?.decode(Response.self).tracks ?? []
        let matching = copies.filter { copy in
            let candidates = recordings.filter(copy.1.fits)
            return uniqueMatch(candidates)?.code == copy.2
        }
        guard matching.count == 1 else { return nil }
        let verified = matching[0].0
        return PlaylistTrack(["uri": verified.uri, "title": verified.title, "artist": verified.artist, "uid": track.uid])
    }

    private actor MusicBrainz {
        static let shared = MusicBrainz()
        private let http = LyricsHTTP()
        private let clock = ContinuousClock()
        private var nextRequest: ContinuousClock.Instant?

        private struct Results: Decodable {
            struct Recording: Decodable {
                struct Credit: Decodable {
                    struct Artist: Decodable { let name: String? }
                    let name: String?
                    let artist: Artist?
                }
                struct Release: Decodable { let title: String? }
                let title: String?
                let length: Double?
                let isrcs: [String]?
                let credits: [Credit]?
                let releases: [Release]?

                enum CodingKeys: String, CodingKey {
                    case title, length, isrcs, releases
                    case credits = "artist-credit"
                }
            }
            let count: Int
            let recordings: [Recording]
        }

        func match(_ identity: Identity) async throws -> LocalRecordingMatch? {
            guard identity.title.utf8.count <= 512, identity.artist.utf8.count <= 512 else { return nil }
            while let nextRequest, clock.now < nextRequest { try await clock.sleep(until: nextRequest) }
            try Task.checkCancellation()
            nextRequest = clock.now + .seconds(1)

            func quoted(_ value: String) -> String {
                let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }
            let artist = quoted(identity.artist)
            let duration = "\(max(1, identity.milliseconds - 2_000)) TO \(identity.milliseconds + 2_000)"
            let query = "recording:\(quoted(identity.title)) AND (artist:\(artist) OR artistname:\(artist) OR creditname:\(artist))"
                + " AND dur:[\(duration)] AND isrc:[* TO *]"
            let limit = 20
            let url = LyricsHTTP.url(host: "musicbrainz.org", path: "/ws/2/recording", query: [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "fmt", value: "json"),
                URLQueryItem(name: "limit", value: String(limit))
            ])
            let reply = try await http.request(url)
            guard reply.succeeded else { throw LyricsServiceError.rejected("MusicBrainz", status: reply.status) }
            let results = try reply.decode(Results.self)
            guard results.count <= limit, results.recordings.count == results.count else { return nil }
            let candidates = results.recordings.map { item in
                let albums = (item.releases ?? []).compactMap(\.title)
                let artists = item.credits?.flatMap { [$0.name, $0.artist?.name].compactMap { $0 } }
                return Candidate(title: item.title, artists: artists,
                                 album: albums.first(where: identity.sameAlbum) ?? albums.first,
                                 durationMS: item.length, isrcs: item.isrcs)
            }.filter(identity.fits)
            let sameAlbum = candidates.filter(identity.sameAlbum)
            return uniqueMatch(sameAlbum.isEmpty ? candidates : sameAlbum)
        }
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
