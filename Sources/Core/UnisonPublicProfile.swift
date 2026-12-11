import Foundation

struct UnisonPublicProfile: Decodable, Sendable {
    var keyId: String
    var displayName: String?
    var handle: String?
    var avatarUrl: String?
    var level: Int?
    var badgeCount: Int?
    var submissionCount: Int?
    var totalUpvotes: Int?
    var rank: Int?
    var ranked: Bool?
    var tier: String?
    var community: Bool?
    var xp: Int?
    var xpFloor: Int?
    var xpForNext: Int?
    var featured: [Badge]?

    struct Badge: Decodable, Sendable {
        var key: String
        var name: String
    }

    struct Submission: Decodable, Sendable {
        var id: Int
        var videoId: String
        var song: String
        var artist: String?
        var album: String?
        var duration: Double?
        var hidden: Bool?
        var syncType: String?

        var artwork: URL {
            LyricsHTTP.url(host: UnisonPublicProfile.host, path: "/artwork/image", query: [.init(name: "v", value: videoId)])
        }

        var timing: String? {
            switch syncType {
            case "richsync": return "Word sync"
            case "linesync": return "Line sync"
            case "plain": return "Plain lyrics"
            default: return nil
            }
        }
    }

    private struct Envelope<T: Decodable>: Decodable {
        var success: Bool?
        var data: T?
    }

    private struct Submissions: Decodable {
        var submissions: [Submission]
    }

    static let host = "unison.betterlyrics.org"

    static func identity(from url: URL) -> String? {
        guard url.scheme == "https", url.host == host, url.pathComponents.count == 3,
              url.pathComponents[1] == "curator", url.lastPathComponent.wholeMatch(of: #/[A-Fa-f0-9]{64}/#) != nil else {
            return nil
        }
        return url.lastPathComponent
    }

    static func read(_ identity: String) async throws -> Self? {
        let reply = try await LyricsHTTP().request(LyricsHTTP.url(host: host, path: "/leaderboard/users/\(identity)"))
        guard reply.succeeded else { return nil }
        let result = try reply.decode(Envelope<Self>.self)
        guard result.success == true, result.data?.keyId == identity else { return nil }
        return result.data
    }

    static func recentSubmissions(_ identity: String) async throws -> [Submission] {
        let url = LyricsHTTP.url(host: host, path: "/users/\(identity)/submissions", query: [.init(name: "limit", value: "4")])
        let reply = try await LyricsHTTP().request(url)
        guard reply.succeeded else { return [] }
        let result = try reply.decode(Envelope<Submissions>.self)
        guard result.success == true else { return [] }
        return Array((result.data?.submissions ?? []).filter {
            $0.hidden != true && $0.id >= 0 && !$0.song.stripped.isEmpty && $0.videoId.wholeMatch(of: #/[A-Za-z0-9_-]{11}/#) != nil
        }.prefix(4))
    }

    static func recordingCode(for submission: Submission) async -> String? {
        struct Details: Decodable { let videoId: String?; let isrc: String? }
        let url = LyricsHTTP.url(host: host, path: "/lyrics/\(submission.id)")
        guard let reply = try? await LyricsHTTP().request(url), reply.succeeded,
              let envelope = try? reply.decode(Envelope<Details>.self), envelope.success == true,
              envelope.data?.videoId == submission.videoId else { return nil }
        return envelope.data?.isrc?.normalizedISRC
    }

    var profileURL: URL {
        if let handle, handle.wholeMatch(of: #/[A-Za-z0-9_]{3,20}/#) != nil {
            return LyricsHTTP.url(host: Self.host, path: "/u/\(handle)")
        }
        return LyricsHTTP.url(host: Self.host, path: "/curator/\(keyId)")
    }

    var progress: Double? {
        guard community != true, let xp, let xpFloor, let xpForNext,
              xpFloor >= 0, xpForNext > xpFloor, xp >= xpFloor, xp < xpForNext else { return nil }
        return Double(xp - xpFloor) / Double(xpForNext - xpFloor)
    }
}
