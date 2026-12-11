import SwiftUI

struct LocalRecordingMatchSection: View {
    let session: LyssnaSession
    let song: Song

    private struct Search: Equatable {
        let id = UUID()
        var input: String
    }

    @State private var input = ""
    @State private var search: Search?
    @State private var candidate: LocalRecordingMatch?
    @State private var savedCode: String?
    @State private var message: String?

    var body: some View {
        LyssnaSection("Local recording match") {
            if let code = song.recordingCode ?? savedCode {
                LabeledContent("ISRC", value: code).textSelection(.enabled)
                if song.recordingCode == nil {
                    Button("Remove saved match", role: .destructive) {
                        LocalRecordingMatch.remove(for: song)
                        savedCode = nil
                        session.reload()
                    }
                }
            } else if LocalRecordingMatch.Identity(song) == nil {
                Text("This file needs a title, artist, and duration to find a match.")
                    .foregroundStyle(.secondary)
            } else {
                TextField("ISRC, track ID, or Spotify link", text: $input)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(search != nil)
                    .onSubmit { beginSearch() }
                Button(input.stripped.isEmpty ? "Suggest recording match" : "Verify recording match",
                       systemImage: "magnifyingglass", action: beginSearch)
                    .disabled(search != nil)
                if input.stripped.isEmpty {
                    Text("Searches Lyssna and Spotify by title and artist, with MusicBrainz as a fallback.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Spotify track and album links are supported.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if search != nil { ProgressView("Searching catalogue") }
                if let candidate {
                    Text(candidate.track.title ?? song.title).font(.headline)
                    Text(candidate.track.artists?.joined(separator: ", ") ?? song.artist)
                    if let album = candidate.track.album, !album.isEmpty { Text(album).foregroundStyle(.secondary) }
                    LabeledContent("ISRC", value: candidate.code)
                    Button("Confirm recording match", systemImage: "checkmark") { confirm(candidate) }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
        }
        .onAppear { savedCode = LocalRecordingMatch.savedCode(for: song) }
        .task(id: search) {
            guard let request = search else { return }
            defer { if search == request { search = nil } }
            do {
                let match = try await LocalRecordingMatch.find(song, input: request.input,
                                                               service: session.service, playback: session.playback)
                guard !Task.isCancelled, search == request else { return }
                candidate = match
                if match == nil { message = "No single recording matched this title, artist, and duration." }
            } catch {
                if !Task.isCancelled, search == request { message = error.localizedDescription }
            }
        }
    }

    private func beginSearch() {
        guard search == nil else { return }
        candidate = nil
        message = nil
        search = Search(input: input)
    }

    private func confirm(_ match: LocalRecordingMatch) {
        do {
            try LocalRecordingMatch.save(match.code, for: song)
            savedCode = match.code
            candidate = nil
            session.reload()
        } catch {
            message = error.localizedDescription
        }
    }
}
