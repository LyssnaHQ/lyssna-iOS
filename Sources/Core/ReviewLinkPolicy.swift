import Foundation

struct ReviewLinkPolicy: Decodable, Sendable {
    struct Host: Decodable, Sendable {
        let domain: String
        let blockedPaths: [String]
        let blockedParams: [String]

        enum CodingKeys: String, CodingKey {
            case domain, blockedPaths = "blocked_paths", blockedParams = "blocked_params"
        }
    }

    let version: String
    let hosts: [Host]

    static func load() async -> Self? {
        let endpoint = LyricsHTTP.url(host: "api.lyssna.org", path: "/v1/link-policy")
        guard let reply = try? await LyricsHTTP().request(endpoint), reply.succeeded,
              let policy = try? reply.decode(Self.self), !policy.version.isEmpty else { return nil }
        return policy
    }

    func url(_ value: String) -> URL? {
        guard let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), components.user == nil, components.password == nil,
              var domain = components.host?.lowercased(), let url = components.url else { return nil }
        if domain.hasSuffix(".") { domain.removeLast() }
        let entries = hosts.filter { domain == $0.domain || domain.hasSuffix("." + $0.domain) }
        guard !entries.isEmpty else { return nil }
        var path = [Substring]()
        for part in components.path.lowercased().split(separator: "/") {
            if part == ".." { if !path.isEmpty { path.removeLast() } }
            else if part != "." { path.append(part) }
        }
        let normalized = "/" + path.joined(separator: "/")
        for entry in entries {
            if entry.blockedPaths.contains(where: { normalized == $0 || normalized.hasPrefix($0 + "/") }) { return nil }
            for query in components.queryItems ?? [] where entry.blockedParams.contains(query.name) {
                let target = query.value?.lowercased() ?? ""
                if ["https:", "http:", "//", "https%3a", "http%3a"].contains(where: target.hasPrefix) { return nil }
            }
        }
        return url
    }

    static func trimToken(_ token: Substring) -> Substring {
        var end = token.endIndex
        let trailing = ".,!?;:'’”"
        while end > token.startIndex {
            let last = token.index(before: end)
            let character = token[last]
            if trailing.contains(character) {
                end = last
            } else if let pair = [("(", ")"), ("[", "]"), ("{", "}")].first(where: { $0.1 == String(character) }),
                      token[..<end].filter({ String($0) == pair.1 }).count > token[..<end].filter({ String($0) == pair.0 }).count {
                end = last
            } else {
                break
            }
        }
        return token[..<end]
    }
}
