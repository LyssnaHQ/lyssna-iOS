import Foundation
import Observation

@MainActor @Observable final class LyricDiagnostics {
    struct Entry: Identifiable, Encodable {
        let id = UUID()
        let date = Date()
        let category: String
        let status: String
        let seconds: TimeInterval
        var details = [String: String]()
    }

    private(set) var entries = [Entry]()
    private var dropped = 0

    func record(provider: LyricSource, status: String, started: Date) {
        record(category: provider.title, status: status, started: started)
    }

    func record(category: String, status: String, started: Date, details: [String: String] = [:]) {
        entries.append(Entry(category: category, status: status, seconds: max(0, Date().timeIntervalSince(started)), details: details))
        let excess = entries.count - 300
        if excess > 0 {
            dropped += excess
            entries.removeFirst(excess)
        }
    }

    func clear() {
        entries.removeAll()
        dropped = 0
    }

    private var environment: [String: String] {
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "lyssna": info["CFBundleShortVersionString"] as? String ?? "Unknown",
            "spotify": info["LyssnaSpotifyVersion"] as? String ?? "Unknown",
            "system": ProcessInfo.processInfo.operatingSystemVersionString
        ]
    }

    var report: String {
        let context = environment
        let header = ["Lyssna \(context["lyssna"] ?? "")", "Spotify \(context["spotify"] ?? "")", context["system"] ?? ""]
        return (header + entries.map { entry in
            let elapsed = entry.seconds.formatted(.number.precision(.fractionLength(2)))
            let details = entry.details.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            return (["\(entry.date.formatted(.iso8601)) · \(entry.category) · \(entry.status) · \(elapsed) s"] + details).joined(separator: " · ")
        }).joined(separator: "\n")
    }

    func exportJSON() throws -> Data {
        struct Export: Encodable {
            let format = "lyssna-ios-diagnostics"
            let version = 1
            let exportedAt = Date()
            let context: [String: String]
            let dropped: Int
            let events: [Entry]
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Export(context: environment, dropped: dropped, events: entries))
    }
}
