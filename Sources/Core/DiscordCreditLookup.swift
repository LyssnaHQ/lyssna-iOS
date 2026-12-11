import Foundation

actor DiscordCreditLookup {
    static let shared = DiscordCreditLookup()

    struct Identity: Sendable {
        let username: String
        let avatar: URL?
    }

    private struct Reply: Decodable {
        struct User: Decodable {
            let id: String
            let username: String
            let avatar: String?
        }
        let user: User
        let avatar_url: String?
    }

    private let http = LyricsHTTP()
    private var pending = [String: Task<Identity?, Never>]()
    private var cached = [String: (identity: Identity?, expires: Date)]()
    private var retryAt = Date.distantPast

    static func validID(_ value: String) -> Bool { value.wholeMatch(of: #/[0-9]{15,20}/#) != nil }

    func lookup(_ id: String) async -> Identity? {
        guard Self.validID(id) else { return nil }
        if let hit = cached[id], hit.expires > Date() { return hit.identity }
        if let existing = pending[id] { return await existing.value }
        guard retryAt <= Date() else { return nil }
        let task = Task { await fetch(id) }
        pending[id] = task
        let identity = await task.value
        pending[id] = nil
        if cached.count >= 512, let oldest = cached.min(by: { $0.value.expires < $1.value.expires })?.key {
            cached.removeValue(forKey: oldest)
        }
        cached[id] = (identity, Date().addingTimeInterval(identity == nil ? 30 : 300))
        return identity
    }

    private func fetch(_ id: String) async -> Identity? {
        let url = LyricsHTTP.url(host: "discord-lookup.lookupbotdc.workers.dev", path: "/search/\(id)")
        guard let response = try? await http.request(url, headers: ["Accept": "application/json"]) else { return nil }
        if response.status == 429 {
            retryAt = min(Date().addingTimeInterval(600), max(Date().addingTimeInterval(5), response.retryDate()))
        }
        guard response.succeeded, response.data.count <= 65_536, let payload = try? response.decode(Reply.self),
              payload.user.id == id else { return nil }
        let username = payload.user.username.stripped
        guard !username.isEmpty, username.count <= 64 else { return nil }
        let avatarHash = payload.user.avatar
        let avatar = CreditPortrait.url(payload.avatar_url) ?? avatarHash.flatMap { value in
            guard value.wholeMatch(of: #/(?:a_)?[a-fA-F0-9]{16,64}/#) != nil else { return nil as URL? }
            return LyricsHTTP.url(host: "cdn.discordapp.com", path: "/avatars/\(id)/\(value).webp",
                                  query: [.init(name: "size", value: "64")])
        }
        return Identity(username: username, avatar: avatar)
    }
}
