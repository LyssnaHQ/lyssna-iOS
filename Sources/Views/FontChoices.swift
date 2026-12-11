import SwiftUI

struct FontChoices: View {
    @ObservedObject var preferences: LyssnaPreferences
    @ObservedObject var library: FontLibrary
    @State private var address = ""
    @State private var importing = false
    @State private var importedName: String?
    @State private var failure: String?

    var body: some View {
        HideableSetting(id: "lyric_font", title: "Lyrics font", preferences: preferences) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Use custom lyrics font", isOn: $preferences.values.customLyricsFont)
                LyssnaFontPicker(title: "Lyrics font", field: \.font, enabled: preferences.values.customLyricsFont,
                                 preferences: preferences, library: library)
            }
        }
        HideableSetting(id: "ui_font", title: "Interface font", preferences: preferences) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Use custom interface font", isOn: $preferences.values.customInterfaceFont)
                LyssnaFontPicker(title: "Interface font", field: \.interfaceFont, enabled: preferences.values.customInterfaceFont,
                                 preferences: preferences, library: library)
            }
        }
        DisclosureGroup("Import font from URL") {
            TextField("https://example.com/font.ttf", text: $address)
                .accessibilityLabel("Font URL")
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(addFont)
                .disabled(importing)
            Button(importing ? "Downloading…" : "Download font", systemImage: "arrow.down.circle", action: addFont)
                .disabled(importing || address.stripped.isEmpty)
            if let importedName {
                Label("Saved \(importedName)", systemImage: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func addFont() {
        guard !importing, !address.stripped.isEmpty else { return }
        importing = true
        failure = nil
        importedName = nil
        Task {
            defer { importing = false }
            do {
                let font = try await library.download(address)
                address = ""
                importedName = font.title
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct LyssnaFontPicker: View {
    let title: String
    let field: WritableKeyPath<LyssnaSettings, StageFont>
    let enabled: Bool
    @ObservedObject var preferences: LyssnaPreferences
    @ObservedObject var library: FontLibrary

    var body: some View {
        let recent = preferences.values.recentFonts.filter(library.contains)
        let titles = Dictionary(library.fonts.map { ($0.choice, $0.title) }, uniquingKeysWith: { first, _ in first })
        Picker(title, selection: selection) {
            if !recent.isEmpty {
                Section("Recent fonts") {
                    ForEach(recent) { Text(titles[$0] ?? $0.title).tag($0) }
                }
            }
            ForEach(StageFont.builtIn.filter { !recent.contains($0) }) { Text($0.title).tag($0) }
            ForEach(library.fonts.filter { !recent.contains($0.choice) }) { Text($0.title).tag($0.choice) }
        }
        .disabled(!enabled)
    }

    private var selection: Binding<StageFont> {
        Binding(get: { preferences.values[keyPath: field] }, set: { font in
            var settings = preferences.values
            settings[keyPath: field] = font
            if font != .system {
                settings.recentFonts = Array(([font] + settings.recentFonts.filter { $0 != font }).prefix(12))
            }
            preferences.values = settings
        })
    }
}
