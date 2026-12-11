import Foundation

enum SubmissionLane: String, CaseIterable, Identifiable {
    case mine, priority, backlog, history

    var id: Self { self }
    var title: String {
        switch self {
        case .mine: return "My syncs"
        case .priority: return "Priority"
        case .backlog: return "Backlog"
        case .history: return "History"
        }
    }
}

struct ReviewSubmission: Decodable, Identifiable, Sendable {
    var id: UUID
    var songTitle: String
    var status: String
    var submitterName: String?
    var submitterID: UUID?
    var decisionNote: String?
    var headRevision: UUID?
    var baseRevision: UUID?
    var instrumental: Bool?
    var songID: UUID?

    enum CodingKeys: String, CodingKey {
        case id, status, instrumental
        case songTitle = "song_title", headRevision = "head_revision_id"
        case baseRevision = "base_revision_id"
        case submitterName = "submitter_name", decisionNote = "decision_note"
        case submitterID = "submitter_id"
        case songID = "song_id"
    }

    var path: String { "/v1/submissions/\(id.uuidString.lowercased())" }
    var statusText: String { status.replacingOccurrences(of: "_", with: " ").capitalized }
    var awaitingReview: Bool { status == "pending" || status == "changes_requested" }
    var canResubmit: Bool { awaitingReview && instrumental != true && headRevision != nil }
}

struct LyssnaAccountMatch: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var username: String
}

struct LyssnaDelegation: Codable, Equatable, Sendable {
    var administrator: UUID
    var account: LyssnaAccountMatch
    var expires: Date

    var query: URLQueryItem { URLQueryItem(name: "as", value: account.id.uuidString.lowercased()) }
}

struct DelegatedReviewTimeline: Decodable, Sendable {
    struct Event: Decodable, Sendable {
        var kind: String
        var commentID: UUID?
        var author: String?
        var note: String?

        enum CodingKeys: String, CodingKey {
            case kind, note
            case commentID = "comment_id", author = "actor_name"
        }
    }

    var events: [Event]

    var comments: [ReviewComment] {
        events.compactMap { event in
            guard event.kind == "comment", let id = event.commentID, let note = event.note else { return nil }
            return ReviewComment(id: id, author: event.author, body: note)
        }
    }
}

struct ReviewComment: Decodable, Identifiable, Sendable {
    var id: UUID
    var author: String?
    var body: String

    enum CodingKeys: String, CodingKey { case id, body, author = "author_name" }
}

struct SubmissionLock: Decodable, Sendable {
    struct Holder: Decodable, Sendable {
        struct User: Decodable, Sendable { var username: String }
        var user: User
    }

    var lock: Holder?
    var ours: Bool
    var canTakeOver: Bool

    enum CodingKeys: String, CodingKey { case lock, ours, canTakeOver = "can_take_over" }
}

enum SubmissionDecision: String, CaseIterable, Identifiable {
    case approve, reject
    case requestChanges = "request-changes"

    var id: Self { self }
    var title: String {
        switch self {
        case .approve: return "Approve"
        case .reject: return "Reject"
        case .requestChanges: return "Request changes"
        }
    }
}

enum SubmissionRejection: String, CaseIterable, Identifiable {
    case lowEffort = "low_effort", wrongSong = "wrong_song", duplicate, spam, other
    var id: Self { self }
    var title: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
}
