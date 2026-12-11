import CryptoKit
import Foundation
import Security

struct LyssnaConfiguration: Codable, Equatable, Sendable {
    var projectKey = ""
    var clientID = ""
    var spicyKey = ""
    var allowAppleArtwork = false

    var lyricsAvailable: Bool { !projectKey.isEmpty }
    var accountAvailable: Bool { lyricsAvailable && !clientID.isEmpty }

    static func bundled() -> Self {
        var projectKey = Bundle.main.object(forInfoDictionaryKey: "LyssnaProjectKey") as? String ?? ""
        if projectKey.stripped.isEmpty,
           let url = LyssnaResources.url("ProviderDefaults", extension: "plist"),
           let data = try? Data(contentsOf: url),
           let defaults = try? PropertyListDecoder().decode([String: String].self, from: data) {
            projectKey = defaults["LyssnaProjectKey"] ?? ""
        }
        return LyssnaConfiguration(
            projectKey: projectKey,
            clientID: Bundle.main.object(forInfoDictionaryKey: "LyssnaClientID") as? String ?? "",
            spicyKey: Bundle.main.object(forInfoDictionaryKey: "LyssnaSpicyKey") as? String
                ?? "sl_pk_2bickG_gRxepd6CvYUPwUpsMcLWaOE9zJ3mdk9fEF8Y",
            allowAppleArtwork: true
        )
    }

    func validated() throws -> Self {
        var value = self
        value.projectKey = value.projectKey.stripped
        value.spicyKey = value.spicyKey.stripped
        value.clientID = value.clientID.stripped
        guard value.projectKey.isEmpty || Self.isPublicKey(value.projectKey, prefix: "lk_pub_") else {
            throw LyricsServiceError.unavailable("Enter a Lyssna publishable project key beginning with lk_pub_.")
        }
        guard value.spicyKey.isEmpty || Self.isPublicKey(value.spicyKey, prefix: "sl_pk_") else {
            throw LyricsServiceError.unavailable("Enter a Spicy Lyrics publishable key beginning with sl_pk_.")
        }
        guard value.clientID.isEmpty || UUID(uuidString: value.clientID) != nil else {
            throw LyricsServiceError.unavailable("Enter the registered Lyssna client ID.")
        }
        return value
    }

    private static func isPublicKey(_ value: String, prefix: String) -> Bool {
        let contents = value.dropFirst(prefix.count)
        return value.hasPrefix(prefix) && (16...200).contains(contents.utf8.count) && contents.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

struct LyssnaSignIn: Sendable {
    var url: URL
    fileprivate var verifier: String
    fileprivate var state: String
}

struct LyssnaProfile: Sendable {
    var id: UUID?
    var username: String
    var role: String?
    var emailVerified: Bool
    var reputation: Int?
    var tier: String?
    var tierLevel: Int?

    var canReview: Bool { ["reviewer", "moderator", "admin"].contains(role?.lowercased() ?? "") }
    var isAdministrator: Bool { role?.lowercased() == "admin" }
    var canMarkInstrumental: Bool { canReview || role?.lowercased() == "uploader" || (tierLevel ?? 0) >= 3 }
}

struct LyssnaSubmission: Sendable {
    var approved: Bool
    var message: String
}

actor LyssnaService {
    static let shared = LyssnaService()

    private static let apiHost = "api.lyssna.org"
    private static let callback = "https://lyssna.org/connect/code"
    private static let configurationKey = "Lyssna.providers.configuration"
    private static let delegationKey = "Lyssna.account.delegation"
    private let http = LyricsHTTP()
    private let store = LyssnaCredentialStore()
    private var config: LyssnaConfiguration
    private var credentials: Credentials?
    private var projectRevision = 0
    private var accountRevision = 0
    private var spicyPullStatus: (revision: Int, affected: Bool)?
    private var pendingSignIn: String?
    private var exchangingCode: String?
    private var installationTask: Task<String, Error>?
    private var refreshTask: Task<Tokens, Error>?
    private var registrationAllowedAt = Date.distantPast
    private var retryAfter = Date.distantPast
    private var appleRetryAfter = Date.distantPast
    private var projectUnavailable = false
    private var submitting = false
    private var appleSyncCredits = [UUID: Bool]()
    private var songWriterCredits = [UUID: (names: [String], expires: Date)]()

    init() {
        let stored = UserDefaults.standard.data(forKey: Self.configurationKey)
        let bundled = (try? LyssnaConfiguration.bundled().validated()) ?? LyssnaConfiguration()
        var resolved = stored.flatMap { try? JSONDecoder().decode(LyssnaConfiguration.self, from: $0) } ?? bundled
        // Older installations may have saved the previous bundled project key while changing other settings.
        let savedKeyDigest = SHA256.hash(data: Data(resolved.projectKey.stripped.utf8)).map { String(format: "%02x", $0) }.joined()
        if resolved.projectKey.stripped.isEmpty || savedKeyDigest == "db6ec14532f8e56cee38f104e64e5a8fdd1ab45fda00c730428b8551e385bb9b" {
            resolved.projectKey = bundled.projectKey
        }
        if resolved.spicyKey.stripped.isEmpty { resolved.spicyKey = bundled.spicyKey }
        config = resolved
    }

    func configuration() -> LyssnaConfiguration { config }

    func recordPlay(songID: UUID?, appleID: String?) async {
        guard let installation = registeredInstallation else { return }
        let key = "Lyssna.activityClientID"
        let defaults = UserDefaults.standard
        let client = defaults.string(forKey: key) ?? UUID().uuidString.lowercased()
        defaults.set(client, forKey: key)
        guard let body = try? json(["client_id": client]) else { return }
        if let songID {
            let path = "/v1/songs/\(songID.uuidString.lowercased())/play"
            if (try? loadCredentials().tokens) != nil {
                _ = try? await accountRequest(path, method: "POST", body: body)
            } else {
                _ = try? await send(path, method: "POST", body: body, installation: installation)
            }
        } else if let appleID, appleID.wholeMatch(of: #/[0-9]{1,15}/#) != nil {
            _ = try? await send("/v1/external/apple_music/\(appleID)/play", method: "POST", body: body, installation: installation)
        }
    }

    func updatePresence() async -> TimeInterval {
        guard let reply = try? await api("/v1/presence", method: "POST") else { return 60 }
        if reply.status == 429 { return min(86_400, max(60, reply.retryDate().timeIntervalSinceNow)) }
        let seconds = reply.response.value(forHTTPHeaderField: "Lyssna-Presence").flatMap(Double.init)
        return min(86_400, max(60, (seconds?.isFinite == true ? seconds ?? 3_600 : 3_600) - 60))
    }

    func leavePresence() async {
        guard let installation = registeredInstallation else { return }
        _ = try? await send("/v1/presence", method: "DELETE", body: nil, installation: installation)
    }

    func configure(_ value: LyssnaConfiguration) throws {
        var updated = try value.validated()
        if updated.projectKey.isEmpty || updated.spicyKey.isEmpty {
            let bundled = try LyssnaConfiguration.bundled().validated()
            if updated.projectKey.isEmpty { updated.projectKey = bundled.projectKey }
            if updated.spicyKey.isEmpty { updated.spicyKey = bundled.spicyKey }
        }
        let encoded = try JSONEncoder().encode(updated)

        if updated.projectKey != config.projectKey || updated.clientID != config.clientID {
            if config.accountAvailable { try store.write(nil) }
            credentials = Credentials()
            projectRevision += 1
            accountRevision += 1
            stopDelegation()
            pendingSignIn = nil
            exchangingCode = nil
            installationTask?.cancel()
            installationTask = nil
            refreshTask?.cancel()
            refreshTask = nil
            registrationAllowedAt = .distantPast
            retryAfter = .distantPast
            appleRetryAfter = .distantPast
            projectUnavailable = false
            songWriterCredits.removeAll()
        }
        config = updated
        UserDefaults.standard.set(encoded, forKey: Self.configurationKey)
    }

    func beginSignIn(staff: Bool = false) throws -> LyssnaSignIn {
        guard config.accountAvailable else {
            throw LyricsServiceError.unavailable("Set the Lyssna project key and registered client ID first.")
        }
        let verifier = try Self.random()
        let state = try Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let url = LyricsHTTP.url(host: "lyssna.org", path: "/authorize", query: [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: Self.callback),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "scope", value: staff ? "profile submit vote notifications review moderate" : "profile submit notifications")
        ])
        pendingSignIn = state
        return LyssnaSignIn(url: url, verifier: verifier, state: state)
    }

