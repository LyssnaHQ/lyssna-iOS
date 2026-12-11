import Foundation

struct SubmissionDecisionDraft: Codable, Equatable {
    var note = ""
    var grade = 3
    var reason = SubmissionRejection.lowEffort
    var decision = SubmissionDecision.approve
}

struct SubmissionLyricDraft: Codable {
    let document: LyricDocument
    private let reviewedTTML: String?

    init(document: LyricDocument, reviewedTTML: String? = nil) {
        self.document = document
        self.reviewedTTML = reviewedTTML
    }

    var ttml: String { reviewedTTML ?? LyricFiles.ttml(document) }

    static func load(from file: URL) -> Self? {
        if let draft = SubmissionDrafts.load(Self.self, from: file) { return draft }
        return SubmissionDrafts.load(LyricDocument.self, from: file).map { Self(document: $0) }
    }
}

struct SubmissionDrafts {
    let account: UUID
    let submission: ReviewSubmission
    let reviewing: Bool

    var reply: URL { directory.appending(path: "reply.json") }
    var decision: URL { directory.appending(path: "decision-\(revision).json") }
    var lyrics: URL { directory.appending(path: "lyrics-\(reviewing ? "review" : "submitter")-\(revision).json") }

    private var revision: String { submission.headRevision?.uuidString ?? "instrumental" }
    private var directory: URL {
        URL.applicationSupportDirectory
            .appending(path: "Lyssna/SubmissionDrafts/\(account.uuidString)/\(submission.id.uuidString)", directoryHint: .isDirectory)
    }

    static func load<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func save<Value: Encodable>(_ value: Value?, to url: URL) throws {
        if let value {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtection])
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
