import SwiftUI

struct CreatorPieceEditor: View {
    struct Target: Identifiable {
        let id = UUID()
        let line: UUID
        let index: Int
        let original: String
    }

    let target: Target
    let apply: ([String], Bool) -> String?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("Lyssna.creator.rememberedSplits") private var saved = Data()
    @State private var text = ""
    @State private var allMatches = false
    @State private var remember = false
    @State private var problem: String?

    private var pieces: [String] {
        text.split(separator: "|", omittingEmptySubsequences: false).map { String($0).stripped }
    }

    private var valid: Bool {
        !pieces.isEmpty && pieces.count <= 24 && pieces.allSatisfy { !$0.isEmpty }
    }

    private var canRemember: Bool {
        valid && pieces.count > 1 && pieces.joined() == target.original.stripped
    }

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    TextField("Text or syllables", text: $text, axis: .vertical)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if let split = remembered[target.original.stripped], split != text {
                        Button("Use remembered split") { text = split }
                    }
                    Toggle("Apply to matching pieces", isOn: $allMatches)
                    if canRemember { Toggle("Remember this split", isOn: $remember) }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                } header: {
                    Text(target.original.stripped)
                } footer: {
                    Text("Type | between syllables. New syllables divide the original timing evenly.")
                }
            }
            .navigationTitle("Replace or Split")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", action: commit).disabled(!valid)
                }
            }
        }
        .onAppear { text = target.original.stripped }
    }

    private var remembered: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: saved)) ?? [:]
    }

    private func commit() {
        guard valid else { return }
        if let message = apply(pieces, allMatches) { problem = message; return }
        if canRemember, remember {
            var splits = remembered
            if splits.count >= 256, let key = splits.keys.sorted().first { splits.removeValue(forKey: key) }
            splits[target.original.stripped] = pieces.joined(separator: "|")
            if let data = try? JSONEncoder().encode(splits) { saved = data }
        }
        dismiss()
    }
}
