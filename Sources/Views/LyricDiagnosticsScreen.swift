import SwiftUI
import UniformTypeIdentifiers

struct LyricDiagnosticsScreen: View {
    let session: LyssnaSession
    @ObservedObject var preferences: LyssnaPreferences
    @State private var export: LyssnaFile?
    @State private var showingExport = false
    @State private var notice: String?

    var body: some View {
        LyssnaList {
            LyssnaSection("Diagnostics") {
                Toggle("Record Lyssna diagnostics", isOn: $preferences.values.collectLyricDiagnostics)
                ShareLink(item: session.diagnostics.report) {
                    Label("Export diagnostics", systemImage: "square.and.arrow.up")
                }
                Button("Export JSON log", systemImage: "doc") {
                    do {
                        export = LyssnaFile(try session.diagnostics.exportJSON())
                        showingExport = true
                    } catch { notice = error.localizedDescription }
                }
                Button("Clear activity", systemImage: "trash") { session.diagnostics.clear() }
                    .disabled(session.diagnostics.entries.isEmpty)
            }
            LyssnaSection("Activity") {
                if session.diagnostics.entries.isEmpty {
                    Text("No activity recorded").foregroundStyle(.secondary)
                }
                ForEach(session.diagnostics.entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.category).font(.subheadline.weight(.semibold))
                        Text("\(entry.status) · \(entry.date.formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fileExporter(isPresented: $showingExport, document: export, contentType: .json, defaultFilename: "Lyssna diagnostics.json") { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
            export = nil
        }
        .lyssnaNotice("Diagnostics export", message: $notice)
        .onChange(of: preferences.values.collectLyricDiagnostics) { _, enabled in
            if !enabled { session.diagnostics.clear() }
        }
        .lyssnaPage("Diagnostics")
    }
}
