import SwiftUI

struct CreatorSavesScreen: View {
    let library: LyricLibrary
    let currentSong: Song?
    let knownSongs: [Song]
    let restore: (Song, LyricDraft) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var entries = [CreatorDraftSong]()
    @State private var path = [String]()
    @State private var revision = 0
    @State private var loading = true
    @State private var notice: LyssnaPrompt?

    var body: some View {
        NavigationStack(path: $path) {
            LyssnaList {
                if let current = entries.first(where: { $0.song?.uri == currentSong?.uri && currentSong != nil }) {
                    versions(current)
                }
                LyssnaSection("Saved songs") {
                    if loading { ProgressView("Loading drafts") }
                    else if entries.isEmpty { Text("No saved drafts").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        NavigationLink(value: entry.id) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).font(.headline)
                                Text(entry.updatedAt, format: .dateTime.month().day().year().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Delete drafts", systemImage: "trash", role: .destructive) {
                                confirmDelete(entry)
                            }
                        }
                    }
                }
            }
            .lyssnaPage("Creator Saves", close: { dismiss() })
            .navigationDestination(for: String.self) { id in
                if let entry = entries.first(where: { $0.id == id }) {
                    LyssnaList {
                        versions(entry)
                        LyssnaSection {
                            Button("Delete drafts for this song", systemImage: "trash", role: .destructive) {
                                confirmDelete(entry)
                            }
                        }
                    }
                    .lyssnaPage(entry.title)
                }
            }
        }
        .task(id: revision) {
            do {
                let result = try await library.savedDraftSongs(knownSongs: [currentSong].compactMap { $0 } + knownSongs)
                guard !Task.isCancelled else { return }
                entries = result
            } catch {
                if !Task.isCancelled { notice = LyssnaPrompt(title: "Couldn’t read Creator saves", message: error.localizedDescription) }
            }
            if !Task.isCancelled { loading = false }
        }
        .lyssnaPrompt(notice) { notice = nil }
    }

    @ViewBuilder private func versions(_ entry: CreatorDraftSong) -> some View {
        LyssnaSection("Versions") {
            doVersions(entry)
        }
    }

    @ViewBuilder private func doVersions(_ entry: CreatorDraftSong) -> some View {
        switch Result(catching: { try library.drafts(for: entry) }) {
        case .success(let drafts):
            ForEach(drafts) { draft in
                Button {
                    if let song = entry.song, restore(song, draft) { dismiss() }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(draft.updatedAt, format: .dateTime.month().day().year().hour().minute())
                        Text("\(draft.document.lines.count) lines · \(draft.document.timing.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(entry.song == nil)
                .swipeActions {
                    Button("Delete version", systemImage: "trash", role: .destructive) {
                        confirmDelete(entry, draft: draft)
                    }
                }
            }
            if entry.song == nil {
                Text("Play the original song in Spotify to open this older draft.").foregroundStyle(.secondary)
            }
        case .failure(let error):
            Text(error.localizedDescription).foregroundStyle(.secondary)
        }
    }

    private func confirmDelete(_ entry: CreatorDraftSong, draft: LyricDraft? = nil) {
        notice = LyssnaPrompt(title: draft == nil ? "Delete all drafts for this song?" : "Delete this draft version?",
                              message: entry.title, button: "Delete", cancel: "Cancel", destructive: true) {
            do {
                if let draft { try library.removeDraft(draft.id, for: entry) }
                else { try library.removeDrafts(for: entry) }
                if (try library.drafts(for: entry)).isEmpty, path.last == entry.id { path.removeLast() }
                revision &+= 1
            } catch {
                notice = LyssnaPrompt(title: "Couldn’t delete draft", message: error.localizedDescription)
            }
        }
    }
}
