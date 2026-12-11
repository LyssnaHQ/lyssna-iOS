import CryptoKit
import Foundation

actor RemoteLyrics {
    private let lyssna: LyssnaService
    private let http = LyricsHTTP()
    private var retryAfter = [LyricSource: Date]()
    private var lastSpicyKey: String?
    private var recordingCodeCache = [String: (codes: [String], expires: Date)]()
    private var communityRequests = [URL: Task<LyricsHTTP.Reply?, any Error>]()
    private var winterCache = [URL: (schedule: WinterSchedule?, expires: Date)]()
    private var artworkCodes = [String: (code: String?, expires: Date)]()
    private var artworkURLs = [String: (url: URL?, expires: Date)]()
    private var artworkProject = ""

    init(lyssna: LyssnaService = .shared) { self.lyssna = lyssna }

    func fetch(_ source: LyricSource, for song: Song, uncurated: Bool = false, modelTiming: Bool = false) async throws -> LyricDocument? {
        try Task.checkCancellation()
        let document: LyricDocument?
        switch source {
        case .local, .spotify: return nil
        case .lyssna: document = try await community(for: song, uncurated: uncurated)
        case .apple: document = try await apple(for: song)
        case .spicy: document = try await spicy(for: song)
        case .lrcred: document = try await lrcRed(for: song, modelTiming: modelTiming)
        case .lrclib: document = try await lrcLib(for: song)
        case .netease: document = try await netease(for: song)
        case .unison: document = try await unison(for: song)
        }
        try Task.checkCancellation()
        guard var document, document.usable else { return nil }
        document.spotifyURI = song.uri
        document.isrc = document.isrc ?? song.recordingCode
        document.title = song.title
        document.artist = song.artist
        return document
    }

    func motionCover(for song: Song) async throws -> URL? {
        let config = await lyssna.configuration()
        guard config.allowAppleArtwork, config.lyricsAvailable else { return nil }
        if artworkProject != config.projectKey {
            artworkProject = config.projectKey
            artworkCodes.removeAll()
            artworkURLs.removeAll()
        }
        guard let upc = try await artworkCode(for: song, configuration: config),
              await lyssna.configuration() == config else { return nil }
        if let hit = artworkURLs[upc], hit.expires > Date() { return hit.url }
        let reply = try await lyssna.lookup("/v1/motion-artwork", query: [.init(name: "upc", value: upc)])
        try Task.checkCancellation()
        guard artworkProject == config.projectKey, await lyssna.configuration() == config else { return nil }
        let url = try reply?.decode(MotionReply.self).url.flatMap { url in
            url.scheme == "https" && url.host?.lowercased() == "mvod.itunes.apple.com" &&
                url.user == nil && url.password == nil && url.port == nil &&
                url.pathExtension.lowercased() == "mp4" ? url : nil
        }
        if artworkURLs.count >= 64, let oldest = artworkURLs.min(by: { $0.value.expires < $1.value.expires })?.key {
            artworkURLs[oldest] = nil
        }
        artworkURLs[upc] = (url, Date().addingTimeInterval(url == nil ? 90 : 300))
        return url
    }

    private func artworkCode(for song: Song, configuration: LyssnaConfiguration) async throws -> String? {
        if let code = Self.gtin(song.upc) { return code }
        guard let track = song.spotifyID else { return nil }
        let album = song.albumURI.flatMap { $0.spotifyCatalogLink(kind: "album") != nil ? $0 : nil }
        let key = album ?? track
        if let cached = [artworkCodes[key], artworkCodes[track]].compactMap({ $0 }).first(where: { $0.expires > Date() }) {
            return cached.code
        }
        let reply = try await lyssna.lookup("/v1/tracks/spotify/\(track)")
        let fields = try reply.map { try JSONSerialization.jsonObject(with: $0.data) as? [String: Any] } ?? nil
        let details = fields?["album"] as? [String: Any]
        let lookup = [details?["external_ids"] as? [String: Any], details, fields].compactMap { $0 }
        let codes = Set(lookup.flatMap { source in
            ["upc", "album_upc", "ean", "gtin"].compactMap { Self.gtin(source[$0] as? String) }
        })
        let code = codes.count == 1 ? codes.first : nil
        try Task.checkCancellation()
        guard artworkProject == configuration.projectKey, await lyssna.configuration() == configuration else { return nil }
        if artworkCodes.count >= 64, let oldest = artworkCodes.min(by: { $0.value.expires < $1.value.expires })?.key {
            artworkCodes[oldest] = nil
        }
        // A miss applies only to this track, since another track may carry the album's UPC.
        artworkCodes[code == nil ? track : key] = (code, Date().addingTimeInterval(code == nil ? 90 : 900))
        return code
    }

    private func community(for song: Song, uncurated: Bool) async throws -> LyricDocument? {
        guard let endpoint = communityEndpoint(for: song) else { return nil }
        if uncurated {
            var open = endpoint
            open.query.append(.init(name: "channel", value: "uncurated"))
            if let document = try? await communityLyrics(open, duration: song.duration) { return document }
            try Task.checkCancellation()
        }
        return try await communityLyrics(endpoint, duration: song.duration)
    }

    private func communityLyrics(_ endpoint: (path: String, query: [URLQueryItem]), duration: TimeInterval) async throws -> LyricDocument? {
        guard let reply = try await communityReply(endpoint), reply.status != 404 else { return nil }
        let view = try reply.decode(LyssnaLyricsReply.self)
        guard view.source == nil || view.source == "lyssna" else { return nil }
        return try fromLyssna(view, source: .lyssna, duration: duration)
    }

    func winterSchedule(for song: Song) async throws -> WinterSchedule? {
        guard let endpoint = communityEndpoint(for: song) else { return nil }
        let direct = try await cachedWinterSchedule(endpoint)
        if direct?.fits == true || direct?.decided == true || song.recordingCode != nil { return direct }
        // Desktop supplies the track's ISRC even when Spotify omits it from playback metadata.
        guard let code = try? await recordingCodes(for: song).first else { return direct }
        var resolved = song
        resolved.isrc = code
        guard let identified = communityEndpoint(for: resolved) else { return direct }
        return (try? await cachedWinterSchedule(identified)) ?? direct
    }

    func invalidateWinterSchedules() {
        winterCache.removeAll()
    }

    private func cachedWinterSchedule(_ endpoint: (path: String, query: [URLQueryItem])) async throws -> WinterSchedule? {
        let url = LyricsHTTP.url(host: "api.lyssna.org", path: endpoint.path, query: endpoint.query)
        if let cached = winterCache[url], cached.expires > Date() { return cached.schedule }
        guard let reply = try await communityReply(endpoint) else { return nil }
        return (try? reply.decode(WinterReply.self))?.gimmicks?.winter
    }

    private func communityEndpoint(for song: Song) -> (path: String, query: [URLQueryItem])? {
        let path: String
        var query = timedQuery("lyssna", duration: song.duration)
        if let id = song.spotifyID {
            path = "/v1/lyrics/spotify/\(id)"
            if let isrc = song.recordingCode { query.append(.init(name: "isrc", value: isrc)) }
        } else if let isrc = song.recordingCode {
            path = "/v1/lyrics/isrc/\(isrc)"
        } else {
            return nil
        }
        return (path, query)
    }

    private func communityReply(_ endpoint: (path: String, query: [URLQueryItem])) async throws -> LyricsHTTP.Reply? {
        let url = LyricsHTTP.url(host: "api.lyssna.org", path: endpoint.path, query: endpoint.query)
        if let pending = communityRequests[url] { return try await pending.value }
        let task = Task { try await lyssna.lookup(endpoint.path, query: endpoint.query, includingMiss: true) }
        communityRequests[url] = task
        defer { communityRequests[url] = nil }
        let reply = try await task.value
        if let reply {
            if winterCache.count >= 128, let oldest = winterCache.min(by: { $0.value.expires < $1.value.expires })?.key {
                winterCache.removeValue(forKey: oldest)
            }
            let season = (try? reply.decode(WinterReply.self))?.gimmicks?.winter
            winterCache[url] = (season, Date().addingTimeInterval(300))
        }
        return reply
    }

    private func apple(for song: Song) async throws -> LyricDocument? {
        guard await lyssna.configuration().lyricsAvailable else { return nil }
        let codes = (try? await recordingCodes(for: song)) ?? []
        try Task.checkCancellation()
        let query = timedQuery("apple_music", duration: song.duration)
        for code in codes {
            guard let reply = try await lyssna.lookup("/v1/lyrics/isrc/\(code)", query: query) else { continue }
            let view = try reply.decode(LyssnaLyricsReply.self)
            if let document = try fromApple(view, isrc: code, duration: song.duration) { return document }
        }

        guard let id = try await appleTrackID(for: song),
              let reply = try await lyssna.lookup("/v1/lyrics/apple_music/\(id)", query: query) else { return nil }
        let view = try reply.decode(LyssnaLyricsReply.self)
        return try fromApple(view, isrc: nil, duration: song.duration)
    }

    private func appleTrackID(for song: Song) async throws -> Int? {
        guard song.duration.isFinite, song.duration > 0, song.hasLookupMetadata else { return nil }
        let url = LyricsHTTP.url(host: "itunes.apple.com", path: "/search", query: [
            .init(name: "term", value: "\(song.title) \(song.artist)"),
            .init(name: "media", value: "music"), .init(name: "entity", value: "song"),
            .init(name: "limit", value: "10")
        ])
        guard let reply = try await request(url, source: .apple) else { return nil }
        let matches = try reply.decode(AppleSearchReply.self).results
        let title = Self.metadataKey(song.title)
        let artist = Self.metadataKey(song.artist)
        let expectedDuration = song.duration * 1_000

        let matching = matches.filter {
            guard let id = $0.trackId, id > 0, let length = $0.trackTimeMillis else { return false }
            return Self.metadataKey($0.trackName) == title
                && " \(Self.metadataKey($0.artistName)) ".contains(" \(artist) ")
                && abs(length - expectedDuration) <= 2_000
        }
        return matching.min {
            abs(($0.trackTimeMillis ?? 0) - expectedDuration) < abs(($1.trackTimeMillis ?? 0) - expectedDuration)
        }?.trackId
    }

    private func fromApple(_ view: LyssnaLyricsReply, isrc: String?, duration: TimeInterval) throws -> LyricDocument? {
        guard view.source == "apple_music",
              let appleID = view.appleID, appleID.range(of: #"^[0-9]{1,15}$"#, options: .regularExpression) != nil else { return nil }
        guard var document = try fromLyssna(view, source: .apple, duration: duration) else { return nil }
        document.appleTrackID = appleID
        let resolvedISRC = Self.isrc(view.isrc) ?? isrc
        if document.timing == .word, let ttml = view.ttml,
           let resolvedISRC {
            let sha = SHA256.hash(data: Data(ttml.utf8)).map { String(format: "%02x", $0) }.joined()
            document.appleOriginal = AppleOriginal(appleID: appleID, sha256: sha, isrc: resolvedISRC)
        }
        document.isrc = resolvedISRC ?? document.isrc
        return document
    }

    private func fromLyssna(
        _ view: LyssnaLyricsReply, source: LyricSource, duration: TimeInterval
    ) throws -> LyricDocument? {
        var document: LyricDocument
        if let ttml = view.ttml, !ttml.stripped.isEmpty {
            document = try LyricFiles.parse(Data(ttml.utf8), duration: duration, source: source)
        } else if view.instrumental == true || view.song?.instrumental == true {
            document = LyricDocument(source: source, instrumental: true)
        } else {
            return nil
        }
        if view.timing == "static" { document.timing = .text }
        if view.timing == "line", document.timing != .text {
            document.timing = .line
            for index in document.lines.indices { document.lines[index].words = [] }
        }
        if let credit = view.credit?.text?.stripped, !credit.isEmpty { document.credit = credit }
        document.winterSchedule = view.gimmicks?.winter
        document.contributors = Array(Set(document.contributors + (view.contributors ?? []).compactMap(\.username))).sorted()
        if source == .lyssna, view.song?.id != nil || view.contributors != nil {
            document.attribution = LyssnaAttribution(songID: view.song?.id.flatMap(UUID.init(uuidString:)),
                                                   revisionID: view.revisionID.flatMap(UUID.init(uuidString:)),
                                                   contributors: (view.contributors ?? []).prefix(60).map(\.credit))
        }
        document.isrc = Self.isrc(view.isrc) ?? document.isrc
        if let offset = view.offset, offset.isFinite {
            document.providerLinkOffset = offset / 1_000
            document.offset += offset / 1_000
        }
        return document
    }

    private func timedQuery(_ source: String, duration: TimeInterval) -> [URLQueryItem] {
        let source = URLQueryItem(name: "source", value: source)
        guard (1...3_600).contains(duration) else { return [source] }
        return [source, .init(name: "duration_ms", value: String(Int((duration * 1_000).rounded())))]
    }

    private func lrcRed(for song: Song, modelTiming: Bool) async throws -> LyricDocument? {
        let codes = try await recordingCodes(for: song)
        for code in codes {
            try Task.checkCancellation()
            let url = LyricsHTTP.url(host: "lrc.red", path: "/s/\(code).ttml")
            guard let reply = try await request(url, source: .lrcred) else { continue }
            var document = try LyricFiles.parse(reply.data, duration: song.duration, source: .lrcred)
            guard modelTiming || document.timingByModel != true else { continue }
            document.isrc = code
            return document
        }
        return nil
    }

    private func unison(for song: Song) async throws -> LyricDocument? {
        let host = "unison.betterlyrics.org"
        var query = [URLQueryItem]()
        if let spotifyID = song.spotifyID { query.append(.init(name: "spotify", value: spotifyID)) }
        if let isrc = song.recordingCode { query.append(.init(name: "isrc", value: isrc)) }
        if !song.title.stripped.isEmpty, !song.artist.stripped.isEmpty {
            query.append(.init(name: "song", value: song.title))
            query.append(.init(name: "artist", value: song.artist))
            if (1...3_600).contains(song.duration) {
                query.append(.init(name: "duration", value: String(Int(song.duration.rounded()))))
            }
        }
        guard !query.isEmpty else { return nil }
        let url = LyricsHTTP.url(host: host, path: "/lyrics", query: query)
        guard let reply = try await request(url, source: .unison) else { return nil }
        let result = try reply.decode(UnisonReply.self)
        guard result.success == true, let sync = result.data, !sync.lyrics.stripped.isEmpty,
              sync.videoId.wholeMatch(of: #/[A-Za-z0-9_-]{11}/#) != nil,
              sync.submitter.keyId.wholeMatch(of: #/[A-Fa-f0-9]{64}/#) != nil,
              !sync.submitter.displayName.stripped.isEmpty else { return nil }

        var document: LyricDocument
        switch sync.format {
        case "ttml", "lrc":
            document = try LyricFiles.parse(Data(sync.lyrics.utf8), duration: song.duration, source: .unison)
        case "plain":
            let lines = sync.lyrics.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .prefix(4_000).map { LyricLine(text: String($0).stripped) }
            document = LyricDocument(lines: lines, source: .unison).prepared(for: song.duration)
        default:
            return nil
        }
        var links = document.creditLinks ?? []
        links.append(LyricCreditLink(name: sync.submitter.displayName.stripped,
                                     url: LyricsHTTP.url(host: host, path: "/curator/\(sync.submitter.keyId)"),
                                     role: "Synced by", avatarURL: CreditPortrait.url(sync.submitter.avatarUrl)))
        links.append(LyricCreditLink(name: "Unison", url: LyricsHTTP.url(host: host, path: "/song/\(sync.videoId)")))
        document.creditLinks = links
        return document
    }

    func recordingCodes(for song: Song) async throws -> [String] {
        if let code = song.recordingCode { return [code] }
        guard let id = song.spotifyID, await lyssna.configuration().lyricsAvailable else { return [] }
        if let cached = recordingCodeCache[id], cached.expires > Date() { return cached.codes }

        let reply = try await lyssna.lookup("/v1/tracks/spotify/\(id)")
        let result = try reply?.decode(TrackReply.self)
        try Task.checkCancellation()
        var seen = Set<String>()
        let codes = Array((result?.isrcs ?? []).compactMap(Self.isrc).filter { seen.insert($0).inserted }.prefix(3))
        if recordingCodeCache.count >= 96, let first = recordingCodeCache.keys.first { recordingCodeCache[first] = nil }
        recordingCodeCache[id] = (codes, Date().addingTimeInterval(codes.isEmpty ? 60 : 900))
        return codes
    }

    private func lrcLib(for song: Song) async throws -> LyricDocument? {
        guard song.hasLookupMetadata else { return nil }
        var query: [URLQueryItem] = [
            .init(name: "track_name", value: song.title), .init(name: "artist_name", value: song.artist)
        ]
        if !song.album.stripped.isEmpty { query.append(.init(name: "album_name", value: song.album)) }
        if (1...3_600).contains(song.duration) {
            query.append(.init(name: "duration", value: String(Int(song.duration.rounded()))))
        }
        let url = LyricsHTTP.url(host: "lrclib.net", path: "/api/get", query: query)
        guard let reply = try await request(url, source: .lrclib) else { return nil }
        let lyrics = try reply.decode(LRCLIBReply.self)
        if lyrics.instrumental == true { return LyricDocument(source: .lrclib, instrumental: true) }
        if let synced = lyrics.syncedLyrics, !synced.stripped.isEmpty {
            let document = LyricFiles.lrc(synced, duration: song.duration, source: .lrclib)
            if document.timing != .text || lyrics.plainLyrics == nil { return document }
        }
        guard let plain = lyrics.plainLyrics, !plain.stripped.isEmpty else { return nil }
        return LyricFiles.lrc(plain, duration: song.duration, source: .lrclib)
    }

    private func netease(for song: Song) async throws -> LyricDocument? {
        guard song.hasLookupMetadata else { return nil }
        let host = "music.xianqiao.wang"
        let root = "/neteaseapiv2"
        let lookup = LyricsHTTP.url(host: host, path: "\(root)/search", query: [
            .init(name: "limit", value: "10"), .init(name: "type", value: "1"),
            .init(name: "keywords", value: "\(song.title) \(song.artist)")
        ])
        guard let search = try await request(lookup, source: .netease),
              let matches = try search.decode(NeteaseSearchReply.self).result?.songs else { return nil }

        let title = Self.metadataKey(song.title)
        let artist = Self.metadataKey(song.artist)
        let album = Self.metadataKey(song.album)
        let length = song.duration * 1_000
        let confident = matches.filter { item in
            guard item.id > 0, Self.metadataKey(item.name) == title else { return false }
            let artists = (item.artists ?? item.ar ?? []).map { Self.metadataKey($0.name) }
            return artists.contains(artist) || artists.joined(separator: " ") == artist
        }
        let match = confident.first {
            !album.isEmpty && Self.metadataKey(($0.album ?? $0.al)?.name) == album
                && (length <= 0 || abs(($0.duration ?? $0.dt ?? length) - length) <= 3_000)
        } ?? confident.first {
            length > 0 && abs(($0.duration ?? $0.dt ?? 0) - length) <= 3_000
        } ?? (length <= 0 && confident.count == 1 ? confident.first : nil)
        guard let match else { return nil }

        let url = LyricsHTTP.url(host: host, path: "\(root)/lyric", query: [.init(name: "id", value: String(match.id))])
        guard let reply = try await request(url, source: .netease) else { return nil }
        let result = try reply.decode(NeteaseLyricsReply.self)
        guard let text = result.lrc?.lyric else { return nil }
        var document = LyricFiles.lrc(text, duration: song.duration, source: .netease)
        let translations = result.tlyric?.lyric.map { Self.timedText($0, duration: song.duration) } ?? [:]
        let readings = result.romalrc?.lyric.map { Self.timedText($0, duration: song.duration) } ?? [:]
        for index in document.lines.indices {
            guard let time = Self.lyricMilliseconds(document.lines[index].start) else { continue }
            document.lines[index].translation = translations[time] ?? ""
            document.lines[index].romanization = readings[time] ?? ""
        }
        return document
    }

    private func spicy(for song: Song) async throws -> LyricDocument? {
        let config = await lyssna.configuration()
        guard !config.spicyKey.isEmpty, let id = song.spotifyID ?? song.recordingCode else { return nil }
        if lastSpicyKey != config.spicyKey {
            lastSpicyKey = config.spicyKey
            retryAfter[.spicy] = nil
        }
        let url = LyricsHTTP.url(host: "api.spicylyrics.org", path: "/v1/lyrics/\(id)")
        guard let reply = try await request(url, source: .spicy, headers: [
            "Authorization": "Bearer \(config.spicyKey)", "Accept": "application/json"
        ]), await lyssna.configuration().spicyKey == config.spicyKey else { return nil }
        let envelope = try reply.decode(SpicyReply.self)
        guard let payload = envelope.body, envelope.status == nil || envelope.status == 200,
              song.spotifyID == nil || payload.id == song.spotifyID else { return nil }

        var document = LyricDocument(source: .spicy)
        switch payload.source {
        case "spicy_lyrics":
            let uploader = payload.attribution?.uploader?.link(role: "Uploader")
                ?? payload.legacyAttribution?.uploader?.link(role: "Uploader")
            let maker = payload.attribution?.maker?.link(role: "Maker")
                ?? payload.legacyAttribution?.maker?.link(role: "Maker")
            document.credit = "Spicy Lyrics"
            document.creditLinks = [uploader, maker].compactMap { $0 }
        case "apple_music":
            document.upstreamSource = .apple
            document.credit = "Apple Music (via Spicy Lyrics)"
        case "spotify":
            document.upstreamSource = .spotify
            document.credit = "Spotify via Spicy Lyrics"
        default: return nil
        }
        document.writers = (payload.writers ?? payload.legacyWriters ?? []).compactMap(\.name)
        if payload.type == "Instrumental" {
            document.instrumental = true
            return document
        }
        document.timing = payload.type == "Syllable" ? .word : payload.type == "Line" ? .line : .text
        for entry in payload.content ?? payload.lines ?? [] where entry.type != "Interlude" {
            let singer: Singer = entry.oppositeAligned == true ? .duet : .lead
            let lead = (entry.lead ?? entry.vocal).line(singer: singer, backing: false, defaults: entry.vocal)
            if let lead { document.lines.append(lead) }
            for vocal in entry.background ?? [] {
                if var line = vocal.line(singer: singer, backing: true, defaults: entry.vocal) {
                    line.backingFor = lead?.id
                    document.lines.append(line)
                }
            }
        }
        if document.timing == .text, document.lines.isEmpty, let text = payload.text {
            document.lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .prefix(4_000).map { LyricLine(text: String($0)) }
        }
        return document.prepared(for: song.duration)
    }

    private func request(
        _ url: URL, source: LyricSource, headers: [String: String] = [:]
    ) async throws -> LyricsHTTP.Reply? {
        guard Date() >= (retryAfter[source] ?? .distantPast) else { throw LyricsServiceError.rateLimited }
        let reply = try await http.request(url, headers: headers)
        if reply.status == 404 { return nil }
        if reply.status == 429 || (reply.status == 503 && reply.response.value(forHTTPHeaderField: "Retry-After") != nil) {
            retryAfter[source] = max(retryAfter[source] ?? .distantPast, reply.retryDate())
            throw LyricsServiceError.rateLimited
        }
        guard reply.succeeded else {
            if source == .spicy, [401, 403].contains(reply.status) {
                retryAfter[source] = reply.retryDate(fallback: 300)
            }
            throw LyricsServiceError.rejected(source.title, status: reply.status)
        }
        return reply
    }

    private static func metadataKey(_ value: String?) -> String {
        guard let value else { return "" }
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                             locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func timedText(_ text: String, duration: TimeInterval) -> [Int: String] {
        let parsed = LyricFiles.lrc(text, duration: duration, source: .netease)
        guard parsed.timing != .text else { return [:] }
        let entries = parsed.lines.compactMap { line in
            lyricMilliseconds(line.start).map { ($0, line.text) }
        }
        return Dictionary(entries, uniquingKeysWith: { first, _ in first })
    }

    private static func lyricMilliseconds(_ seconds: TimeInterval) -> Int? {
        guard (0...360_000).contains(seconds) else { return nil }
        return Int((seconds * 1_000).rounded())
    }

    private static func isrc(_ value: String?) -> String? {
        let code = value?.stripped.replacingOccurrences(of: "-", with: "").uppercased()
        return code?.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) == nil ? nil : code
    }

    private static func gtin(_ value: String?) -> String? {
        guard let value else { return nil }
        let digits = Array(value.stripped.utf8)
        guard (8...14).contains(digits.count), digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let padded = Array(repeating: UInt8(48), count: 14 - digits.count) + digits
        let sum = padded.enumerated().reduce(0) { $0 + Int($1.element - 48) * ($1.offset.isMultiple(of: 2) ? 3 : 1) }
        return sum.isMultiple(of: 10) ? String(decoding: padded, as: UTF8.self) : nil
    }
}

private extension Song {
    var hasLookupMetadata: Bool { !title.stripped.isEmpty && !artist.stripped.isEmpty }
}

private struct MotionReply: Decodable { var url: URL? }
private struct TrackReply: Decodable { var isrcs: [String]? }

private struct LyssnaLyricsReply: Decodable {
    struct SongInfo: Decodable {
        var id: String?
        var instrumental: Bool?
    }
    struct Credit: Decodable { var text: String? }
    struct Contributor: Decodable {
        var username: String?
        var avatar: String?
        var share: Double?
        var textShare: Double?
        var timingShare: Double?

        enum CodingKeys: String, CodingKey {
            case username, share
            case avatar = "avatar_url", textShare = "text_share", timingShare = "timing_share"
        }

        var credit: LyricContributor {
            let label = username?.stripped
            return LyricContributor(name: label?.isEmpty == false ? label : nil, avatarURL: CreditPortrait.url(avatar),
                                    share: share, textShare: textShare, timingShare: timingShare)
        }
    }

    var source: String?
    var song: SongInfo?
    var appleID: String?
    var isrc: String?
    var instrumental: Bool?
    var credit: Credit?
    var contributors: [Contributor]?
    var revisionID: String?
    var gimmicks: WinterReply.Gimmicks?
    var ttml: String?
    var offset: Double?
    var timing: String?

    enum CodingKeys: String, CodingKey {
        case source, song, appleID = "apple_id", isrc, instrumental, credit, contributors, ttml, gimmicks
        case offset = "offset_ms", timing = "timing_kind", revisionID = "revision_id"
    }
}

private struct AppleSearchReply: Decodable {
    struct Track: Decodable {
        var trackId: Int?
        var trackName: String?
        var artistName: String?
        var trackTimeMillis: Double?
    }
    var results: [Track]
}

private struct LRCLIBReply: Decodable {
    var instrumental: Bool?
    var syncedLyrics: String?
    var plainLyrics: String?
}

private struct NeteaseSearchReply: Decodable {
    struct Record: Decodable {
        struct Name: Decodable { var name: String? }
        var id: Int
        var name: String?
        var duration: Double?
        var dt: Double?
        var album: Name?
        var al: Name?
        var artists: [Name]?
        var ar: [Name]?
    }
    struct Result: Decodable { var songs: [Record]? }
    var result: Result?
}

private struct NeteaseLyricsReply: Decodable {
    struct Text: Decodable { var lyric: String? }
    var lrc: Text?
    var tlyric: Text?
    var romalrc: Text?
}

private struct SpicyReply: Decodable {
    var body: Payload?
    var status: Int?

    enum CodingKeys: String, CodingKey { case body = "Body", status = "Status" }

    struct Payload: Decodable {
        var id: String?
        var source: String?
        var type: String?
        var text: String?
        var content: [Entry]?
        var lines: [Entry]?
        var writers: [Writer]?
        var legacyWriters: [Writer]?
        var attribution: Attribution?
        var legacyAttribution: Attribution?

        enum CodingKeys: String, CodingKey {
            case id, source, type = "Type", text = "Text", content = "Content", lines = "Lines"
            case writers = "SongWriters", legacyWriters = "Songwriters"
            case attribution = "UploadAttribution", legacyAttribution = "TTMLUploadMetadata"
        }
    }

    struct Writer: Decodable {
        var name: String?

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                name = text
            } else {
                name = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .name)
            }
        }

        enum CodingKeys: String, CodingKey { case name }
    }

    struct Attribution: Decodable {
        var uploader: Person?
        var maker: Person?

        enum CodingKeys: String, CodingKey { case uploader = "Uploader", maker = "Maker" }
    }

    struct Person: Decodable {
        var id: String?
        var username: String?
        var discord: String?
        var displayName: String?
        var url: URL?
        var avatar: String?
        var avatarUrl: String?
        var avatarURL: String?

        enum CodingKeys: String, CodingKey {
            case id, username, discord, displayName, url, avatar, avatarUrl
            case avatarURL = "avatar_url"
        }

        func link(role: String) -> LyricCreditLink? {
            let label = displayName ?? username ?? id
            let allowedURL = url.flatMap { url in
                url.scheme == "https" && url.host?.lowercased() == "spicylyrics.org"
                    && url.user == nil && url.password == nil && url.port == nil ? url : nil
            }
            let profile = allowedURL ?? id.flatMap { id in
                id.range(of: #"^[0-9]{1,24}$"#, options: .regularExpression) != nil
                    ? LyricsHTTP.url(host: "spicylyrics.org", path: "/uid/\(id)") : nil
            }
            guard let label, !label.stripped.isEmpty, let profile else { return nil }
            let portrait = avatarURL ?? avatarUrl ?? avatar
            let image = CreditPortrait.url(portrait) ?? discordAvatar(portrait)
            return LyricCreditLink(name: label.stripped, url: profile, role: role, avatarURL: image,
                                   discordID: id, discordUsername: discord)
        }

        private func discordAvatar(_ value: String?) -> URL? {
            guard let id, id.range(of: #"^[0-9]{1,24}$"#, options: .regularExpression) != nil,
                  let value, value.range(of: #"^(?:a_)?[a-fA-F0-9]{1,64}$"#, options: .regularExpression) != nil else { return nil }
            return LyricsHTTP.url(host: "cdn.discordapp.com", path: "/avatars/\(id)/\(value).webp",
                                  query: [.init(name: "size", value: "64")])
        }
    }

    struct Entry: Decodable {
        var type: String?
        var oppositeAligned: Bool?
        var lead: Vocal?
        var background: [Vocal]?
        var vocal: Vocal

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                vocal = Vocal(text: text)
                return
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            type = try fields.decodeIfPresent(String.self, forKey: .type)
            oppositeAligned = try fields.decodeIfPresent(Bool.self, forKey: .oppositeAligned)
            lead = try fields.decodeIfPresent(Vocal.self, forKey: .lead)
            background = try fields.decodeIfPresent([Vocal].self, forKey: .background)
            vocal = try Vocal(from: decoder)
        }

        enum CodingKeys: String, CodingKey {
            case type = "Type", oppositeAligned = "OppositeAligned", lead = "Lead", background = "Background"
        }
    }

    struct Vocal: Decodable {
        var text: String?
        var start: Double?
        var end: Double?
        var translation: String?
        var romanization: String?
        var syllables: [Syllable]?

        enum CodingKeys: String, CodingKey {
            case text = "Text", start = "StartTime", end = "EndTime", translation = "TranslatedText"
            case romanization = "TransliteratedText", syllables = "Syllables"
        }

        func line(singer: Singer, backing: Bool, defaults: Vocal) -> LyricLine? {
            let start = max(self.start ?? defaults.start ?? 0, 0)
            let end = max(self.end ?? defaults.end ?? start, start)
            let parts = (syllables ?? []).filter { !($0.text ?? "").stripped.isEmpty }
            let words = parts.enumerated().map { index, part in
                let beginsWord = index > 0 && parts[index - 1].joinsForward != true
                let text = (beginsWord ? " " : "") + (part.text ?? "")
                let wordStart = max(part.start ?? start, 0)
                return LyricWord(text: text, start: wordStart, end: max(part.end ?? end, wordStart))
            }
            let joined = words.map(\.text).joined()
            let text = joined.isEmpty ? (self.text ?? (backing ? nil : defaults.text) ?? "") : joined
            guard !text.stripped.isEmpty else { return nil }
            let reading = parts.enumerated().map { index, part in
                let previous = index > 0 ? parts[index - 1] : nil
                let separator = previous != nil && (previous?.readingJoinsForward ?? previous?.joinsForward) != true ? " " : ""
                return separator + (part.reading ?? "")
            }.joined().stripped
            return LyricLine(
                text: text, start: words.first?.start ?? start, end: words.last?.end ?? end, words: words,
                translation: translation ?? "", romanization: romanization ?? reading,
                singer: singer, backing: backing
            )
        }
    }

    struct Syllable: Decodable {
        var text: String?
        var start: Double?
        var end: Double?
        var joinsForward: Bool?
        var reading: String?
        var readingJoinsForward: Bool?

        enum CodingKeys: String, CodingKey {
            case text = "Text", start = "StartTime", end = "EndTime", joinsForward = "IsPartOfWord"
            case reading = "TransliteratedText", readingJoinsForward = "TransliteratedIsPartOfWord"
        }
    }
}

private struct UnisonReply: Decodable {
    var success: Bool?
    var data: Sync?

    struct Sync: Decodable {
        var lyrics: String
        var format: String
        var videoId: String
        var submitter: Submitter
    }

    struct Submitter: Decodable {
        var keyId: String
        var displayName: String
        var avatarUrl: String?
    }
}