    func finishSignIn(_ pending: LyssnaSignIn, response: String) async throws -> LyssnaProfile {
        guard pending.state == pendingSignIn else {
            throw LyricsServiceError.unavailable("Start a new Lyssna sign-in.")
        }
        guard exchangingCode == nil else {
            throw LyricsServiceError.unavailable("Lyssna sign-in is already in progress.")
        }
        let code = try Self.authorizationCode(from: response, matching: pending.state)
        let project = projectRevision
        let account = accountRevision
        exchangingCode = pending.state
        defer {
            if exchangingCode == pending.state { exchangingCode = nil }
        }

        let reply = try await api("/v1/auth/token", method: "POST", body: json([
            "grant_type": "authorization_code", "code": code,
            "code_verifier": pending.verifier, "redirect_uri": Self.callback, "client_id": config.clientID
        ]), account: account)
        guard project == projectRevision, account == accountRevision, pending.state == pendingSignIn else {
            throw LyricsServiceError.staleConfiguration
        }
        let tokens = try decodeTokens(reply)
        var next = try loadCredentials()
        next.tokens = tokens
        try saveCredentials(next)
        pendingSignIn = nil
        accountRevision += 1
        stopDelegation()
        refreshTask?.cancel()
        refreshTask = nil
        guard let account = try await profile() else { throw LyricsServiceError.signedOut }
        return account
    }

    func profile(account expectedRevision: Int? = nil) async throws -> LyssnaProfile? {
        if let expectedRevision, expectedRevision != accountRevision { throw LyricsServiceError.staleConfiguration }
        guard config.accountAvailable, try loadCredentials().tokens != nil else { return nil }
        let reply = try await accountRequest("/v1/me")
        if let expectedRevision, expectedRevision != accountRevision { throw LyricsServiceError.staleConfiguration }
        try requireSuccess(reply, fallback: "Couldn’t load your Lyssna profile.")
        let value = try reply.decode(ProfileReply.self)
        return LyssnaProfile(
            id: value.user.id, username: value.user.username, role: value.user.role,
            emailVerified: value.user.emailVerified ?? false, reputation: value.user.reputation,
            tier: value.tier?.name, tierLevel: value.tier?.level
        )
    }

    func activeDelegation() -> LyssnaDelegation? {
        guard let data = UserDefaults.standard.data(forKey: Self.delegationKey) else { return nil }
        guard let value = try? JSONDecoder().decode(LyssnaDelegation.self, from: data), value.expires > Date() else {
            stopDelegation()
            return nil
        }
        return value
    }

    func searchAccounts(_ text: String) async throws -> [LyssnaAccountMatch] {
        let query = String(text.stripped.prefix(80))
        guard !query.isEmpty else { return [] }
        let revision = accountRevision
        _ = try await requireAdministrator()
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let reply = try await accountRequest("/v1/users/act-as", query: [
            .init(name: "limit", value: "8"), .init(name: "q", value: query)
        ])
        try requireSuccess(reply, fallback: "Couldn’t search Lyssna accounts.")
        return Array(try reply.decode([LyssnaAccountMatch].self).filter { !$0.username.stripped.isEmpty }.prefix(8))
    }

    func startDelegation(to account: LyssnaAccountMatch) async throws -> LyssnaDelegation {
        let revision = accountRevision
        let administrator = try await requireAdministrator()
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let value = LyssnaDelegation(administrator: administrator, account: account, expires: Date().addingTimeInterval(14_400))
        UserDefaults.standard.set(try JSONEncoder().encode(value), forKey: Self.delegationKey)
        return value
    }

    func stopDelegation() {
        UserDefaults.standard.removeObject(forKey: Self.delegationKey)
    }

    private func requireAdministrator() async throws -> UUID {
        guard let profile = try await profile(), profile.isAdministrator, let id = profile.id else {
            throw LyricsServiceError.unavailable("Connect an administrator account to act as another user.")
        }
        return id
    }

    private func requireDelegation(_ delegation: LyssnaDelegation) async throws {
        let revision = accountRevision
        guard activeDelegation() == delegation, try await requireAdministrator() == delegation.administrator,
              activeDelegation() == delegation, revision == accountRevision else {
            throw LyricsServiceError.staleConfiguration
        }
    }

    func delegatedSubmissions(_ delegation: LyssnaDelegation) async throws -> [ReviewSubmission] {
        try await requireDelegation(delegation)
        let limit = URLQueryItem(name: "limit", value: "200")
        let reply = try await accountRequest("/v1/me/submissions", query: [limit, delegation.query])
        try requireSuccess(reply, fallback: "Couldn’t load delegated submissions.")
        var submissions = try reply.decode([ReviewSubmission].self)
        if submissions.contains(where: { $0.submitterID != delegation.account.id }) {
            let fallback = try await accountRequest("/v1/submissions", query: [
                limit, .init(name: "status", value: "all"), .init(name: "q", value: delegation.account.username)
            ])
            try requireSuccess(fallback, fallback: "Couldn’t load delegated submissions.")
            submissions = try fallback.decode([ReviewSubmission].self)
        }
        guard activeDelegation() == delegation else { throw LyricsServiceError.staleConfiguration }
        return submissions.filter { $0.submitterID == delegation.account.id }
    }

    func delegatedSubmission(_ id: UUID, as delegation: LyssnaDelegation) async throws -> (ReviewSubmission, [ReviewComment]) {
        try await requireDelegation(delegation)
        let path = "/v1/submissions/\(id.uuidString.lowercased())"
        let head = try await accountRequest(path, query: [delegation.query])
        try requireSuccess(head, fallback: "Couldn’t load delegated submission.")
        let submission = try head.decode(ReviewSubmission.self)
        guard submission.submitterID == delegation.account.id, activeDelegation() == delegation else {
            throw LyricsServiceError.staleConfiguration
        }
        let timeline = try await accountRequest(path + "/timeline", query: [delegation.query])
        try requireSuccess(timeline, fallback: "Couldn’t load review timeline.")
        guard activeDelegation() == delegation else { throw LyricsServiceError.staleConfiguration }
        return (submission, try timeline.decode(ReviewTimeline.self).comments)
    }

    func resubmitDelegated(_ submission: ReviewSubmission, ttml: String, as delegation: LyssnaDelegation) async throws -> ReviewSubmission {
        let revision = accountRevision
        try await requireDelegation(delegation)
        return try await updateSubmission(submission, ttml: ttml, submitter: delegation.account.id,
                                          account: revision, as: delegation)
    }

    func requestLyrics(for trackID: String) async throws -> Int {
        struct Result: Decodable { var requests: Int? }
        guard trackID.isSpotifyTrackID else { throw LyricsServiceError.unavailable("Choose a Spotify track to request lyrics.") }
        let path = "/v1/tracks/spotify/\(trackID)/request"
        let body = try json([String: String]())
        let reply: LyricsHTTP.Reply
        if (try? loadCredentials().tokens) != nil {
            reply = try await accountRequest(path, method: "POST", body: body)
        } else {
            reply = try await api(path, method: "POST", body: body)
        }
        switch Self.problem(reply)?.error {
        case "has_lyrics": throw LyricsServiceError.unavailable("This song already has lyrics on Lyssna.")
        case "instrumental": throw LyricsServiceError.unavailable("Lyssna has this song marked instrumental.")
        default: try requireSuccess(reply, fallback: "Couldn’t request lyrics.")
        }
        guard let requests = try reply.decode(Result.self).requests, requests >= 0 else {
            throw LyricsServiceError.unavailable("Lyssna returned an invalid request count.")
        }
        return requests
    }

    func notifications(before: UUID?, for expectedAccount: Int?, as delegation: LyssnaDelegation? = nil) async throws -> LyssnaNotificationPage {
        let revision = accountRevision
        if let expectedAccount, expectedAccount != revision { throw LyricsServiceError.staleConfiguration }
        let limit = before == nil ? 200 : 50
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before {
            query.append(.init(name: "before", value: before.uuidString.lowercased()))
            query.append(.init(name: "unread", value: "true"))
        }
        if let delegation {
            try await requireDelegation(delegation)
            guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
            query.append(delegation.query)
        }
        let reply = try await accountRequest("/v1/me/notifications", query: query)
        try requireSuccess(reply, fallback: "Couldn’t load Lyssna notifications.")
        let entries = try reply.decode([LyssnaNotification].self)
        let unread = reply.response.value(forHTTPHeaderField: "Lyssna-Unread").flatMap(Int.init)
            .flatMap { $0 >= 0 ? $0 : nil }
        if let delegation {
            guard activeDelegation() == delegation else { throw LyricsServiceError.staleConfiguration }
            guard unread != nil else {
                throw LyricsServiceError.unavailable("This Lyssna server doesn’t report delegated notifications.")
            }
        }
        let cursor = entries.count == limit && entries.last?.id != before ? entries.last?.id : nil
        return LyssnaNotificationPage(entries: entries, unread: unread, nextUnreadPage: cursor, accountRevision: revision)
    }

