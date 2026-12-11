import SwiftUI

enum SettingsBadgeID: String, Hashable {
    case romanization, translations, rainbow, unison, creatorRomanization

    var revision: Int {
        switch self {
        case .rainbow: return 2
        default: return 1
        }
    }

    var title: String {
        switch self {
        case .unison, .creatorRomanization: return "New"
        default: return "Updated"
        }
    }
}

@MainActor
private final class SettingsBadgeStore: ObservableObject {
    static let shared = SettingsBadgeStore()
    private static let key = "Lyssna.settings.badges"
    private let lifetime: TimeInterval = 86_400

    private struct Record: Codable {
        let revision: Int
        var expires: Date?
    }

    @Published private var records: [String: Record]

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.key)
        records = saved.flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
        let existingInstall = saved != nil || LyssnaPreferences.hasSavedPreferences
        for id in [SettingsBadgeID.romanization, .translations, .rainbow, .unison, .creatorRomanization] {
            if (records[id.rawValue]?.revision ?? 0) < id.revision {
                records[id.rawValue] = Record(revision: id.revision, expires: existingInstall ? nil : .distantPast)
            }
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func isPending(_ id: SettingsBadgeID, at date: Date) -> Bool {
        guard let record = records[id.rawValue], id.revision == record.revision else { return false }
        return record.expires.map { $0 > date } ?? true
    }

    func see(_ id: SettingsBadgeID) {
        guard let record = records[id.rawValue], record.revision == id.revision, record.expires == nil else { return }
        records[id.rawValue]?.expires = Date().addingTimeInterval(lifetime)
        save()
    }
}

struct SettingsBadge: View {
    let ids: [SettingsBadgeID]
    var seenOnAppear = true
    @ObservedObject private var store = SettingsBadgeStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let pending = ids.filter { store.isPending($0, at: context.date) }
            if !pending.isEmpty {
                Text(pending.contains { $0.title == "New" } ? "New" : "Updated")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LyssnaColor.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(LyssnaColor.accent.opacity(0.13), in: Capsule())
                    .fixedSize()
                    .onAppear {
                        if seenOnAppear { pending.forEach { store.see($0) } }
                    }
            }
        }
    }
}
