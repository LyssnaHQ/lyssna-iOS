import SwiftUI
import UniformTypeIdentifiers

struct StoredDataScreen: View {
    let session: LyssnaSession
    @State private var recordings = [Recording]()
    @State private var artwork = [MotionArtworkCache.Entry]()
    @State private var prompt: LyssnaPrompt?
    @State private var spectrogramExport: CreatorSpectrogramExport.Request?
    @State private var audioExport: CreatorRecordingExport.Request?
    @State private var coverPreview: CoverPreview?
    @State private var exportingCover = false
    @State private var coverFile: LyssnaFile?
    @State private var coverName = "Animated Cover"
    @Environment(\.lyssnaReduceMotion) private var reduceMotion

    private struct Recording: Identifiable {
        var song: Song?
        var take: CreatorTake
        var id: URL { take.url }
    }

    private struct CoverPreview: Identifiable {
        let entry: MotionArtworkCache.Entry
        let url: URL
        var id: String { entry.id }
    }

    var body: some View {
        LyssnaList {
            LyssnaSection("Creator audio") {
                LabeledContent("Stored recordings", value: recordings.count.formatted())
                LabeledContent("Disk usage", value: byteCount(recordings.reduce(0) { $0 + $1.take.size }))
                ForEach(recordings) { recording in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(recording.song?.displayName ?? "Spotify recording").font(.subheadline.weight(.semibold))
                        Text(recordingDetail(recording.take)).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            if audioExport?.take.id == recording.id {
                                ProgressView("Exporting audio")
                            } else {
                                CreatorRecordingExportMenu(take: recording.take, song: recording.song, request: $audioExport)
                            }
                            Spacer()
                            Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete([recording]) }
                        }
                        .buttonStyle(.borderless)
                        if spectrogramExport?.audio == recording.take.url {
                            ProgressView("Rendering spectrogram")
                        } else {
                            Button("Export spectrogram", systemImage: "photo") {
                                spectrogramExport = .init(audio: recording.take.url,
                                                          name: recording.song?.displayName ?? "Spotify Recording")
                            }
                            .buttonStyle(.borderless)
                            .disabled(spectrogramExport != nil)
                        }
                    }
                    .padding(.vertical, 3)
                }
                if recordings.count > 1 {
                    Button("Delete all recordings", systemImage: "trash", role: .destructive) { confirmDelete(recordings) }
                }
            }
            LyssnaSection("Animated covers") {
                LabeledContent("Disk usage", value: byteCount(artwork.reduce(0) { $0 + $1.bytes }))
                ForEach(artwork) { entry in
                    Button { openCover(entry) } label: {
                        LabeledContent(entry.title, value: byteCount(entry.bytes))
                    }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { confirmArtworkDelete(entry) }
                        }
                        .contextMenu {
                            if let uri = entry.trackURI, uri.spotifyCatalogLink(kind: "track") != nil, session.playback.playTrack != nil {
                                Button("Play in Spotify", systemImage: "play") { playTrack(uri) }
                            }
                            Button("Export animated cover", systemImage: "square.and.arrow.up") { exportCover(entry) }
                            Button("Delete animated cover", systemImage: "trash", role: .destructive) { confirmArtworkDelete(entry) }
                        }
                }
                if !artwork.isEmpty {
                    Button("Clear animated cover cache", systemImage: "trash", role: .destructive) { confirmArtworkDelete(nil) }
                }
            }
            LyssnaSection("Lyrics data") {
                NavigationLink("Saved lyrics") { LyricFilesScreen(session: session) }
                Button("Clear lyric provider cache", systemImage: "tray") { session.reload(clearSavedLookups: true) }
            }
        }
        .lyssnaPage("Manage stored data")
        .task { await refresh() }
        .refreshable { await refresh() }
        .lyssnaPrompt(prompt) { prompt = nil }
        .sheet(item: $coverPreview) { preview in
            NavigationStack {
                VStack {
                    ArtworkLoop(url: preview.url, playing: !reduceMotion, followsArtworkPreference: false)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: LyssnaSurface.corner))
                        .padding(16)
                }
                .lyssnaPage(preview.entry.title, close: { coverPreview = nil })
            }
        }
        .fileExporter(isPresented: $exportingCover, document: coverFile, contentType: .mpeg4Movie,
                      defaultFilename: coverName) { result in
            if case .failure(let error) = result { showArtworkError(error) }
            coverFile = nil
        }
        .modifier(CreatorSpectrogramExport(request: $spectrogramExport))
        .modifier(CreatorRecordingExport(request: $audioExport))
    }

    private func refresh() async {
        recordings = CreatorTake.storage().map { Recording(song: $0.song, take: $0.take) }
        artwork = await MotionArtworkCache.shared.entries()
    }

    private func byteCount(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }

    private func recordingDetail(_ take: CreatorTake) -> String {
        let date = take.date.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(date) · \(clockText(take.offset)) · \(byteCount(take.size))"
    }

    private func confirmDelete(_ selected: [Recording]) {
        let title = selected.count > 1 ? "Delete all saved recordings?" : "Delete saved recording?"
        prompt = LyssnaPrompt(title: title, message: byteCount(selected.reduce(0) { $0 + $1.take.size }),
                              button: "Delete", cancel: "Cancel", destructive: true) {
            var failures = 0
            for recording in selected {
                do { try FileManager.default.removeItem(at: recording.take.url) }
                catch { failures += 1 }
            }
            Task { await refresh() }
            if failures > 0 {
                prompt = LyssnaPrompt(title: "Couldn’t delete recordings", message: "\(failures) recordings could not be removed.")
            }
        }
    }

    private func confirmArtworkDelete(_ entry: MotionArtworkCache.Entry?) {
        prompt = LyssnaPrompt(title: entry == nil ? "Clear animated cover cache?" : "Delete cached animated cover?",
                              message: entry?.title, button: "Delete", cancel: "Cancel", destructive: true) {
            Task {
                do { try await session.deleteMotionArtwork(entry) }
                catch { prompt = LyssnaPrompt(title: "Couldn’t delete animated covers", message: error.localizedDescription) }
                artwork = await MotionArtworkCache.shared.entries()
            }
        }
    }

    private func openCover(_ entry: MotionArtworkCache.Entry) {
        Task {
            if let url = await MotionArtworkCache.shared.cachedFile(for: entry) {
                coverPreview = CoverPreview(entry: entry, url: url)
            } else {
                showArtworkError(CocoaError(.fileNoSuchFile))
                await refresh()
            }
        }
    }

    private func exportCover(_ entry: MotionArtworkCache.Entry) {
        Task {
            do {
                let data = try await MotionArtworkCache.shared.data(for: entry)
                coverName = entry.title.replacingOccurrences(of: #"[<>:"/\\|?*\x00-\x1f]"#, with: "_", options: .regularExpression)
                coverFile = LyssnaFile(data)
                exportingCover = true
            } catch {
                showArtworkError(error)
            }
        }
    }

    private func playTrack(_ uri: String) {
        if session.playback.playTrack?(uri) != true {
            prompt = LyssnaPrompt(title: "Couldn’t play track", message: "Spotify couldn’t start playback for this animated cover.")
        }
    }

    private func showArtworkError(_ error: any Error) {
        prompt = LyssnaPrompt(title: "Animated cover", message: error.localizedDescription)
    }
}
