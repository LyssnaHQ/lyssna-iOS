import SwiftUI

struct CreatorSectionEditor: View {
    let initialLabel: String?
    let save: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var singers = ""

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    TextField("Section name", text: $name)
                    TextField("Singers", text: $singers)
                    if initialLabel != nil {
                        Button("Remove section label", systemImage: "trash", role: .destructive) { finish(nil) }
                    }
                }
                let suggestions = CreatorLyricText.sectionNames(matching: name)
                if !suggestions.isEmpty {
                    LyssnaSection("Suggestions") {
                        ForEach(suggestions, id: \.self) { option in
                            Button(option) { name = option }
                        }
                    }
                }
            }
            .lyssnaPage("Song section", close: { dismiss() }) {
                Button("Save") { finish(CreatorLyricText.sectionLabel(name, singers: singers)) }
                    .disabled(name.stripped.isEmpty)
                    .buttonStyle(LyssnaButtonStyle(primary: true))
            }
        }
        .onAppear {
            let fields = CreatorLyricText.sectionFields(initialLabel ?? "")
            name = fields.name
            singers = fields.singers
        }
    }

    private func finish(_ label: String?) {
        save(label)
        dismiss()
    }
}