    func markNotificationsRead(_ ids: [UUID], for expectedAccount: Int) async throws {
        guard !ids.isEmpty else { return }
        guard expectedAccount == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let body = try json(["ids": ids.map { $0.uuidString.lowercased() }])
        let reply = try await accountRequest("/v1/me/notifications/read", method: "POST", body: body)
        try requireSuccess(reply, fallback: "Couldn’t mark Lyssna notifications as read.")
    }

    func markApprovalNotificationsRead(for account: Int) async throws {
        var page = try await notifications(before: nil, for: account)
        var approvals = Set<UUID>()
        var seen = Set<UUID>()
        var remaining = page.unread
        while true {
            try Task.checkCancellation()
            let unread = page.entries.filter { !$0.read && seen.insert($0.id).inserted }
            approvals.formUnion(unread.filter { $0.feedbackSection == .approved }.map(\.id))
            remaining = remaining.map { max(0, $0 - unread.count) }
            guard remaining != 0, let cursor = page.nextUnreadPage else { break }
            if unread.isEmpty && seen.contains(cursor) { break }
            page = try await notifications(before: cursor, for: account)
        }
        var ids = Array(approvals)
        while !ids.isEmpty {
            try Task.checkCancellation()
            let batch = Array(ids.suffix(50))
            try await markNotificationsRead(batch, for: account)
            ids.removeLast(batch.count)
        }
    }

    func unreadNotificationCount(account expectedAccount: Int? = nil) async throws -> Int {
        if let expectedAccount, expectedAccount != accountRevision { throw LyricsServiceError.staleConfiguration }
        let reply = try await accountRequest("/v1/me/notifications", query: [.init(name: "limit", value: "1")])
        try requireSuccess(reply, fallback: "Couldn’t load Lyssna notifications.")
        if let value = reply.response.value(forHTTPHeaderField: "Lyssna-Unread").flatMap(Int.init), value >= 0 { return value }
        return try reply.decode([LyssnaNotification].self).filter { !$0.read }.count
    }

    func shouldShowSpicyPull(for id: UUID, account revision: Int, from notifications: [LyssnaNotification] = []) async throws -> Bool {
        struct Contribution: Decodable {
            struct Pull: Decodable {
                let id: UUID?
                let author: UUID?
                enum CodingKeys: String, CodingKey {
                    case id = "pull_id", author = "author_id"
                }
            }

            let pull: Pull?
        }

        guard revision == accountRevision, activeDelegation() == nil, !SpicyPullNotice.wasDismissed(for: id) else { return false }
        if notifications.contains(where: \.isSpicyPull) {
            spicyPullStatus = (revision, true)
            return true
        }
        if let status = spicyPullStatus, status.revision == revision { return status.affected }

        let limit = 200
        var offset = 0
        while revision == accountRevision, activeDelegation() == nil, !SpicyPullNotice.wasDismissed(for: id) {
            try Task.checkCancellation()
            let reply = try await accountRequest("/v1/users/\(id.uuidString.lowercased())/contributions", query: [
                .init(name: "limit", value: String(limit)), .init(name: "offset", value: String(offset))
            ])
            try Task.checkCancellation()
            guard revision == accountRevision, activeDelegation() == nil, !SpicyPullNotice.wasDismissed(for: id) else { return false }
            try requireSuccess(reply, fallback: "Couldn’t check contributions.")
            let page = try reply.decode([Contribution].self)
            if page.contains(where: { $0.pull?.id == SpicyPullNotice.id && $0.pull?.author == id }) {
                spicyPullStatus = (revision, true)
                return true
            }
            if let status = spicyPullStatus, status.revision == revision { return status.affected }
            if page.count < limit {
                spicyPullStatus = (revision, false)
                return false
            }
            offset += limit
        }
        return false
    }

    func reviewIdentity() async throws -> (LyssnaProfile, Int) {
        let revision = accountRevision
        guard let profile = try await profile(account: revision) else { throw LyricsServiceError.signedOut }
        return (profile, revision)
    }

    func winterClassification(for song: Song) async throws -> WinterClassificationTarget {
        struct Track: Decodable {
            struct Match: Decodable { let id: UUID }
            let song: Match?
            let isrcs: [String]?
        }
        struct Tracks: Decodable { let tracks: [Track] }
        struct Status: Decodable {
            struct Gimmicks: Decodable {
                struct Decision: Decodable { let fits: Bool; let decided: Bool }
                let winter: Decision?
            }
            let gimmicks: Gimmicks?
        }

        let (profile, revision) = try await reviewIdentity()
        guard profile.isAdministrator, activeDelegation() == nil else {
            throw LyricsServiceError.unavailable("Connect directly as a Lyssna administrator to mark Winter songs.")
        }
        let match: Track?
        if let id = song.spotifyID {
            match = try await lookup("/v1/tracks/spotify/\(id)")?.decode(Track.self)
        } else if let code = song.recordingCode {
            match = try await lookup("/v1/tracks/resolve", query: [
                .init(name: "q", value: code), .init(name: "local", value: "true")
            ])?.decode(Tracks.self).tracks.first
        } else {
            throw LyricsServiceError.unavailable("Match this local file to its ISRC first.")
        }
        let recording: WinterClassificationTarget.Recording
        let current: WinterClassification?
        if let id = match?.song?.id {
            recording = .song(id)
            guard let reply = try await lookup("/v1/songs/\(id.uuidString.lowercased())") else {
                throw LyricsServiceError.unavailable("Couldn’t load this song’s Winter status.")
            }
            let decision = try reply.decode(Status.self).gimmicks?.winter
            current = decision.map { !$0.decided ? .automatic : ($0.fits ? .winter : .excluded) }
        } else if let code = song.recordingCode ?? match?.isrcs?.compactMap(\.normalizedISRC).first {
            recording = .isrc(code)
            current = nil
        } else {
            throw LyricsServiceError.unavailable("Lyssna couldn’t find a song or ISRC for this recording.")
        }
        try Task.checkCancellation()
        guard revision == accountRevision, activeDelegation() == nil else { throw LyricsServiceError.staleConfiguration }
        return WinterClassificationTarget(recording: recording, account: revision, current: current)
    }

    func setWinterClassification(_ choice: WinterClassification, target: WinterClassificationTarget) async throws {
        struct Body: Encodable {
            let fits: Bool?
            let recording: WinterClassificationTarget.Recording
            enum CodingKeys: String, CodingKey { case fits, songs, isrcs }

            func encode(to encoder: any Encoder) throws {
                var body = encoder.container(keyedBy: CodingKeys.self)
                try body.encode(fits, forKey: .fits)
                switch recording {
                case .song(let id): try body.encode([id.uuidString.lowercased()], forKey: .songs)
                case .isrc(let code): try body.encode([code], forKey: .isrcs)
                }
            }
        }
        let (profile, revision) = try await reviewIdentity()
        guard revision == target.account, activeDelegation() == nil else { throw LyricsServiceError.staleConfiguration }
        guard profile.isAdministrator else { throw LyricsServiceError.unavailable("Administrator access is required.") }
        let body = try json(Body(fits: choice.fits, recording: target.recording))
        let reply = try await accountRequest("/v1/gimmicks/winter", method: "PUT", body: body)
        try requireSuccess(reply, fallback: "Couldn’t save the Winter status.")
    }

