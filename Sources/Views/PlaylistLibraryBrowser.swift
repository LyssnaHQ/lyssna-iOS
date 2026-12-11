import SwiftUI

struct PlaylistLibraryBrowser: View {
    let playback: Playback
    let select: (String) -> Void
    @State private var folders = [PlaylistLibraryEntry]()
    @State private var entries = [PlaylistLibraryEntry]()
    @State private var pending: UUID?
    @State private var notice: String?
    @State private var djPlaylist: PlaylistLibraryEntry?
    @AppStorage(PlaylistLibraryEntry.showArtworkKey) private var showArtwork = true
    @AppStorage(PlaylistLibraryPins.key) private var storedPins = ""

    private var pins: Set<String> { PlaylistLibraryPins.decode(storedPins) }
    private var orderedEntries: [PlaylistLibraryEntry] {
        entries.filter { pins.contains($0.uri) } + entries.filter { !pins.contains($0.uri) }
    }

    var body: some View {
        LyssnaList {
            LyssnaSection {
                Toggle("Show playlist covers", isOn: $showArtwork)
                if !folders.isEmpty {
                    Button("Back to \(folders.dropLast().last?.title ?? "Your Library")", systemImage: "chevron.left") {
                        folders.removeLast()
                        read()
                    }
                }
            }
            LyssnaSection(folders.last?.title ?? "Your Library") {
                if pending != nil { ProgressView("Loading playlists") }
                if let notice { Text(notice).foregroundStyle(.secondary) }
                ForEach(orderedEntries) { entry in row(entry) }
            }
        }
        .lyssnaPage("Browse playlists")
        .sheet(item: $djPlaylist) { entry in DJPromptScreen(playback: playback, playlist: entry.uri) }
        .task { read() }
        .task(id: pending) {
            guard let request = pending else { return }
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled, request == pending {
                pending = nil
                notice = "Spotify didn’t finish loading this folder."
            }
        }
    }

    private func row(_ entry: PlaylistLibraryEntry) -> some View {
        Button {
            if entry.isFolder {
                guard folders.count < 12, !folders.contains(where: { $0.id == entry.id }) else { return }
                folders.append(entry)
                read()
            } else {
                select(entry.uri)
            }
        } label: {
            HStack(spacing: 12) {
                if showArtwork, let image = entry.artwork {
                    AsyncImage(url: image) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { Image(systemName: "music.note.list") }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(.rect(cornerRadius: 5))
                    .accessibilityHidden(true)
                } else {
                    Image(systemName: entry.isFolder ? "folder" : "music.note.list").accessibilityHidden(true)
                }
                Text(entry.title)
                Spacer()
                if pins.contains(entry.uri) { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                if entry.isFolder { Image(systemName: "chevron.right").accessibilityHidden(true) }
            }
        }
        .contextMenu {
            if entry.isFolder {
                let pinned = pins.contains(entry.uri)
                Button(pinned ? "Unpin folder" : "Pin folder", systemImage: pinned ? "pin.slash" : "pin") {
                    var updated = pins
                    if pinned { updated.remove(entry.uri) }
                    else { updated.insert(entry.uri) }
                    storedPins = updated.sorted().joined(separator: "\n")
                    PlaylistLibraryPins.remember([entry])
                }
            } else if DJPlaylist.contains(entry.uri), playback.startDJPlaylist != nil {
                Button("Ask DJ", systemImage: "waveform") { djPlaylist = entry }
            }
        }
    }

    private func read() {
        let uri = folders.last?.uri ?? PlaylistLibraryEntry.libraryURI
        let request = UUID()
        pending = request
        entries.removeAll()
        notice = nil
        if playback.loadPlaylistLibrary?(uri, { result in
            guard pending == request else { return }
            pending = nil
            var seen = Set<String>()
            entries = result.filter { seen.insert($0.id).inserted }
            PlaylistLibraryPins.remember(entries)
            if entries.isEmpty { notice = "Spotify returned no playlists or folders here." }
        }) != true {
            pending = nil
            notice = "Spotify’s library browser is unavailable."
        }
    }
}
