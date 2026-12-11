import SwiftUI

enum CreatorLineMove {
    static func isHeadingOnly(_ line: LyricLine) -> Bool {
        line.section != nil && line.text.stripped.isEmpty && line.words.isEmpty &&
            line.translation.stripped.isEmpty && line.romanization.stripped.isEmpty &&
            line.translationWords?.isEmpty != false && line.romanizedWords?.isEmpty != false
    }

    static func moveHeading(_ original: [LyricLine], from id: UUID, before destination: UUID?) -> [LyricLine] {
        guard id != destination, let source = original.firstIndex(where: { $0.id == id }),
              let section = original[source].section else { return original }
        var lines = original
        let marker: LyricLine
        if isHeadingOnly(lines[source]) { marker = lines.remove(at: source) }
        else {
            lines[source].section = nil
            marker = LyricLine(text: "", section: section)
        }
        if let destination {
            guard let target = lines.firstIndex(where: { $0.id == destination }) else { return original }
            if lines[target].section == nil { lines[target].section = section }
            else { lines.insert(marker, at: target) }
        } else {
            lines.append(marker)
        }
        return lines.count <= 2_000 ? lines : original
    }

    static func removing(_ original: [LyricLine], ids: Set<UUID>, reparentTo lead: UUID? = nil) -> [LyricLine] {
        var result = [LyricLine]()
        var pending: LyricLine?
        for var line in original {
            if line.section != nil, let marker = pending {
                result.append(marker)
                pending = nil
            }
            if ids.contains(line.id) {
                if let section = line.section { pending = LyricLine(id: line.id, text: "", section: section) }
                continue
            }
            if let marker = pending {
                line.section = marker.section
                pending = nil
            }
            if let previous = line.backingFor, ids.contains(previous) {
                line.backingFor = lead == line.id ? nil : lead
            }
            result.append(line)
        }
        if let pending { result.append(pending) }
        return result
    }

    static func move(_ original: [LyricLine], ids: Set<UUID>, before destination: UUID?,
                     carryHeadings: Bool, joinSection: Bool) -> [LyricLine] {
        guard !ids.isEmpty, destination.map({ !ids.contains($0) }) ?? true else { return original }
        var lines = original
        var heading: String?
        var emptySections = [UUID: LyricLine]()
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
                } else {
                    emptySections[original[index].id] = LyricLine(text: "", section: label)
                }
            }
        }
        var moved = lines.filter { ids.contains($0.id) }
        var remaining = lines.compactMap { ids.contains($0.id) ? emptySections[$0.id] : $0 }
        guard !moved.isEmpty else { return original }
        if let heading { moved[0].section = heading }
        let insertion = destination.flatMap { id in remaining.firstIndex { $0.id == id } } ?? remaining.endIndex
        remaining.insert(contentsOf: moved, at: insertion)
        let markers = Set(emptySections.values.map(\.id))
        if !joinSection, remaining.map(\.id).filter({ !markers.contains($0) }) == original.map(\.id) {
            return original
        }
        return remaining.count <= 2_000 ? remaining : original
    }
}

struct CreatorLineMoveScreen: View {
    let lines: [LyricLine]
    let ids: Set<UUID>
    var headingOnly = false
    var movingSection = false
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
                if !headingOnly, !movingSection, hasHeadings || isSectionStart {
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
                            let text = CreatorLineMove.isHeadingOnly(line) ? nil : line.text.stripped
                            choice("\(index + 1). \(text ?? line.section ?? "")",
                                   section: text == nil ? nil : line.section, id: line.id)
                        }
                    }
                    choice("End of draft", section: nil, id: nil)
                }
            }
            .searchable(text: $query, prompt: "Find destination")
            .navigationTitle(headingOnly ? "Move Section Heading" : movingSection ? "Move Section" :
                ids.count == 1 ? "Move Line" : "Move Lines")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        apply(destination, movingSection || carryHeadings, isSectionStart && !carryHeadings && joinSection)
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