    func submissions(in lane: SubmissionLane, offset: Int = 0, historyLimit: Int = 50,
                     account expectedAccount: Int? = nil) async throws -> [ReviewSubmission] {
        if let expectedAccount, expectedAccount != accountRevision { throw LyricsServiceError.staleConfiguration }
        let limit = lane == .history ? min(200, max(1, historyLimit)) : (lane == .mine ? 200 : 50)
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        let path: String
        switch lane {
        case .mine:
            path = "/v1/me/submissions"
        case .priority, .backlog:
            path = "/v1/queue"
            query.append(.init(name: "lane", value: lane.rawValue))
        case .history:
            path = "/v1/submissions"
            query.append(.init(name: "status", value: "all"))
            query.append(.init(name: "offset", value: String(min(100_000, max(0, offset)))))
        }
        let reply = try await accountRequest(path, query: query)
        try requireSuccess(reply, fallback: "Couldn’t load submissions.")
        return try reply.decode([ReviewSubmission].self)
    }

    func submissionDetails(_ item: ReviewSubmission) async throws -> (ReviewSubmission, [ReviewComment], [ReviewTimeline.Event], Int) {
        let revision = accountRevision
        let reply = try await accountRequest(item.path)
        try requireSuccess(reply, fallback: "Couldn’t load submission.")
        let submission = try reply.decode(ReviewSubmission.self)
        if let reply = try? await accountRequest(item.path + "/timeline"), reply.succeeded,
           let timeline = try? reply.decode(ReviewTimeline.self) {
            guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
            return (submission, timeline.comments, timeline.decisions, revision)
        }
        try Task.checkCancellation()
        let comments = try await accountRequest(item.path + "/comments")
        try requireSuccess(comments, fallback: "Couldn’t load comments.")
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        return (submission, try comments.decode([ReviewComment].self), [], revision)
    }

    func submission(id: UUID, account: Int? = nil) async throws -> ReviewSubmission {
        guard account == nil || account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let reply = try await accountRequest("/v1/submissions/\(id.uuidString.lowercased())")
        guard account == nil || account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        try requireSuccess(reply, fallback: "Couldn’t load submission.")
        return try reply.decode(ReviewSubmission.self)
    }

    func publicReviewer(_ id: UUID) async -> ReviewProfile? {
        guard let reply = try? await lookup("/v1/users/\(id.uuidString.lowercased())"),
              let profile = try? reply.decode(ReviewProfile.self), !profile.username.stripped.isEmpty else { return nil }
        return profile
    }

    private struct ReviewTrackKey: Hashable {
        let account: Int
        let song: UUID?
        let proposed: String?
    }

    private var reviewTracks = [ReviewTrackKey: (metadata: ReviewTrackMetadata, expires: Date)]()

    func reviewTrackMetadata(for submission: ReviewSubmission) async -> ReviewTrackMetadata? {
        let account = accountRevision
        let proposed = submission.proposedLinks?.lazy.filter { $0.platform == "spotify" }
            .compactMap { $0.externalID.spotifyTrackURI }.first
        let key = ReviewTrackKey(account: account, song: submission.songID, proposed: proposed)
        guard key.song != nil || key.proposed != nil else { return nil }
        if let cached = reviewTracks[key], cached.expires > Date() { return cached.metadata }

        struct Catalog: Decodable {
            struct Artist: Decodable { let name: String? }
            struct Album: Decodable {
                struct Image: Decodable { let url: String? }
                let images: [Image]?
            }
            let artists: [Artist]?
            let album: Album?
        }
        struct SongInfo: Decodable {
            let artists: [String]?
            let cover_url: String?
            let links: [SubmissionLink]?
        }
        var song: SongInfo?
        if let id = key.song, let reply = try? await accountRequest("/v1/songs/\(id.uuidString.lowercased())"), reply.succeeded {
            song = try? reply.decode(SongInfo.self)
        }
        guard account == accountRevision, !Task.isCancelled else { return nil }
        let currentURI = song?.links?.lazy.filter { $0.platform == "spotify" }.compactMap { $0.externalID.spotifyTrackURI }.first
        let uri = proposed ?? currentURI
        var names = song?.artists ?? []
        var cover = ReviewTrackMetadata.imageURL(song?.cover_url)
        if let uri, (names.isEmpty || cover == nil || proposed != nil && proposed != currentURI),
           let reply = try? await lookup("/v1/tracks/spotify/\(uri.suffix(22))"), let track = try? reply.decode(Catalog.self) {
            let artists = track.artists?.compactMap(\.name) ?? []
            if !artists.isEmpty { names = artists }
            if let art = track.album?.images?.reversed().compactMap({ ReviewTrackMetadata.imageURL($0.url) }).first { cover = art }
        }
        guard account == accountRevision, !Task.isCancelled else { return nil }
        let artists = names.prefix(20).map(\.stripped).filter { !$0.isEmpty }.joined(separator: ", ")
        let result = ReviewTrackMetadata(artists: artists.isEmpty ? nil : artists, cover: cover)
        if reviewTracks.count >= 128, let oldest = reviewTracks.min(by: { $0.value.expires < $1.value.expires })?.key {
            reviewTracks.removeValue(forKey: oldest)
        }
        reviewTracks[key] = (result, Date().addingTimeInterval(result.cover == nil ? 45 : 300))
        return result
    }

    func reviewTrackURI(for submission: ReviewSubmission, account: Int) async throws -> String? {
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        func uri(_ links: [SubmissionLink]?) -> String? {
            links?.lazy.filter { $0.platform == "spotify" }.compactMap { $0.externalID.spotifyTrackURI }.first
        }
        if let proposed = uri(submission.proposedLinks) { return proposed }
        guard let id = submission.songID else { return nil }
        struct Links: Decodable { let links: [SubmissionLink]? }
        let reply = try await accountRequest("/v1/songs/\(id.uuidString.lowercased())")
        if reply.status == 404 { return nil }
        try requireSuccess(reply, fallback: "Couldn’t check the Spotify track for this submission.")
        return try uri(reply.decode(Links.self).links)
    }

    func comment(on submission: ReviewSubmission, body: String, reviewing: Bool, account: Int) async throws -> ReviewComment {
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let text = body.stripped
        guard !text.isEmpty, text.utf8.count <= 8_000 else {
            throw LyricsServiceError.unavailable("Enter a comment under 8 KB.")
        }
        let reply = try await accountRequest(submission.path + "/comments", method: "POST",
                                             body: json([reviewing ? "body" : "reply": text]))
        try requireSuccess(reply, fallback: "Couldn’t send comment.")
        return try reply.decode(ReviewComment.self)
    }

    func reviewLock(for submission: ReviewSubmission, takeover: Bool, account: Int) async throws -> SubmissionLock {
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let reply = try await accountRequest(submission.path + "/review-lock", method: "POST", body: json(["takeover": takeover]))
        try requireSuccess(reply, fallback: "Couldn’t acquire review lock.")
        return try reply.decode(SubmissionLock.self)
    }

    func releaseReviewLock(for submission: ReviewSubmission, account: Int) async {
        guard account == accountRevision else { return }
        _ = try? await accountRequest(submission.path + "/review-lock", method: "DELETE")
    }

    func watchReviewLocks(for submissionID: UUID? = nil, account expectedAccount: Int? = nil,
                          receive: @escaping @MainActor @Sendable (ReviewLockEvent) async -> Void) async {
        let account = expectedAccount ?? accountRevision
        let project = projectRevision
        let path = submissionID.map { "/v1/submissions/\($0.uuidString.lowercased())/review-lock/events" } ?? "/v1/queue/events"
        let url = LyricsHTTP.url(host: Self.apiHost, path: path)
        var delay: TimeInterval = 3
        while !Task.isCancelled, account == accountRevision, project == projectRevision {
            var wait = delay
            delay = min(60, delay * 2)
            do {
                try requireProject()
                var install = try await installationID()
                var token = try await accessToken()
                for attempt in 0...1 {
                    try checkRevision(project: project, account: account)
                    try Task.checkCancellation()
                    let reply = try await http.events(url, headers: [
                        "Lyssna-Key": config.projectKey, "Lyssna-Install": install, "Authorization": "Bearer \(token)"
                    ]) { [weak self] name, data in
                        guard let self else { throw CancellationError() }
                        try await self.checkRevision(project: project, account: account)
                        if let event = ReviewLockEvent.decode(name: name, payload: data) { await receive(event) }
                    }
                    try checkRevision(project: project, account: account)
                    if reply.status == 401, attempt == 0 {
                        switch Self.problem(reply)?.error {
                        case "unauthorized":
                            token = try await accessToken(rejected: token)
                            continue
                        case "install_required":
                            if registeredInstallation == install { registeredInstallation = nil }
                            install = try await installationID()
                            continue
                        default: break
                        }
                    }
                    if reply.succeeded { wait = 3; delay = 3 }
                    if [401, 403, 404].contains(reply.status) { wait = 60 }
                    if [429, 503].contains(reply.status) {
                        wait = max(wait, reply.retryDate().timeIntervalSinceNow)
                    }
                    break
                }
            } catch LyricsServiceError.staleConfiguration { return }
            catch LyricsServiceError.signedOut { return }
            catch { if Task.isCancelled { return } }
            do { try await Task.sleep(for: .seconds(wait)) }
            catch { return }
        }
    }

