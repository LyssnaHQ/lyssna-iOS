import SwiftUI

enum CreatorWordMove {
    struct Request: Identifiable {
        struct Source {
            let line: LyricLine
            let indices: IndexSet
        }

        let id = UUID()
        let sources: [Source]
        var count: Int { sources.reduce(0) { $0 + $1.indices.count } }

        func blocksInsertion(in line: UUID, before index: Int) -> Bool {
            guard let picked = sources.first(where: { $0.line.id == line })?.indices else { return false }
            if picked.contains(index) { return true }
            return sources.count == 1 && picked.rangeView.count == 1 && picked.last.map { $0 + 1 == index } == true
        }
    }

    static func pieces(in line: LyricLine) -> [LyricWord] {
        if !line.words.isEmpty { return line.words }
        return line.text.split(whereSeparator: \.isWhitespace).enumerated().map { index, text in
            LyricWord(text: (index == 0 ? "" : " ") + text, start: 0, end: 0)
        }
    }
}

struct CreatorWordMoveScreen: View {
    let lines: [LyricLine]
    let request: CreatorWordMove.Request
    let apply: (LyricLine, Int) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection("Destination line") {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        if query.isEmpty || line.text.localizedCaseInsensitiveContains(query) ||
                            line.section?.localizedCaseInsensitiveContains(query) == true || query == String(index + 1) {
                            NavigationLink {
                                locations(in: line)
                            } label: {
                                Text("\(index + 1). \(line.text.stripped.isEmpty ? "Empty line" : line.text)")
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Find destination")
            .navigationTitle(request.count == 1 ? "Move Word" : "Move Pieces")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func locations(in line: LyricLine) -> some View {
        let pieces = CreatorWordMove.pieces(in: line)
        return LyssnaList {
            LyssnaSection("Insert before") {
                ForEach(Array(pieces.enumerated()), id: \.offset) { index, piece in
                    location(piece.text.stripped, in: line, at: index)
                }
            }
            LyssnaSection {
                location("End of line", in: line, at: pieces.count)
            }
            if let issue {
                LyssnaSection { Text(issue).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Insertion Point")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func location(_ title: String, in line: LyricLine, at index: Int) -> some View {
        Button(title.isEmpty ? "Space" : title) {
            if let message = apply(line, index) {
                issue = message
            } else {
                dismiss()
            }
        }
        .disabled(request.blocksInsertion(in: line.id, before: index))
    }
}
