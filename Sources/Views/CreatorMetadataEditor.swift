import SwiftUI

struct CreatorMetadataEditor: View {
    let baseline: LyricDocument
    let song: Song?
    let spotifyFields: [TTMLMetadataField]
    let canIncludeSpotifyFields: Bool
    let save: (LyricDocument, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var writers = ""
    @State private var writersEdited = false
    @State private var contributors = ""
    @State private var custom = [TTMLMetadataField]()
    @State private var includeSpotify = true

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection("Song") {
                    TextField("Song title", text: $title, prompt: Text(song?.title ?? "Song title"))
                    TextField("Artist", text: $artist, prompt: Text(song?.artist ?? "Artist"))
                    TextField("Album", text: $album, prompt: Text(song?.album ?? "Album"))
                    TextField("Songwriters, one per line", text: Binding(get: { writers }, set: {
                        writers = $0
                        writersEdited = true
                    }), axis: .vertical)
                    TextField("Contributors, one per line", text: $contributors, axis: .vertical)
                }
                LyssnaSection("Additional TTML metadata") {
                    if canIncludeSpotifyFields {
                        Toggle("Include Spotify catalogue fields", isOn: $includeSpotify)
                        let fields = TTMLMetadataField.mergingSpotifyFields(spotifyFields, into: custom)
                        if includeSpotify, fields.count > custom.count {
                            DisclosureGroup("Fields from Spotify") {
                                ForEach(Array(fields.dropFirst(custom.count).enumerated()), id: \.offset) { _, field in
                                    LabeledContent(field.key, value: field.value)
                                }
                            }
                        }
                    }
                    ForEach(custom.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Key", text: $custom[index].key)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("Value", text: $custom[index].value, axis: .vertical)
                            if custom[index].normalized == nil, !custom[index].key.isEmpty || !custom[index].value.isEmpty {
                                Text("Enter a valid key and value. Use the Song fields for standard metadata.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Button("Remove field", systemImage: "trash", role: .destructive) { custom.remove(at: index) }
                                .buttonStyle(.borderless)
                        }
                    }
                    Menu("Add field", systemImage: "plus") {
                        ForEach(["albumArtists", "releaseDate", "trackNumber", "discNumber", "genres", "label",
                                 "copyright", "upc", "appleMusicId", "ttmlAuthorGithub"], id: \.self) { key in
                            Button(key) { custom.append(TTMLMetadataField(key: key, value: "")) }
                        }
                        Button("Custom field…") { custom.append(TTMLMetadataField(key: "", value: "")) }
                    }
                    .disabled(custom.count >= 128)
                }
            }
            .lyssnaPage("Song metadata", close: { dismiss() }) {
                Button("Save") { commit() }
                    .disabled(custom.contains { $0.normalized == nil })
                    .buttonStyle(LyssnaButtonStyle(primary: true))
            }
            .modifier(CreatorEmDashShortcut())
        }
        .onAppear {
            title = baseline.title ?? ""
            artist = baseline.artist ?? ""
            album = baseline.album ?? ""
            writers = baseline.writers.joined(separator: "\n")
            contributors = baseline.contributors.joined(separator: "\n")
            custom = baseline.ttmlMetadata ?? []
            includeSpotify = baseline.includeSpotifyMetadata != false
        }
        .onChange(of: baseline.writers) { _, names in
            if !writersEdited { writers = names.joined(separator: "\n") }
        }
    }

    private func commit() {
        var updated = baseline
        updated.title = field(title)
        updated.artist = field(artist)
        updated.album = field(album)
        updated.writers = lines(writers)
        updated.contributors = lines(contributors)
        updated.ttmlMetadata = custom.isEmpty ? nil : custom.compactMap(\.normalized)
        if canIncludeSpotifyFields { updated.includeSpotifyMetadata = includeSpotify ? nil : false }
        save(updated, writersEdited)
        dismiss()
    }

    private func field(_ text: String) -> String? {
        let value = text.stripped
        return value.isEmpty ? nil : String(value.prefix(1_024))
    }

    private func lines(_ text: String) -> [String] {
        Array(text.split(whereSeparator: \.isNewline).compactMap { field(String($0)) }.prefix(128))
    }
}