    func decide(_ decision: SubmissionDecision, for submission: ReviewSubmission, grade: Int,
                reason: SubmissionRejection, note: String, account: Int) async throws -> ReviewSubmission {
        struct Decision: Encodable {
            var grade: Int?
            var reason: SubmissionRejection.RawValue?
            var note: String?
        }
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let text = note.stripped
        let input = Decision(grade: decision == .approve ? grade : nil, reason: decision == .reject ? reason.rawValue : nil,
                             note: text.isEmpty ? nil : text)
        let reply = try await accountRequest(submission.path + "/" + decision.rawValue, method: "POST", body: json(input))
        try requireSuccess(reply, fallback: "Couldn’t save review decision.")
        return try reply.decode(ReviewSubmission.self)
    }

    func revisionTTML(_ revision: UUID, account: Int) async throws -> Data {
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let reply = try await accountRequest("/v1/revisions/\(revision.uuidString.lowercased())/ttml")
        try requireSuccess(reply, fallback: "Couldn’t open revision.")
        return reply.data
    }

    func submitReviewCorrection(_ original: ReviewSubmission, ttml: String,
                                reviewer: String, account: Int) async throws -> ReviewSubmission {
        struct PublishedSong: Decodable {
            var currentRevisionID: UUID?
            enum CodingKeys: String, CodingKey { case currentRevisionID = "current_revision_id" }
        }
        struct Correction: Encodable {
            let song_id: UUID
            let ttml: String
        }
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        guard original.status == "approved", let songID = original.songID, let head = original.headRevision else {
            throw LyricsServiceError.unavailable("This approval has no published lyric revision to correct.")
        }
        guard ttml.utf8.count <= LyricFiles.byteLimit else { throw LyricFileError.tooLarge }
        let published = try await accountRequest("/v1/songs/\(songID.uuidString.lowercased())")
        try requireSuccess(published, fallback: "Couldn’t check the published lyrics.")
        guard try published.decode(PublishedSong.self).currentRevisionID == head else {
            throw LyricsServiceError.unavailable("The published lyrics changed. Review the current version before submitting an edit.")
        }
        guard let profile = try await profile(), profile.canReview, profile.username == reviewer,
              account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let reply: LyricsHTTP.Reply
        do {
            reply = try await accountRequest("/v1/submissions", method: "POST",
                                             body: json(Correction(song_id: songID, ttml: ttml)))
        } catch let error as URLError where [.timedOut, .networkConnectionLost, .cancelled].contains(error.code) {
            throw ReviewCorrectionError.uploadUncertain
        }
        if reply.status >= 500 {
            throw ReviewCorrectionError.uploadUncertain
        }
        try requireSuccess(reply, fallback: "Couldn’t submit the correction.")
        guard let result = try? reply.decode(ReviewSubmission.self) else { throw ReviewCorrectionError.uploadUncertain }
        return result
    }

    func resubmit(_ submission: ReviewSubmission, ttml: String, account: Int) async throws -> ReviewSubmission {
        guard let profile = try await profile(account: account), let submitter = profile.id, activeDelegation() == nil else {
            throw LyricsServiceError.unavailable("Sign in as the submitter to resubmit these lyrics.")
        }
        return try await updateSubmission(submission, ttml: ttml, submitter: submitter, account: account)
    }

    private func updateSubmission(_ submission: ReviewSubmission, ttml: String, submitter: UUID, account: Int,
                                  as delegation: LyssnaDelegation? = nil, requireRequestedChanges: Bool = false) async throws -> ReviewSubmission {
        guard ttml.utf8.count <= LyricFiles.byteLimit else { throw LyricFileError.tooLarge }
        guard account == accountRevision, activeDelegation() == delegation else { throw LyricsServiceError.staleConfiguration }
        let current = try await accountRequest(submission.path, delegation: delegation)
        try requireSuccess(current, fallback: "Couldn’t check current revision.")
        let head = try current.decode(ReviewSubmission.self)
        guard account == accountRevision, activeDelegation() == delegation, head.submitterID == submitter,
              head.headRevision == submission.headRevision, head.canResubmit,
              !requireRequestedChanges || head.status == "changes_requested" else {
            throw LyricsServiceError.unavailable("This submission changed. Reopen it from Sync Feedback before resubmitting.")
        }
        let reply: LyricsHTTP.Reply
        do {
            reply = try await accountRequest(submission.path + "/ttml", method: "POST", body: json(["ttml": ttml]),
                                             delegation: delegation)
        } catch let error as URLError where [.timedOut, .networkConnectionLost, .cancelled].contains(error.code) {
            throw LyricsServiceError.unavailable("Resubmission status is unknown. Refresh Sync feedback before trying again.")
        }
        if reply.status >= 500 {
            throw LyricsServiceError.unavailable("Resubmission status is unknown. Refresh Sync feedback before trying again.")
        }
        try requireSuccess(reply, fallback: "Couldn’t resubmit lyrics.")
        guard let result = try? reply.decode(ReviewSubmission.self), result.id == submission.id,
              result.submitterID == submitter || (result.submitterID == nil && delegation == nil) else {
            throw LyricsServiceError.unavailable("Resubmission status is unknown. Refresh Sync feedback before trying again.")
        }
        return result
    }

    private func submissionNeedingChanges(for links: [SubmissionLink], submitter: UUID, account: Int,
                                          as delegation: LyssnaDelegation?) async throws -> ReviewSubmission? {
        struct SongLinks: Decodable { var links: [SubmissionLink]? }
        guard account == accountRevision, activeDelegation() == delegation else { throw LyricsServiceError.staleConfiguration }
        let submissions: [ReviewSubmission]
        if let delegation { submissions = try await delegatedSubmissions(delegation) }
        else { submissions = try await self.submissions(in: .mine) }
        let recording = Set(links)
        var knownLinks = [UUID: [SubmissionLink]]()
        var match: ReviewSubmission?
        for candidate in submissions where candidate.submitterID == submitter &&
            candidate.status == "changes_requested" && candidate.canResubmit {
            guard account == accountRevision, activeDelegation() == delegation else { throw LyricsServiceError.staleConfiguration }
            if recording.isDisjoint(with: candidate.proposedLinks ?? []) {
                guard let songID = candidate.songID else { continue }
                if knownLinks[songID] == nil {
                    let song = try await accountRequest("/v1/songs/\(songID.uuidString.lowercased())")
                    if song.status == 404 { knownLinks[songID] = [] }
                    else {
                        try requireSuccess(song, fallback: "Couldn’t match this song to a submission. Open it from Sync Feedback to resubmit.")
                        knownLinks[songID] = try song.decode(SongLinks.self).links ?? []
                    }
                }
                guard !recording.isDisjoint(with: knownLinks[songID] ?? []) else { continue }
            }
            if let match, match.id != candidate.id {
                throw LyricsServiceError.unavailable("Multiple submissions match this song. Open the right one from Sync Feedback.")
            }
            match = candidate
        }
        return match
    }

    func signOut() async throws {
        var previous = try loadCredentials()
        let tokens = previous.tokens
        previous.tokens = nil
        try saveCredentials(previous)
        accountRevision += 1
        stopDelegation()
        pendingSignIn = nil
        exchangingCode = nil
        refreshTask?.cancel()
        refreshTask = nil
        if let install = registeredInstallation, let token = tokens?.accessToken {
            _ = try? await send("/v1/auth/logout", method: "POST", body: json([String: String]()),
                                installation: install, accessToken: token)
        }
    }

