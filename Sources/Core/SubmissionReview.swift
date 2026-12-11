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

struct SubmissionLink: Codable, Hashable, Sendable {
    var platform: String
    var externalID: String

    enum CodingKeys: String, CodingKey { case platform, externalID = "external_id" }
}

struct ReviewSubmission: Codable, Identifiable, Sendable {
    var id: UUID
    var songTitle: String
    var status: String
    var submitterName: String?
    var submitterID: UUID?
    var submitterTier: Int?
    var decidedBy: UUID?
    var decisionNote: String?
    var headRevision: UUID?
    var baseRevision: UUID?
    var instrumental: Bool?
    var songID: UUID?
    var decidedAt: String?
    var proposedLinks: [SubmissionLink]?
    var submittedAt: String?
    var lastActivityAt: String?
    var kind: String?
    var majorRewrite: Bool?
    var lightReview: Bool?
    var reviewLock: SubmissionLock.Holder?

    enum CodingKeys: String, CodingKey {
        case id, status, instrumental, kind
        case songTitle = "song_title", headRevision = "head_revision_id"
        case baseRevision = "base_revision_id"
        case submitterName = "submitter_name", decisionNote = "decision_note"
        case submitterID = "submitter_id"
        case submitterTier = "submitter_tier"
        case songID = "song_id"
        case decidedAt = "decided_at"
        case decidedBy = "decided_by"
        case proposedLinks = "proposed_links"
        case submittedAt = "submitted_at", lastActivityAt = "last_activity_at"
        case majorRewrite = "major_rewrite", lightReview = "light_review", reviewLock = "review_lock"
    }

    var path: String { "/v1/submissions/\(id.uuidString.lowercased())" }
    var statusText: String { status.replacingOccurrences(of: "_", with: " ").capitalized }
    var awaitingReview: Bool { status == "pending" || status == "changes_requested" }
    var canResubmit: Bool { awaitingReview && instrumental != true && headRevision != nil }
    var hasDecision: Bool { ["approved", "rejected", "changes_requested", "reverted"].contains(status) }

    var reviewDate: Date? { ReviewMessage.parse(decidedAt ?? submittedAt) }
    var recentActivity: Date? { ReviewMessage.parse(lastActivityAt) }
    var submissionDate: Date? { ReviewMessage.parse(submittedAt) }
    var selfApproved: Bool { status == "approved" && decidedBy != nil && decidedBy == submitterID }
    var submitterRole: String? {
        guard let submitterTier else { return nil }
        switch submitterTier {
        case 0: return "Lysnner"
        case 1: return "Syncer"
        case 2: return "Regular"
        case 3: return "Trusted"
        default: return nil
        }
    }
}

struct ReviewTrackMetadata: Sendable {
    var artists: String?
    var cover: URL?

    static func imageURL(_ value: String?) -> URL? {
        if let portrait = CreditPortrait.url(value) { return portrait }
        guard let value, let url = URL(string: value), url.scheme == "https", url.host == "i.scdn.co",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }
}

enum ReviewIgnoreReason: String, CaseIterable, Codable, Identifiable {
    case ignored = "Ignored"
    case language = "Don’t know the language"
    case interest = "Not interested"
    case unfamiliar = "Don’t know the song"
    case unavailable = "Can’t play it"

    var id: Self { self }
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

struct ReviewTimeline: Decodable, Sendable {
    struct Event: Decodable, Sendable {
        var kind: String
        var commentID: UUID?
        var author: String?
        var note: String?
        var avatar: String?
        var at: String?
        var actorID: UUID?

        enum CodingKeys: String, CodingKey {
            case kind, note, at
            case commentID = "comment_id", author = "actor_name"
            case avatar = "avatar_url"
            case actorID = "actor_id"
        }
    }

    var events: [Event]

    var comments: [ReviewComment] {
        events.compactMap { event in
            guard event.kind == "comment", let id = event.commentID, let note = event.note else { return nil }
            return ReviewComment(id: id, author: event.author, body: note, createdAt: event.at, avatar: event.avatar)
        }
    }

    var decisions: [Event] {
        events.filter {
            ["approved", "rejected", "changes_requested", "reverted"].contains($0.kind) &&
                $0.note?.stripped.isEmpty == false
        }
    }
}

struct ReviewComment: Decodable, Identifiable, Sendable {
    var id: UUID
    var author: String?
    var body: String
    var createdAt: String?
    var avatar: String?

