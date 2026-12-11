import SwiftUI

struct LyricDiagnosticsScreen: View {
    let session: LyssnaSession
    @ObservedObject var preferences: LyssnaPreferences

    var body: some View {
        LyssnaList {
            LyssnaSection("Diagnostics") {
                Toggle("Record lyric provider activity", isOn: $preferences.values.collectLyricDiagnostics)
                ShareLink(item: session.diagnostics.report) {
                    Label("Export diagnostics", systemImage: "square.and.arrow.up")
                }
                Button("Clear activity", systemImage: "trash") { session.diagnostics.clear() }
                    .disabled(session.diagnostics.entries.isEmpty)
            }
            LyssnaSection("Provider activity") {
                if session.diagnostics.entries.isEmpty {
                    Text("No activity recorded").foregroundStyle(.secondary)
                }
                ForEach(session.diagnostics.entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.provider.title).font(.subheadline.weight(.semibold))
                        Text("\(entry.status) · \(entry.date.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onChange(of: preferences.values.collectLyricDiagnostics) { _, enabled in
            if !enabled { session.diagnostics.clear() }
        }
        .lyssnaPage("Diagnostics")
    }
}