    func submit(_ document: LyricDocument, for song: Song, coverPNG: Data? = nil,
                as delegation: LyssnaDelegation? = nil,
                confirmFirstUpload: (@MainActor @Sendable () async -> Bool)? = nil) async throws -> LyssnaSubmission {
        guard !submitting else {
            throw LyricsServiceError.unavailable("A lyric submission is already in progress.")
        }
        let spotifyID = song.spotifyID
        let original = document.appleOriginal.flatMap { entry in
            song.recordingCode == nil || song.recordingCode == entry.isrc ? entry : nil
        }
        let isrc = song.recordingCode ?? original?.isrc
        guard spotifyID != nil || isrc != nil else {
            throw LyricsServiceError.unavailable("Choose a Spotify track or match this song to an ISRC.")
        }
        guard !document.instrumental || isrc != nil else {
            throw LyricsServiceError.unavailable("This song needs an ISRC to submit it as instrumental.")
        }
        guard document.usable else { throw LyricsServiceError.unavailable("Add lyrics before submitting.") }
        let ttml = document.instrumental ? nil : LyricFiles.ttml(document, song: song, preferDocumentMetadata: true)
        if let ttml, ttml.utf8.count > 2_000_000 {
            throw LyricsServiceError.unavailable("Lyric files must be under 2 MB.")
        }

        submitting = true
        defer { submitting = false }
        let revision = accountRevision
        guard let profile = try await profile(account: revision) else { throw LyricsServiceError.signedOut }
        guard profile.emailVerified else {
            throw LyricsServiceError.unavailable("Confirm your email on Lyssna before submitting lyrics.")
        }
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        if let delegation {
            guard profile.isAdministrator, profile.id == delegation.administrator, activeDelegation() == delegation else {
                throw LyricsServiceError.staleConfiguration
            }
        }

        if ttml != nil, let confirmFirstUpload {
            let history = try await accountRequest("/v1/me/submissions", query: [.init(name: "limit", value: "1")])
            try requireSuccess(history, fallback: "Couldn’t check your Lyssna upload history.")
            if try history.decode([ReviewSubmission].self).isEmpty {
                guard await confirmFirstUpload() else { throw CancellationError() }
            }
            guard revision == accountRevision, activeDelegation() == delegation else {
                throw LyricsServiceError.staleConfiguration
            }
        }
        try Task.checkCancellation()

        var links = [SubmissionLink]()
        if let isrc { links.append(.init(platform: "isrc", externalID: isrc)) }
        if let spotifyID { links.append(.init(platform: "spotify", externalID: spotifyID)) }
        var input = SubmissionBody(
            ttml: ttml, instrumental: document.instrumental ? true : nil, links: links,
            title: song.title, artists: song.artist.stripped.isEmpty ? [] : [song.artist],
            album: song.album.stripped.isEmpty ? nil : song.album,
            extraISRCs: isrc.map { [$0] }, appleOriginal: original.map {
                .init(appleID: $0.appleID, sha256: $0.sha256)
            }
        )
        var reply = try await sendSubmission(input, account: revision, as: delegation)
        if input.appleOriginal != nil, !reply.succeeded, Self.problem(reply)?.error == "apple_not_word_synced" {
            input.appleOriginal = nil
            reply = try await sendSubmission(input, account: revision, as: delegation)
        }
        let result: SubmissionReply
        let conflict = Self.problem(reply)?.error
        if let ttml, let submitter = delegation?.account.id ?? profile.id,
           activeDelegation() == delegation, !reply.succeeded,
           ["pending_exists", "own_open_edit", "open_limit"].contains(conflict ?? ""),
           let matching = try await submissionNeedingChanges(for: links, submitter: submitter, account: revision, as: delegation) {
            let updated = try await updateSubmission(matching, ttml: ttml, submitter: submitter, account: revision,
                                                     as: delegation, requireRequestedChanges: true)
            result = SubmissionReply(status: updated.status, songTitle: updated.songTitle,
                                     songID: (updated.songID ?? matching.songID)?.uuidString, submitterID: updated.submitterID)
        } else {
            try requireSuccess(reply, fallback: "Couldn’t submit lyrics.")
            guard let decoded = try? reply.decode(SubmissionReply.self) else {
                throw LyricsServiceError.unavailable("Upload status is unknown. Check your submissions on Lyssna before trying again.")
            }
            result = decoded
        }
        guard ["approved", "pending"].contains(result.status) else {
            throw LyricsServiceError.unavailable("Upload status is unknown. Check your submissions on Lyssna before trying again.")
        }
        if let delegation, let submitter = result.submitterID, submitter != delegation.account.id {
            throw LyricsServiceError.unavailable("Lyssna reported a different submitter. Check the submission before sending again.")
        }
        let title = result.songTitle ?? song.title
        let approved = result.status == "approved"
        var message = approved
            ? "\(title) is live on Lyssna."
            : "\(title) is waiting for review on Lyssna."
        if let coverPNG {
            do {
                try Task.checkCancellation()
                guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
                guard song.uri.hasPrefix("spotify:local:"), coverPNG.count <= 2_000_000,
                      coverPNG.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                      let songID = result.songID.flatMap(UUID.init(uuidString:)) else {
                    throw LyricsServiceError.unavailable("The selected cover couldn’t be attached to this submission.")
                }
                let cover = try await accountRequest("/v1/songs/\(songID.uuidString.lowercased())/cover", method: "PUT",
                                                     body: coverPNG, contentType: "image/png", delegation: delegation)
                try requireSuccess(cover, fallback: "Couldn’t upload the embedded cover.")
            } catch {
                message += "\nCover upload wasn’t confirmed."
            }
        }
        return LyssnaSubmission(approved: approved, message: message)
    }

    private func sendSubmission(_ input: SubmissionBody, account: Int, as delegation: LyssnaDelegation?) async throws -> LyricsHTTP.Reply {
        guard account == accountRevision else { throw LyricsServiceError.staleConfiguration }
        let reply: LyricsHTTP.Reply
        do {
            reply = try await accountRequest("/v1/submissions", method: "POST", body: json(input), delegation: delegation)
        } catch let error as URLError where [.timedOut, .networkConnectionLost, .cancelled].contains(error.code) {
            throw LyricsServiceError.unavailable("Upload status is unknown. Check your submissions on Lyssna before trying again.")
        }
        guard reply.status < 500 else {
            throw LyricsServiceError.unavailable("Upload status is unknown. Check your submissions on Lyssna before trying again.")
        }
        return reply
    }

    func lookup(_ path: String, query: [URLQueryItem] = [], includingMiss: Bool = false) async throws -> LyricsHTTP.Reply? {
        guard config.lyricsAvailable else { return nil }
        let reply = try await api(path, query: query)
        if reply.status == 404 { return includingMiss ? reply : nil }
        try requireSuccess(reply, fallback: "Couldn’t load lyrics from Lyssna.")
        return reply
    }

    func songwriterCredits(for song: UUID) async -> [String] {
        let configuration = config
        guard configuration.lyricsAvailable else { return [] }
        if let cached = songWriterCredits[song], cached.expires > Date() { return cached.names }
        let path = "/v1/songs/\(song.uuidString.lowercased())"
        guard let reply = try? await lookup(path), let payload = try? reply.decode(SongCredits.self),
              config == configuration, !Task.isCancelled else { return [] }
        var seen = Set<String>()
        let names = (payload.credits ?? []).prefix(250).compactMap { credit -> String? in
            guard let role = credit.role?.stripped.lowercased(), ["writer", "composer", "lyricist"].contains(role),
                  let name = credit.name?.stripped, !name.isEmpty, seen.insert(name).inserted else { return nil }
            return name
        }
        if songWriterCredits[song] == nil, songWriterCredits.count >= 96,
           let oldest = songWriterCredits.min(by: { $0.value.expires < $1.value.expires })?.key {
            songWriterCredits.removeValue(forKey: oldest)
        }
        songWriterCredits[song] = (names, Date().addingTimeInterval(60))
        return names
    }

    private struct SongCredits: Decodable {
        struct Credit: Decodable {
            var role: String?
            var name: String?
        }

        var credits: [Credit]?
    }

    func creditsAppleSync(_ attribution: LyssnaAttribution) async -> Bool {
        guard let song = attribution.songID, let revision = attribution.revisionID,
              attribution.hasUncreditedTiming else { return false }
        if let known = appleSyncCredits[revision] { return known }
        let path = "/v1/songs/\(song.uuidString.lowercased())/revisions"
        guard let reply = try? await lookup(path),
              let revisions = try? reply.decode([CreditRevision].self) else { return false }
        var byID = [UUID: CreditRevision]()
        for entry in revisions.prefix(250) { byID[entry.id] = entry }
        guard byID[revision] != nil else { return false }

        var credited = false
        var next: UUID? = revision
        while let id = next, let entry = byID.removeValue(forKey: id) {
            if entry.source == "apple_music" {
                credited = entry.timing == "word"
                break
            }
            next = entry.parent
        }
        if appleSyncCredits.count >= 96, let first = appleSyncCredits.keys.first {
            appleSyncCredits.removeValue(forKey: first)
        }
        appleSyncCredits[revision] = credited
        return credited
    }

