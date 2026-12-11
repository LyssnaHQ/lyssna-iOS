import Foundation

struct ReviewHistory: Codable {
    var rows = [ReviewSubmission]()
    var activity = [UUID: Date]()

    func date(for submission: ReviewSubmission) -> Date? {
        guard submission.status == "changes_requested" else { return nil }
        let latest = max(activity[submission.id] ?? .distantPast, submission.recentActivity ?? .distantPast)
        return latest > (submission.reviewDate ?? .distantPast) ? latest : nil
    }

    mutating func record(_ notifications: [LyssnaNotification]) {
        let kinds = ["submission.reply", "submission.comment", "submission.changes_requested", "submission.edited"]
        for entry in notifications where kinds.contains(entry.kind) {
            guard let id = entry.payload?.submissionID, let date = entry.date,
                  date > (activity[id] ?? .distantPast) else { continue }
            activity[id] = date
        }
        activity = Dictionary(uniqueKeysWithValues: activity.sorted { $0.value > $1.value }.prefix(200).map { ($0.key, $0.value) })
    }

    static func load(for account: UUID) -> Self {
        (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: file(for: account)))) ?? Self()
    }

    func save(for account: UUID) {
        let file = Self.file(for: account)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    private static func file(for account: UUID) -> URL {
        URL.applicationSupportDirectory.appending(path: "Lyssna/ReviewHistory", directoryHint: .isDirectory)
            .appending(path: account.uuidString + ".json")
    }
}
