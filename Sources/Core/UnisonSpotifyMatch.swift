import Foundation

enum UnisonSpotifyMatch {
    private struct Catalogue: Decodable { let tracks: [LocalRecordingMatch.Candidate]? }

    private struct Match: Sendable {
        let uri: String
        let isrc: Bool
        let album: Bool
    }

    @MainActor
    static func find(_ song: UnisonPublicProfile.Submission, playback: Playback, service: LyssnaService) async -> String? {
        guard let search = playback.searchRecordings else { return nil }
        let artists = names(song.artist)
        let title = normalize(song.song)
        let album = normalize(song.album)
        guard !title.isEmpty else { return nil }
        async let recording = UnisonPublicProfile.recordingCode(for: song)
        let initial = await rows(for: "\(song.song) \(song.artist ?? "")".stripped, using: search)
        let code = await recording
        guard !Task.isCancelled else { return nil }
        let isrcRows: [[String: String]]
        if let code { isrcRows = await rows(for: "isrc:\(code)", using: search) }
        else { isrcRows = [] }
        guard !Task.isCancelled else { return nil }

        var seen = Set<String>()
        let candidates = (isrcRows + initial).compactMap { row -> (String, [String: String])? in
            guard let uri = row["uri"]?.spotifyTrackURI, !row["title", default: ""].isEmpty,
                  seen.insert(uri).inserted else { return nil }
            return (uri, row)
        }
        let hasCatalogue = await service.configuration().lyricsAvailable
        return await withTaskGroup(of: (Int, Match?).self) { group in
            for (index, entry) in candidates.prefix(10).enumerated() {
                let (uri, row) = entry
                group.addTask {
                    let directCode = code != nil && row["isrc"]?.normalizedISRC == code
                    if directCode { return (index, Match(uri: uri, isrc: true, album: normalize(row["album"]) == album)) }
                    let nativeMatch = normalize(row["title"]) == title && !artists.isDisjoint(with: names(row["artist"]))
                        && near(song.duration, milliseconds: row["duration_ms"].flatMap(Double.init))
                    if hasCatalogue {
                        let id = String(uri.dropFirst("spotify:track:".count))
                        let reply = try? await service.lookup("/v1/tracks/resolve", query: [.init(name: "q", value: id)])
                        let tracks = (try? reply?.decode(Catalogue.self))?.tracks ?? []
                        let exact = tracks.first { code != nil && ($0.isrcs ?? []).contains { $0.normalizedISRC == code } }
                        if let exact { return (index, Match(uri: uri, isrc: true, album: normalize(exact.album) == album)) }
                        let named = tracks.filter {
                            normalize($0.title) == title && !artists.isDisjoint(with: ($0.artists ?? []).map { normalize($0) })
                                && near(song.duration, milliseconds: $0.durationMS)
                        }
                        if !named.isEmpty {
                            let albumMatch = !album.isEmpty && named.contains { normalize($0.album) == album }
                            return (index, Match(uri: uri, isrc: false, album: albumMatch))
                        }
                        if !tracks.isEmpty { return (index, nil) }
                    }
                    return (index, nativeMatch ? Match(uri: uri, isrc: false, album: !album.isEmpty && normalize(row["album"]) == album) : nil)
                }
            }
            var matches = [(Int, Match)]()
            for await (index, match) in group {
                if let match { matches.append((index, match)) }
            }
            return matches.sorted { lhs, rhs in
                if lhs.1.isrc != rhs.1.isrc { return lhs.1.isrc }
                if lhs.1.album != rhs.1.album { return lhs.1.album }
                return lhs.0 < rhs.0
            }.first?.1.uri
        }
    }

    @MainActor
    private static func rows(for query: String, using search: (String, @escaping ([[String: String]]) -> Void) -> Bool) async -> [[String: String]] {
        await withCheckedContinuation { continuation in
            if !search(query, { continuation.resume(returning: $0) }) { continuation.resume(returning: []) }
        }
    }

    private static func names(_ value: String?) -> Set<String> {
        guard let value else { return [] }
        let values = [value] + value.split { ",、·".contains($0) }.map(String.init)
        return Set(values.map(normalize).filter { !$0.isEmpty })
    }

    private static func normalize(_ value: String?) -> String {
        String((value ?? "").precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func near(_ seconds: Double?, milliseconds: Double?) -> Bool {
        guard let seconds, seconds > 0, let milliseconds, milliseconds > 0 else { return true }
        return abs(seconds * 1_000 - milliseconds) <= 8_000
    }
}