    private struct CreditRevision: Decodable {
        var id: UUID
        var parent: UUID?
        var source: String
        var timing: String?

        enum CodingKeys: String, CodingKey {
            case id, source
            case parent = "parent_id", timing = "timing_kind"
        }
    }

    private func accountRequest(
        _ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil,
        contentType: String? = nil, delegation: LyssnaDelegation? = nil
    ) async throws -> LyricsHTTP.Reply {
        let revision = accountRevision
        let query = query + (delegation.map { [$0.query] } ?? [])
        var token = try await accessToken()
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        var reply = try await api(path, query: query, method: method, body: body, contentType: contentType, accessToken: token,
                                  account: revision, delegation: delegation)
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        if reply.status == 401 && Self.problem(reply)?.error == "unauthorized" {
            token = try await accessToken(rejected: token)
            guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
            reply = try await api(path, query: query, method: method, body: body, contentType: contentType, accessToken: token,
                                  account: revision, delegation: delegation)
            guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        }
        return reply
    }

    private func accessToken(rejected: String? = nil) async throws -> String {
        guard let current = try loadCredentials().tokens else { throw LyricsServiceError.signedOut }
        if current.accessToken != rejected, current.accessExpiry > Date().addingTimeInterval(15) {
            return current.accessToken
        }
        if let refreshTask { return try await refreshTask.value.accessToken }
        let revision = accountRevision
        let task = Task { try await self.refresh(current, revision: revision) }
        refreshTask = task
        defer {
            if revision == accountRevision { refreshTask = nil }
        }
        return try await task.value.accessToken
    }

    private func refresh(_ current: Tokens, revision: Int) async throws -> Tokens {
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        if current.refreshExpiry <= Date() {
            var previous = try loadCredentials()
            previous.tokens = nil
            try saveCredentials(previous)
            throw LyricsServiceError.signedOut
        }
        let reply = try await api("/v1/auth/token", method: "POST", body: json([
            "grant_type": "refresh_token", "refresh_token": current.refreshToken, "client_id": config.clientID
        ]), account: revision)
        guard revision == accountRevision else { throw LyricsServiceError.staleConfiguration }
        var next = try loadCredentials()
        if [400, 401].contains(reply.status) {
            next.tokens = nil
            try saveCredentials(next)
            throw LyricsServiceError.signedOut
        }
        let tokens = try decodeTokens(reply)
        next.tokens = tokens
        try saveCredentials(next)
        return tokens
    }

    private func api(
        _ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil,
        contentType: String? = nil, accessToken: String? = nil, account: Int? = nil, delegation: LyssnaDelegation? = nil
    ) async throws -> LyricsHTTP.Reply {
        let revision = projectRevision
        let isApple = query.contains { $0.name == "source" && $0.value == "apple_music" }
        try requireProject(isApple: isApple)
        let installation = try await installationID()
        try checkRevision(project: revision, account: account)
        if let delegation, activeDelegation() != delegation { throw LyricsServiceError.staleConfiguration }
        let reply = try await send(path, query: query, method: method, body: body, contentType: contentType,
                                   installation: installation, accessToken: accessToken)
        try checkRevision(project: revision, account: account)
        guard Self.problem(reply)?.error == "install_required" else { return reply }

        if registeredInstallation == installation { registeredInstallation = nil }
        let replacement = try await installationID()
        try checkRevision(project: revision, account: account)
        if let delegation, activeDelegation() != delegation { throw LyricsServiceError.staleConfiguration }
        let retried = try await send(path, query: query, method: method, body: body, contentType: contentType,
                                     installation: replacement, accessToken: accessToken)
        try checkRevision(project: revision, account: account)
        return retried
    }

    private func checkRevision(project: Int, account: Int?) throws {
        guard project == projectRevision, account == nil || account == accountRevision else {
            throw LyricsServiceError.staleConfiguration
        }
    }

    private func installationID() async throws -> String {
        if let existing = registeredInstallation { return existing }
        if let installationTask { return try await installationTask.value }
        guard Date() >= registrationAllowedAt else { throw LyricsServiceError.rateLimited }
        registrationAllowedAt = Date().addingTimeInterval(30)
        let revision = projectRevision
        let task = Task { try await self.registerInstallation(revision: revision) }
        installationTask = task
        defer {
            if revision == projectRevision { installationTask = nil }
        }
        return try await task.value
    }

    private func registerInstallation(revision: Int) async throws -> String {
        try requireProject()
        guard revision == projectRevision else { throw LyricsServiceError.staleConfiguration }
        let challengeReply = try await send("/v1/installs/challenge", method: "POST", body: json([String: String]()))
        guard revision == projectRevision else { throw LyricsServiceError.staleConfiguration }
        try requireSuccess(challengeReply, fallback: "Couldn’t register this Lyssna installation.")
        let proof = try challengeReply.decode(InstallationChallenge.self)
        guard (1...1024).contains(proof.challenge.utf8.count), (0...28).contains(proof.difficulty),
              let expires = Self.parseDate(proof.expiresAt), expires > Date() else {
            throw LyricsServiceError.unavailable("Lyssna returned an invalid installation challenge.")
        }
        let work = Task.detached(priority: .utility) {
            try Self.solve(proof, before: min(expires, Date().addingTimeInterval(20)))
        }
        let counter = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        guard revision == projectRevision else { throw LyricsServiceError.staleConfiguration }
        try requireProject()
        let reply = try await send("/v1/installs", method: "POST", body: json([
            "challenge": proof.challenge, "counter": counter
        ]))
        guard revision == projectRevision else { throw LyricsServiceError.staleConfiguration }
        try requireSuccess(reply, fallback: "Couldn’t register this Lyssna installation.")
        let registration = try reply.decode(InstallationReply.self)
        guard Self.validHeaderValue(registration.install) else {
            throw LyricsServiceError.unavailable("Lyssna returned an invalid installation credential.")
        }
        registeredInstallation = registration.install
        registrationAllowedAt = .distantPast
        return registration.install
    }

    // Public project lookups keep their own installation state. Sideloaded
    // signing setups may require different Keychain entitlements for accounts.
    private var registeredInstallation: String? {
        get { UserDefaults.standard.string(forKey: installationDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: installationDefaultsKey) }
    }

    private var installationDefaultsKey: String {
        let digest = SHA256.hash(data: Data(config.projectKey.utf8))
        return "Lyssna.install.\(Self.base64URL(Data(digest)))"
    }

    private func requireProject(isApple: Bool = false) throws {
        guard config.lyricsAvailable else {
            throw LyricsServiceError.unavailable("Enter a Lyssna publishable project key first.")
        }
        guard !projectUnavailable else {
            throw LyricsServiceError.unavailable("Lyssna rejected this project key. Check its configuration.")
        }
        guard Date() >= retryAfter, !isApple || Date() >= appleRetryAfter else {
            throw LyricsServiceError.rateLimited
        }
    }

    private func send(
        _ path: String, query: [URLQueryItem] = [], method: String, body: Data?,
        contentType: String? = nil, installation: String? = nil, accessToken: String? = nil
    ) async throws -> LyricsHTTP.Reply {
        let project = projectRevision
        let isApple = query.contains { $0.name == "source" && $0.value == "apple_music" }
        try requireProject(isApple: isApple)
        var headers = ["Lyssna-Key": config.projectKey, "Accept": "application/json"]
        if let contentType { headers["Content-Type"] = contentType }
        if let installation { headers["Lyssna-Install"] = installation }
        if let accessToken { headers["Authorization"] = "Bearer \(accessToken)" }
        let url = LyricsHTTP.url(host: Self.apiHost, path: path, query: query)
        let reply = try await http.request(url, method: method, headers: headers, body: body)
        guard project == projectRevision else { throw LyricsServiceError.staleConfiguration }
        if reply.status == 429 || (reply.status == 503 && reply.response.value(forHTTPHeaderField: "Retry-After") != nil) {
            let until = reply.retryDate()
            if isApple { appleRetryAfter = max(appleRetryAfter, until) }
            else { retryAfter = max(retryAfter, until) }
        }
        if let problem = Self.problem(reply), ["invalid_key", "blocked", "app_suspended"].contains(problem.error ?? "") {
            projectUnavailable = true
        }
        return reply
    }

