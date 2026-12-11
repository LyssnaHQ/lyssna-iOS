import SwiftUI

struct PlaylistOrderScreen: View {
    let playback: Playback
    var initialPlaylist: String? = nil
    var onClose: (() -> Void)? = nil
    @State private var address = ""
    @State private var source: String?
    @State private var original = [PlaylistTrack]()
    @State private var ordered = [PlaylistTrack]()
    @State private var loadID: UUID?
    @State private var notice: String?
    @State private var browsingLibrary = false
    @State private var askingDJ = false

    private var djPlaylist: String? {
        PlaylistTrack.playlistURI(address).flatMap { DJPlaylist.contains($0) ? $0 : nil }
    }

    var body: some View {
        LyssnaList {
            LyssnaSection("Spotify playlist") {
                Button("Browse your library", systemImage: "folder") { browsingLibrary = true }
                    .disabled(loadID != nil)
                TextField("Spotify playlist link or URI", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { load(address) }
                Button("Load playlist", systemImage: "music.note.list") { load(address) }
                    .disabled(PlaylistTrack.playlistURI(address) == nil || loadID != nil)
                if djPlaylist != nil, playback.startDJPlaylist != nil {
                    Button("Ask DJ", systemImage: "waveform") { askingDJ = true }
                }
                if let current = playback.playlistURI {
                    Button("Load current playlist") { load(current) }.disabled(loadID != nil)
                }
                if loadID != nil { ProgressView("Loading playlist") }
            }
            if !ordered.isEmpty {
                LyssnaSection("Order") {
                    Button("Randomize order", systemImage: "shuffle") { ordered.shuffle() }
                    Button("Restore original order", systemImage: "arrow.counterclockwise") { ordered = original }
                        .disabled(ordered == original)
                    Button("Play this order", systemImage: "play.fill") { play(from: 0) }
                }
                LyssnaSection("Tracks") {
                    ForEach(ordered.indices, id: \.self) { index in
                        let track = ordered[index]
                        Button { play(from: index) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title.isEmpty ? track.uri : track.title)
                                if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .contextMenu {
                            let song = Song(uri: track.uri, title: track.title, artist: track.artist)
                            if let url = song.link {
                                ShareLink(item: url, subject: Text(song.displayName)) {
                                    Label("Share clean link", systemImage: "square.and.arrow.up")
                                }
                            }
                            TrackCopyActions(song: song)
                        }
                    }
                }
            }
        }
        .lyssnaPage(initialPlaylist == nil ? "Playlist order" : "Random order", close: onClose)
        .sheet(isPresented: $askingDJ) {
            if let djPlaylist { DJPromptScreen(playback: playback, playlist: djPlaylist) }
        }
        .sheet(isPresented: $browsingLibrary) {
            NavigationStack {
                PlaylistLibraryBrowser(playback: playback) { uri in
                    browsingLibrary = false
                    load(uri)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { browsingLibrary = false }
                    }
                }
            }
        }
        .onAppear {
            guard address.isEmpty else { return }
            if let initialPlaylist {
                address = initialPlaylist
                load(initialPlaylist)
            } else if let current = playback.playlistURI {
                address = current
            }
        }
        .task(id: loadID) {
            guard let request = loadID else { return }
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, loadID == request else { return }
            loadID = nil
            notice = "Spotify didn’t finish loading this playlist."
        }
        .lyssnaNotice("Playlist order", message: $notice)
    }

    private func load(_ value: String) {
        guard loadID == nil, let uri = PlaylistTrack.playlistURI(value) else { return }
        let request = UUID()
        loadID = request
        if playback.loadPlaylist?(uri, { tracks in
            guard loadID == request else { return }
            loadID = nil
            guard !tracks.isEmpty else {
                notice = "Spotify returned no playable tracks for this playlist."
                return
            }
            address = uri
            source = uri
            original = tracks
            ordered = tracks.shuffled()
        }) != true {
            loadID = nil
            notice = "Spotify’s playlist reader is unavailable. Open a playlist in Spotify and try again."
        }
    }

    private func play(from index: Int) {
        guard let source, ordered.indices.contains(index) else { return }
        if playback.playPlaylist?(source, ordered, index) != true {
            notice = "Spotify couldn’t start playback in this order."
        }
    }
}
