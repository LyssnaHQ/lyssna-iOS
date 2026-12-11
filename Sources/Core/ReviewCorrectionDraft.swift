import CryptoKit
import Foundation

struct ReviewCorrectionDraft: Codable {
    let submissionID: UUID
    let head: UUID
    let reviewer: String
    let ttml: String
    var uploadUncertain = false

    static func load(submissionID: UUID, reviewer: String) throws -> Self? {
        let url = file(submissionID: submissionID, reviewer: reviewer)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let draft = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard draft.submissionID == submissionID, draft.reviewer == reviewer else { return nil }
        return draft
    }

    func save() throws {
        let url = Self.file(submissionID: submissionID, reviewer: reviewer)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtection])
    }

    func remove() throws {
        let url = Self.file(submissionID: submissionID, reviewer: reviewer)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private static func file(submissionID: UUID, reviewer: String) -> URL {
        let account = SHA256.hash(data: Data(reviewer.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Lyssna/ReviewCorrections/\(account)", directoryHint: .isDirectory)
            .appending(path: submissionID.uuidString + ".json")
    }
}

enum ReviewCorrectionError: LocalizedError {
    case uploadUncertain

    var errorDescription: String? {
        "Correction status is unknown. Check your submissions on Lyssna before sending it again."
    }
}
