import SwiftUI

struct FontChoices: View {
    @ObservedObject var preferences: LyssnaPreferences
    @ObservedObject var library: FontLibrary
    @State private var address = ""
    @State private var importing = false
    @State private var importedName: String?
    @State private var failure: String?

    var body: some View {
        Picker("Lyrics font", selection: $preferences.values.font) { choices }
        Picker("Interface font", selection: $preferences.values.interfaceFont) { choices }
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

    @ViewBuilder private var choices: some View {
        ForEach(StageFont.builtIn) { Text($0.title).tag($0) }
        ForEach(library.fonts) { Text($0.title).tag($0.choice) }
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
