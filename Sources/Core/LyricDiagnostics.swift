import Foundation
import Observation

@MainActor @Observable final class LyricDiagnostics {
    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let provider: LyricSource
        let status: String
        let seconds: TimeInterval
    }

    private(set) var entries = [Entry]()

    func record(provider: LyricSource, status: String, started: Date) {
        entries.append(Entry(provider: provider, status: status, seconds: max(0, Date().timeIntervalSince(started))))
        if entries.count > 100 { entries.removeFirst(entries.count - 100) }
    }

    func clear() { entries.removeAll() }

    var report: String {
        let lyssna = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let spotify = Bundle.main.object(forInfoDictionaryKey: "LyssnaSpotifyVersion") as? String ?? "Unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let header = ["Lyssna \(lyssna)", "Spotify \(spotify)", os]
        return (header + entries.map { entry in
            let elapsed = entry.seconds.formatted(.number.precision(.fractionLength(2)))
            return "\(entry.date.formatted(.iso8601)) · \(entry.provider.title) · \(entry.status) · \(elapsed) s"
        }).joined(separator: "\n")
    }
}
