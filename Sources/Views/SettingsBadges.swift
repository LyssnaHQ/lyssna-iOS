import SwiftUI

enum SettingsBadgeID: String, CaseIterable {
    case romanization, romajiAsWritten, translations, rainbow, unison, creatorRomanization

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
        for id in SettingsBadgeID.allCases {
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

    func startCountdown(_ ids: [SettingsBadgeID]) {
        let incoming = ids.filter { id in
            records[id.rawValue]?.revision == id.revision && records[id.rawValue]?.expires == nil
        }
        guard !incoming.isEmpty else { return }
        let deadline = Date().addingTimeInterval(lifetime)
        for id in incoming { records[id.rawValue]?.expires = deadline }
        save()
    }

    func deadline(_ id: SettingsBadgeID) -> Date? { records[id.rawValue]?.expires }

    func dismiss(_ ids: [SettingsBadgeID]) {
        for id in ids where records[id.rawValue]?.revision == id.revision {
            records[id.rawValue]?.expires = .distantPast
        }
        save()
    }
}

struct SettingsBadge: View {
    let ids: [SettingsBadgeID]
    var settingName: String? = nil
    var startOnAppear = false
    @ObservedObject private var store = SettingsBadgeStore.shared

    @MainActor static func startCountdown(_ ids: [SettingsBadgeID]) {
        SettingsBadgeStore.shared.startCountdown(ids)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let pending = ids.filter { store.isPending($0, at: context.date) }
            if !pending.isEmpty {
                let labels = Set(pending.map(\.title))
                let title = labels.count > 1 ? "New / Updated" : (labels.first ?? "Updated")
                if let settingName {
                    let deadline = pending.compactMap { store.deadline($0) }.min()
                    Button { store.dismiss(pending) } label: { capsule(title, countdown: deadline != nil) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(title). Mark \(settingName) as seen")
                        .accessibilityHint(deadline.map { "Clears automatically \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
                        .onAppear { if startOnAppear { store.startCountdown(pending) } }
                } else {
                    capsule(title, countdown: false)
                }
            }
        }
    }

    private func capsule(_ title: String, countdown: Bool) -> some View {
        HStack(spacing: 3) {
            Text(title)
            if countdown { Image(systemName: "clock").accessibilityHidden(true) }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(LyssnaColor.accent)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(LyssnaColor.accent.opacity(0.13), in: Capsule())
        .fixedSize()
    }
}
