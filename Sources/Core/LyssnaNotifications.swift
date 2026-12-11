import Foundation

struct LyssnaNotification: Decodable, Identifiable, Sendable {
    struct Payload: Decodable, Sendable {
        var song: String?
        var name: String?
        var songID: UUID?
        var submissionID: UUID?
        var pullID: UUID?
        var resubmitted: Bool?

        enum CodingKeys: String, CodingKey {
            case song, name, resubmitted
            case songID = "song_id"
            case submissionID = "submission_id"
            case pullID = "pull_id"
        }
    }

    var id: UUID
    var kind: String
    var payload: Payload?
    var read: Bool
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, kind, payload, read
        case createdAt = "created_at"
    }

    var title: String {
        if kind == "tier.changed" { return summary }
        return [payload?.song, payload?.name].compactMap { $0?.stripped }.first { !$0.isEmpty } ?? summary
    }

    var summary: String {
        switch kind {
        case "submission.approved": return "Sync approved"
        case "submission.rejected": return "Sync rejected"
        case "submission.changes_requested": return "Changes requested"
        case "submission.edited": return payload?.resubmitted == true ? "Resubmitted for review" : "Updated by a reviewer"
        case "submission.comment": return "Reviewer comment"
        case "submission.reply": return "Submission reply"
        case "submission.reverted": return "Sync reverted"
        case "submission.replaced": return "Sync replaced"
        case "link_proposal.approved": return "Link proposal approved"
        case "link_proposal.rejected": return "Link proposal rejected"
        case "submission.pending", "submission.created": return "Sync awaiting review"
        case "tier.changed": return "Tier changed"
        case "lyrics.pulled": return "Sync removed"
        default: return "Lyssna activity"
        }
    }

    var subtitle: String? {
        if kind == "tier.changed", let name = payload?.name { return "New tier: \(name)" }
        return title == summary ? nil : summary
    }

    var isReviewerNotification: Bool {
        kind == "submission.reply" || (kind == "submission.edited" && payload?.resubmitted == true)
    }

    enum FeedbackSection: String, CaseIterable, Identifiable {
        case toReview = "To review"
        case changes = "Changes requested"
        case other = "Other activity"
        case approved = "Approved"

        var id: Self { self }
    }

    var feedbackSection: FeedbackSection {
        guard payload?.submissionID != nil else { return .other }
        if isReviewerNotification { return .toReview }
        if kind == "submission.changes_requested" { return .changes }
        if kind == "submission.approved" { return .approved }
        return .other
    }

    var date: Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(createdAt))
            ?? (try? Date.ISO8601FormatStyle().parse(createdAt))
    }

    var siteURL: URL? {
        if let id = payload?.submissionID {
            return LyricsHTTP.url(host: "lyssna.org", path: "/submission",
                                  query: [.init(name: "id", value: id.uuidString.lowercased())])
        }
        if let id = payload?.songID { return LyricsHTTP.url(host: "lyssna.org", path: "/song/\(id.uuidString.lowercased())") }
        return nil
    }

}


struct LyssnaNotificationPage: Sendable {
    let entries: [LyssnaNotification]
    let unread: Int?
    let nextUnreadPage: UUID?
    let accountRevision: Int
}