    private func loadCredentials() throws -> Credentials {
        if let credentials { return credentials }
        let fresh = try store.read().map { try JSONDecoder().decode(Credentials.self, from: $0) } ?? Credentials()
        credentials = fresh
        return fresh
    }

    private func saveCredentials(_ next: Credentials) throws {
        try store.write(try JSONEncoder().encode(next))
        credentials = next
    }

    private func decodeTokens(_ reply: LyricsHTTP.Reply) throws -> Tokens {
        try requireSuccess(reply, fallback: "Couldn’t connect to Lyssna. Start sign-in again.")
        let tokens = try reply.decode(Tokens.self)
        guard Self.validHeaderValue(tokens.accessToken), Self.validHeaderValue(tokens.refreshToken),
              tokens.accessExpiry > Date(), tokens.refreshExpiry > Date() else {
            throw LyricsServiceError.unavailable("Lyssna returned an incomplete sign-in.")
        }
        return tokens
    }

    private static func problem(_ reply: LyricsHTTP.Reply) -> Problem? {
        reply.succeeded ? nil : try? reply.decode(Problem.self)
    }

    private func requireSuccess(_ reply: LyricsHTTP.Reply, fallback: String) throws {
        guard !reply.succeeded else { return }
        if reply.status == 429 { throw LyricsServiceError.rateLimited }
        let messages = [
            "invalid_key": "Lyssna rejected this project key. Check its configuration.",
            "invalid_grant": "This Lyssna sign-in expired. Start again.",
            "install_required": "Lyssna couldn’t register this copy. Try again later.",
            "unauthorized": "Connect your Lyssna account to continue.",
            "insufficient_scope": "Connect your Lyssna account again before submitting lyrics.",
            "unverified": "Confirm your email on Lyssna before submitting lyrics.",
            "pending_exists": "This song already has lyrics waiting for review.",
            "own_open_edit": "You already have an open submission for this song.",
            "no_changes": "These lyrics match the current version on Lyssna.",
            "links_conflict": "These track IDs belong to different songs on Lyssna.",
            "open_limit": "You’ve reached your limit for open submissions on Lyssna.",
            "invalid_ttml": "Lyssna couldn’t read this TTML.",
            "apple_original_changed": "The original Apple Music sync on Lyssna has changed.",
            "invalid_apple_original": "Lyssna couldn’t verify this Apple Music sync.",
            "isrc_not_linked": "This Apple Music recording isn’t linked to the song on Lyssna."
        ]
        let problem = Self.problem(reply)
        let server = problem?.message?.stripped
        let message = messages[problem?.error ?? ""] ?? server.flatMap {
            $0.isEmpty || $0.count > 200 ? nil : $0
        } ?? fallback
        throw LyricsServiceError.unavailable(message)
    }

    private func json<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }

    private static func authorizationCode(from pasted: String, matching state: String) throws -> String {
        let input = pasted.stripped
        guard input.utf8.count <= 4_096 else {
            throw LyricsServiceError.unavailable("Paste the sign-in result from lyssna.org.")
        }
        let queryText = input.hasPrefix("?") ? String(input.dropFirst()) : input
        let urlText = input.contains("://") ? input : Self.callback + "?" + queryText
        guard let components = URLComponents(string: urlText), components.scheme == "https",
              components.host == "lyssna.org", components.path == "/connect/code", components.fragment == nil,
              components.user == nil, components.password == nil, components.port == nil else {
            throw LyricsServiceError.unavailable("Paste the sign-in result from lyssna.org.")
        }
        let query = components.queryItems ?? []
        guard query.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw LyricsServiceError.unavailable("This result belongs to a different Lyssna sign-in.")
        }
        guard !query.contains(where: { $0.name == "error" }) else {
            throw LyricsServiceError.unavailable("Lyssna sign-in was cancelled.")
        }
        let codes = query.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value,
              code.range(of: #"^[A-Za-z0-9_-]{16,256}$"#, options: .regularExpression) != nil else {
            throw LyricsServiceError.unavailable("Paste the full sign-in result from Lyssna.")
        }
        return code
    }

    private static func validHeaderValue(_ value: String) -> Bool {
        (1...4096).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func parseDate(_ string: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: string) { return date }
        format.formatOptions = .withInternetDateTime
        return format.date(from: string)
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw LyricsServiceError.unavailable("Couldn’t start a secure Lyssna sign-in.")
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    // The service issues a short-lived SHA-256 challenge per installation.
    private static func solve(_ proof: InstallationChallenge, before deadline: Date) throws -> String {
        let prefix = Data((proof.challenge + ":").utf8)
        let whole = proof.difficulty / 8
        let remaining = proof.difficulty % 8
        var counter = 0
        while true {
            if counter.isMultiple(of: 1_024) {
                try Task.checkCancellation()
                guard Date() < deadline else {
                    throw LyricsServiceError.unavailable("Lyssna installation challenge expired. Try again later.")
                }
            }
            var input = prefix
            input.append(contentsOf: String(counter).utf8)
            let digest = SHA256.hash(data: input)
            if digest.prefix(whole).allSatisfy({ $0 == 0 }),
               remaining == 0 || digest.dropFirst(whole).first(where: { _ in true })
                .map({ $0.leadingZeroBitCount >= remaining }) == true {
                return String(counter)
            }
            counter += 1
        }
    }

    private struct Credentials: Codable {
        var tokens: Tokens?
    }

    private struct Tokens: Codable, Sendable {
        var accessToken: String
        var accessExpiresAt: String
        var refreshToken: String
        var refreshExpiresAt: String

        var accessExpiry: Date { LyssnaService.parseDate(accessExpiresAt) ?? .distantPast }
        var refreshExpiry: Date { LyssnaService.parseDate(refreshExpiresAt) ?? .distantPast }

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", accessExpiresAt = "access_expires_at"
            case refreshToken = "refresh_token", refreshExpiresAt = "refresh_expires_at"
        }
    }

    private struct InstallationChallenge: Decodable, Sendable {
        var challenge: String
        var difficulty: Int
        var expiresAt: String

        enum CodingKeys: String, CodingKey {
            case challenge, difficulty, expiresAt = "expires_at"
        }
    }

    private struct InstallationReply: Decodable { var install: String }
    private struct Problem: Decodable { var error: String?; var message: String? }

    private struct ProfileReply: Decodable {
        struct User: Decodable {
            var id: UUID?
            var username: String
            var role: String?
            var reputation: Int?
            var emailVerified: Bool?

            enum CodingKeys: String, CodingKey {
                case id, username, role, reputation, emailVerified = "email_verified"
            }
        }
        struct Tier: Decodable { var name: String?; var level: Int? }

        var user: User
        var tier: Tier?
    }

    private struct SubmissionBody: Encodable {
        struct Original: Encodable {
            var appleID: String
            var sha256: String

            enum CodingKeys: String, CodingKey { case appleID = "apple_id", sha256 }
        }

        var ttml: String?
        var instrumental: Bool?
        var links: [SubmissionLink]
        var title: String
        var artists: [String]
        var album: String?
        var extraISRCs: [String]?
        var appleOriginal: Original?

        enum CodingKeys: String, CodingKey {
            case ttml, instrumental, links, title, artists, album
            case extraISRCs = "extra_isrcs", appleOriginal = "apple_original"
        }
    }

    private struct SubmissionReply: Decodable {
        var status: String
        var songTitle: String?
        var songID: String?
        var submitterID: UUID?

        enum CodingKeys: String, CodingKey {
            case status, songTitle = "song_title", songID = "song_id", submitterID = "submitter_id"
        }
    }
}

private struct LyssnaCredentialStore {
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.lyssna.ios.account",
            kSecAttrAccount as String: Bundle.main.bundleIdentifier ?? "lyssna"
        ]
    }

    func read() throws -> Data? {
        var match = query
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else {
            throw LyricsServiceError.keychain(status)
        }
        return data
    }

    func write(_ value: Data?) throws {
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw LyricsServiceError.keychain(status)
            }
            return
        }
        let changes = [kSecValueData as String: value]
        let updated = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw LyricsServiceError.keychain(updated) }
        var attributes = query
        attributes[kSecValueData as String] = value
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(attributes as CFDictionary, nil)
        guard added == errSecSuccess else { throw LyricsServiceError.keychain(added) }
    }
}
