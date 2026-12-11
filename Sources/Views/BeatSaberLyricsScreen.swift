import SwiftUI
import UniformTypeIdentifiers

struct BeatSaberLyricsScreen: View {
    let session: LyssnaSession
    @State private var recordingText = ""
    @State private var request: BeatSaberRecording?
    @State private var picking = false
    @State private var exporting = false
    @State private var export: LyssnaFile?
    @State private var outputName = "Beat Saber Lyrics"
    @State private var notice: String?

    var body: some View {
        LyssnaList {
            LyssnaSection("Recording") {
                TextField("Spotify track link or ISRC", text: $recordingText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(exportEnteredRecording)
                Button("Find and export lyrics", systemImage: "square.and.arrow.up", action: exportEnteredRecording)
                    .disabled(request != nil || BeatSaberRecording(recordingText).song == nil)
                Button("Import recording request", systemImage: "doc.badge.plus") { picking = true }
                    .disabled(request != nil)
                if let song = session.identifiedSong, song.spotifyID != nil || song.recordingCode != nil {
                    Button("Use current track", systemImage: "music.note") {
                        recordingText = song.link?.absoluteString ?? song.recordingCode ?? ""
                    }
                    .disabled(request != nil)
                }
                if request != nil {
                    ProgressView("Finding timed lyrics")
                    Button("Cancel") { request = nil }
                }
            }
        }
        .lyssnaPage("Beat Saber lyrics")
        .task(id: request) {
            guard let request else { return }
            do {
                let data = try await session.beatSaberLyrics(for: request)
                try Task.checkCancellation()
                outputName = request.song.flatMap { $0.spotifyID ?? $0.recordingCode } ?? "Beat Saber Lyrics"
                export = LyssnaFile(data)
                exporting = true
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
            if !Task.isCancelled { self.request = nil }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let data = try externalData(url, maxBytes: 4_096)
                let recording = try JSONDecoder().decode(BeatSaberRecording.self, from: data)
                guard let song = recording.song else {
                    throw LyricsServiceError.unavailable("The request needs a Spotify track URI or an ISRC.")
                }
                recordingText = song.link?.absoluteString ?? song.recordingCode ?? ""
                request = recording
            } catch {
                notice = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: .json, defaultFilename: outputName) { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
            export = nil
        }
        .lyssnaNotice("Beat Saber lyrics", message: $notice)
    }

    private func exportEnteredRecording() {
        let recording = BeatSaberRecording(recordingText)
        guard request == nil, recording.song != nil else { return }
        request = recording
    }
}