    enum CodingKeys: String, CodingKey {
        case id, body, author = "author_name", createdAt = "created_at", avatar = "avatar_url"
    }
}

struct ReviewMessage: Identifiable {
    let id: String
    let author: String?
    let body: String
    let date: Date?
    let avatar: URL?
    let decision: String?
    var reviewerID: UUID?

    static func thread(_ comments: [ReviewComment], decisions: [ReviewTimeline.Event],
                       submission: ReviewSubmission) -> [Self] {
        var notes = decisions
        if notes.isEmpty, let note = submission.decisionNote, !note.stripped.isEmpty {
            notes = [.init(kind: submission.status, note: note, at: submission.decidedAt, actorID: submission.decidedBy)]
        }
        let messages = notes.enumerated().map { index, note in
            let matchesLatest = note.kind == submission.status && note.at != nil &&
                parse(note.at) == parse(submission.decidedAt) && note.note == submission.decisionNote
            return Self(id: "decision-\(index)", author: note.author, body: note.note ?? "", date: parse(note.at),
                        avatar: CreditPortrait.url(note.avatar), decision: note.kind,
                        reviewerID: note.actorID ?? (matchesLatest ? submission.decidedBy : nil))
        } + comments.map { comment in
            Self(id: comment.id.uuidString, author: comment.author, body: comment.body, date: parse(comment.createdAt),
                 avatar: comment.author == nil ? nil : CreditPortrait.url(comment.avatar), decision: nil)
        }
        return messages.enumerated().sorted { left, right in
            let a = left.element.date ?? .distantPast
            let b = right.element.date ?? .distantPast
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
    }

    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)) ??
            (try? Date.ISO8601FormatStyle().parse(value))
    }
}

struct ReviewProfile: Decodable, Sendable {
    let username: String
    let avatar: String?

    enum CodingKeys: String, CodingKey {
        case username
        case avatar = "avatar_url"
    }

    var link: URL? {
        let name = username.stripped
        guard !name.isEmpty, name != ".", name != "..",
              let component = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))
        else { return nil }
        return URL(string: "https://lyssna.org/u/\(component)")
    }
}

struct SubmissionLock: Decodable, Sendable {
    struct Holder: Codable, Sendable {
        struct User: Codable, Sendable { var id: UUID?; var username: String? }
        var user: User
        var expiresAt: String?
        var submissionID: UUID?

        enum CodingKeys: String, CodingKey { case user, expiresAt = "expires_at", submissionID = "submission_id" }

        var reviewerName: String { user.username.flatMap { $0.isEmpty ? nil : $0 } ?? "A deleted account" }
    }

    var lock: Holder?
    var ours: Bool
    var canTakeOver: Bool

    enum CodingKeys: String, CodingKey { case lock, ours, canTakeOver = "can_take_over" }
}

enum ReviewLockEvent: Sendable {
    case snapshot([UUID: SubmissionLock.Holder])
    case state(SubmissionLock)
    case changed(id: UUID, lock: SubmissionLock.Holder?, reason: String)
    case closed(UUID)

    private struct Snapshot: Decodable { let locks: [SubmissionLock.Holder] }
    private struct Change: Decodable {
        let submissionID: UUID
        let lock: SubmissionLock.Holder?
        let reason: String?

        enum CodingKeys: String, CodingKey { case submissionID = "submission_id", lock, reason }
    }

    static func decode(name: String, payload: Data) -> Self? {
        let decoder = JSONDecoder()
        switch name {
        case "locks":
            guard let snapshot = try? decoder.decode(Snapshot.self, from: payload) else { return nil }
            return .snapshot(snapshot.locks.reduce(into: [:]) { result, lock in
                if let id = lock.submissionID { result[id] = lock }
            })
        case "state":
            return (try? decoder.decode(SubmissionLock.self, from: payload)).map(Self.state)
        default:
            guard let change = try? decoder.decode(Change.self, from: payload) else { return nil }
            return name == "closed" ? .closed(change.submissionID) :
                .changed(id: change.submissionID, lock: change.lock, reason: change.reason ?? name)
        }
    }
}

enum SubmissionDecision: String, CaseIterable, Codable, Identifiable {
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

enum SubmissionRejection: String, CaseIterable, Codable, Identifiable {
    case lowEffort = "low_effort", wrongSong = "wrong_song", duplicate, spam, other
    var id: Self { self }
    var title: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
}
