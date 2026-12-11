import SwiftUI

struct MissingLyricActions: View {
    let session: LyssnaSession
    let song: Song
    @State private var permitted = false
    @State private var requested = false
    @State private var busy = false
    @State private var prompt: LyssnaPrompt?

    var body: some View {
        HStack {
            Button(requested ? "Lyrics requested" : "Request lyrics", systemImage: "text.bubble") { request() }
                .disabled(busy || requested)
            if permitted {
                Button("Mark instrumental", systemImage: "music.note") {
                    prompt = LyssnaPrompt(title: "Mark this song as instrumental?", message: song.displayName,
                                          button: "Submit", cancel: "Cancel", confirm: markInstrumental)
                }
                .disabled(busy)
            }
        }
        .buttonStyle(LyssnaButtonStyle())
        .task(id: song.uri) {
            permitted = (try? await session.service.profile()?.canMarkInstrumental) == true
        }
        .lyssnaPrompt(prompt) { prompt = nil }
    }

    private func request() {
        guard let id = song.spotifyID else { return }
        run {
            let count = try await session.service.requestLyrics(for: id)
            requested = true
            let message = count == 1 ? "1 request for this track." : "\(count.formatted()) requests for this track."
            prompt = LyssnaPrompt(title: "Lyrics requested", message: message)
        }
    }

    private func markInstrumental() {
        run {
            let result = try await session.markInstrumental(song)
            prompt = LyssnaPrompt(title: result.approved ? "Marked instrumental" : "Sent for review", message: result.message)
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { prompt = LyssnaPrompt(title: "Lyssna", message: error.localizedDescription) }
        }
    }
}
