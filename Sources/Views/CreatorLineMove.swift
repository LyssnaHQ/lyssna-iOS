import SwiftUI

enum CreatorLineMove {
    static func move(_ original: [LyricLine], ids: Set<UUID>, before destination: UUID?,
                     carryHeadings: Bool, joinSection: Bool) -> [LyricLine] {
        guard !ids.isEmpty, destination.map({ !ids.contains($0) }) ?? true else { return original }
        var lines = original
        var heading: String?
        if joinSection, let destination, let row = lines.firstIndex(where: { $0.id == destination }) {
            heading = lines[row].section
            lines[row].section = nil
        }
        if !carryHeadings {
            for index in original.indices where ids.contains(original[index].id) {
                guard let label = original[index].section else { continue }
                lines[index].section = nil
                let rest = original.indices.dropFirst(index + 1).prefix { original[$0].section == nil }
                if let remaining = rest.first(where: { !ids.contains(original[$0].id) }) {
                    lines[remaining].section = label
                }
            }
        }
        var moved = lines.filter { ids.contains($0.id) }
        var remaining = lines.filter { !ids.contains($0.id) }
        guard !moved.isEmpty else { return original }
        if let heading { moved[0].section = heading }
        let insertion = destination.flatMap { id in remaining.firstIndex { $0.id == id } } ?? remaining.endIndex
        remaining.insert(contentsOf: moved, at: insertion)
        if !joinSection, remaining.map(\.id) == original.map(\.id) { return original }
        return remaining
    }
}

struct CreatorLineMoveScreen: View {
    let lines: [LyricLine]
    let ids: Set<UUID>
    let apply: (UUID?, Bool, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var destination: UUID?
    @State private var carryHeadings = false
    @State private var joinSection = false
    @State private var query = ""

    var body: some View {
        let hasHeadings = lines.contains { ids.contains($0.id) && $0.section != nil }
        let isSectionStart = lines.contains { $0.id == destination && $0.section != nil }
        NavigationStack {
            LyssnaList {
                if hasHeadings || isSectionStart {
                    LyssnaSection {
                        if hasHeadings {
                            Toggle("Move section headings too", isOn: $carryHeadings)
                                .onChange(of: carryHeadings) { _, enabled in
                                    if enabled { joinSection = false }
                                }
                        }
                        if isSectionStart, !carryHeadings { Toggle("Join destination section", isOn: $joinSection) }
                    }
                }
                LyssnaSection("Insert before") {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        if !ids.contains(line.id), query.isEmpty || line.text.localizedCaseInsensitiveContains(query) ||
                            line.section?.localizedCaseInsensitiveContains(query) == true || String(index + 1) == query {
                            choice("\(index + 1). \(line.text.stripped.isEmpty ? "Untitled line" : line.text)", section: line.section, id: line.id)
                        }
                    }
                    choice("End of draft", section: nil, id: nil)
                }
            }
            .searchable(text: $query, prompt: "Find destination")
            .navigationTitle("Move \(ids.count == 1 ? "Line" : "Lines")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        apply(destination, carryHeadings, isSectionStart && !carryHeadings && joinSection)
                        dismiss()
                    }
                }
            }
        }
    }

    private func choice(_ title: String, section: String?, id: UUID?) -> some View {
        Button {
            destination = id
            joinSection = false
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    if let section { Text(section).font(.caption).foregroundStyle(.secondary) }
                    Text(title).lineLimit(2)
                }
                Spacer()
                if destination == id { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
        }
        .accessibilityAddTraits(destination == id ? .isSelected : [])
    }
}
