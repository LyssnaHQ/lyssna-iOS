import SwiftUI

struct PlaylistOrderScreen: View {
    let session: LyssnaSession
    var initialPlaylist: String? = nil
    var initialLocalTrack: String? = nil
    var onClose: (() -> Void)? = nil
    @State private var address = ""
    @State private var source: String?
    @State private var original = [PlaylistTrack]()
    @State private var ordered = [PlaylistTrack]()
    @State private var loadID: UUID?
    @State private var notice: String?
    @State private var listeningNote: String?
    @State private var browsingLibrary = false
    @State private var askingDJ = false
    @State private var localCopy: CopyRequest?

    private var playback: Playback { session.playback }

    private struct CopyRequest: Equatable {
        let playlist: String
        let index: Int
        let order: [PlaylistTrack]
    }

    private var djPlaylist: String? {
        PlaylistTrack.playlistURI(address).flatMap { DJPlaylist.contains($0) ? $0 : nil }
    }

    private var pageTitle: String {
        if initialLocalTrack != nil { return "Verified local copy" }
        return initialPlaylist == nil ? "Playlist order" : "Random order"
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
                    if localCopy != nil { ProgressView("Checking for a local copy") }
                }
                LyssnaSection("Tracks") {
                    ForEach(ordered.indices, id: \.self) { index in
                        let track = ordered[index]
                        Button { play(from: index) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(track.title.isEmpty ? track.uri : track.title)
                                if !track.artist.isEmpty { Text(track.artist).font(.caption).foregroundStyle(.secondary) }
                                if let count = track.listenCount {
                                    Text(count == 1 ? "1 listen" : "\(count.formatted()) listens")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .contextMenu {
                            let song = Song(uri: track.uri, title: track.title, artist: track.artist)
                            if let url = song.link {
                                Button("Play local copy in this order", systemImage: "iphone") {
                                    guard let source, ordered.indices.contains(index), ordered[index] == track else { return }
                                    localCopy = CopyRequest(playlist: source, index: index, order: ordered)
                                }
                                .disabled(localCopy != nil || loadID != nil)
                                ShareLink(item: url, subject: Text(song.displayName)) {
                                    Label("Share clean link", systemImage: "square.and.arrow.up")
                                }
                            }
                            if let reason = track.listeningNote {
                                Button("Why this track?", systemImage: "info.circle") { listeningNote = reason }
                            }
                            TrackCopyActions(song: song)
                        }
                    }
                }
            }
        }
        .lyssnaPage(pageTitle, close: onClose)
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
                load(initialPlaylist, localTrack: initialLocalTrack)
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
        .task(id: localCopy) {
            guard let request = localCopy else { return }
            defer { if localCopy == request { localCopy = nil } }
            await playLocalCopy(request)
        }
        .lyssnaNotice("Playlist order", message: $notice)
        .lyssnaNotice("Why this track?", message: $listeningNote)
    }

    private func load(_ value: String, localTrack: String? = nil) {
        guard loadID == nil, let uri = PlaylistTrack.playlistURI(value) else { return }
        let request = UUID()
        localCopy = nil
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
            ordered = localTrack == nil ? tracks.shuffled() : tracks
            if let localTrack {
                let matches = tracks.indices.filter { tracks[$0].uri == localTrack }
                if matches.count == 1, let index = matches.first {
                    localCopy = CopyRequest(playlist: uri, index: index, order: tracks)
                } else {
                    notice = "Spotify didn’t return a unique playlist row for this track."
                }
            }
        }) != true {
            loadID = nil
            notice = "Spotify’s playlist reader is unavailable. Open a playlist in Spotify and try again."
        }
    }

    private func play(from index: Int) {
        guard let source, ordered.indices.contains(index) else { return }
        localCopy = nil
        if playback.playPlaylist?(source, ordered, index, false) != true {
            notice = "Spotify couldn’t start playback in this order."
        }
    }

    private func playLocalCopy(_ request: CopyRequest) async {
        guard let read = playback.loadPlaylist else { return }
        let files: [PlaylistTrack] = await withCheckedContinuation { continuation in
            if !read("spotify:local-files", { continuation.resume(returning: $0) }) {
                continuation.resume(returning: [])
            }
        }
        guard !Task.isCancelled, localCopy == request else { return }
        guard !files.isEmpty else {
            notice = "Spotify didn’t return any Local Files."
            return
        }
        do {
            let track = request.order[request.index]
            let copy = try await LocalRecordingMatch.playlistCopy(of: track, from: files, service: session.service)
            guard !Task.isCancelled, localCopy == request, source == request.playlist, ordered == request.order else { return }
            guard let copy else {
                notice = "No single local copy with a confirmed recording match was found."
                return
            }
            var order = request.order
            order[request.index] = copy
            if playback.playPlaylist?(request.playlist, order, request.index, initialLocalTrack != nil) != true {
                notice = "Spotify couldn’t start this order with the local copy."
            } else if initialLocalTrack != nil {
                onClose?()
            }
        } catch {
            if !Task.isCancelled, localCopy == request { notice = error.localizedDescription }
        }
    }
}
