import SwiftUI

struct CreatorPieceEditor: View {
    struct Target: Identifiable {
        let id = UUID()
        let line: UUID
        let index: Int
        let original: String
    }

    let target: Target
    var reading = false
    let apply: ([String], Bool) -> String?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("Lyssna.creator.rememberedSplits") private var saved = Data()
    @State private var text = ""
    @State private var allMatches = false
    @State private var remember = false
    @State private var problem: String?
    @State private var suggestion: String?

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
                    if let split = CreatorSyllables.savedSplit(target.original.stripped, learned: remembered)?.joined(separator: "|"),
                       split != text {
                        Button("Use remembered split") { text = split }
                    } else if let suggestion, suggestion != text {
                        Button("Use suggested syllables") { text = suggestion }
                    }
                    Toggle("Apply to matching pieces", isOn: $allMatches)
                    if canRemember && !reading { Toggle("Remember this split", isOn: $remember) }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                } header: {
                    Text(target.original.stripped)
                } footer: {
                    Text(reading ? "Type | between reading syllables. Each syllable can be timed independently." :
                         "Type | between syllables. New syllables divide the original timing evenly.")
                }
            }
            .navigationTitle(reading ? "Split Reading" : "Replace or Split")
            .modifier(CreatorEmDashShortcut())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", action: commit).disabled(!valid)
                }
            }
        }
        .onAppear { text = target.original.stripped }
        .task {
            let word = target.original.stripped
            let learned = remembered
            let result = await Task.detached(priority: .userInitiated) { CreatorSyllables.split(word, learned: learned) }.value
            if !Task.isCancelled, result.count > 1 { suggestion = result.joined(separator: "|") }
        }
    }

    private var remembered: [String: [Int]] { CreatorSyllables.remembered(from: saved) }

    private func commit() {
        guard valid else { return }
        if let message = apply(pieces, allMatches) { problem = message; return }
        if remember, let learned = CreatorSyllables.learn(target.original.stripped, parts: pieces) {
            var splits = remembered
            if splits[learned.key] == nil, splits.count >= 256, let key = splits.keys.sorted().first {
                splits.removeValue(forKey: key)
            }
            splits[learned.key] = learned.offsets
            if let data = try? JSONEncoder().encode(splits) { saved = data }
        }
        dismiss()
    }
}
