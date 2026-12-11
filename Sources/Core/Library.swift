import Combine
import CryptoKit
import Foundation

enum ImportScope: String, CaseIterable, Codable, Identifiable {
    case temporary, session, persistent

    var id: Self { self }

    var title: String {
        switch self {
        case .temporary: return "Temporary"
        case .session: return "This session"
        case .persistent: return "Keep on device"
        }
    }
}

struct SavedLyrics: Codable, Equatable, Identifiable {
    var name: String
    var song: Song
    var document: LyricDocument
    var updatedAt: Date
    var original: Data?

    var id: String { song.uri }

    var filename: String {
        let extensionName = URL(fileURLWithPath: name).pathExtension.lowercased()
        if original != nil, ["ttml", "xml", "json"].contains(extensionName) || TimedLyricFormat(rawValue: extensionName) != nil {
            return name
        }
        let title = song.displayName.replacingOccurrences(of: #"[<>:"/\\|?*\x00-\x1f]"#, with: "_", options: .regularExpression)
        return (title.stripped.isEmpty ? "Lyrics" : title) + ".ttml"
    }

    var fileData: Data { original ?? Data(LyricFiles.ttml(document, song: song).utf8) }

    fileprivate var desktopJSON: String? {
        guard filename.lowercased().hasSuffix(".json"), let original else { return nil }
        return String(data: original, encoding: .utf8)
    }

    fileprivate var transferText: (kind: String, text: String) {
        if filename.lowercased().hasSuffix(".lrc"), let original, let text = String(data: original, encoding: .utf8) {
            return ("lrc", text)
        }
        if document.instrumental, let desktopJSON { return ("json", desktopJSON) }
        return ("ttml", LyricFiles.desktopTTML(document, song: song))
    }
}

struct LyricDraft: Codable, Equatable, Identifiable {
    let id: UUID
    let document: LyricDocument
    let updatedAt: Date
}

struct CreatorDraftSong: Identifiable, Sendable {
    let id: String
    let song: Song?
    let title: String
    let updatedAt: Date
}

private struct CreatorDraftFile: Codable, Equatable {
    var song: Song?
    var current: LyricDraft
    var versions: [LyricDraft]

    var drafts: [LyricDraft] { [current] + versions.filter { $0.id != current.id } }

    static func decode(_ data: Data) throws -> Self? {
        let decoder = JSONDecoder()
        if let file = try? decoder.decode(Self.self, from: data) { return file }
        let drafts = try decoder.decode([LyricDraft].self, from: data)
        return drafts.first.map { Self(current: $0, versions: Array(drafts.dropFirst())) }
    }
}

struct BulkImportIssue: Identifiable {
    let id = UUID()
    let name: String
    let reason: String
    let file: URL?
    var query = ""

    init(name: String, reason: String, file: URL? = nil) {
        self.name = name
        self.reason = reason
        self.file = file
    }
}

struct BulkImportResult {
    var imported = 0
    var issues = [BulkImportIssue]()
}

private enum LibraryError: LocalizedError {
    case unknownTrack
    case invalidSpotifyTrack
    case invalidTransfer
    case largeTransfer
    case tooManySongs
    case unsupportedLyrics
    case duplicateTrack
    case unreadableStorage

    var errorDescription: String? {
        switch self {
        case .unknownTrack: return "Could not match this file to a Spotify track."
        case .invalidSpotifyTrack: return "Enter a Spotify track link, URI, or ID."
        case .invalidTransfer: return "Choose a supported Lyssna settings export (version 1)."
        case .largeTransfer: return "Lyssna settings exports must be under 100 MB."
        case .tooManySongs: return "The library supports up to 10,000 saved songs."
        case .unsupportedLyrics: return "Choose TTML, XML, LRC, or Lyssna for Windows JSON lyrics."
        case .duplicateTrack: return "Another file in this import already matched the song."
        case .unreadableStorage: return "Lyssna could not read the lyrics library stored on this device."
        }
    }
}

@MainActor
final class LyricLibrary: ObservableObject {
    static let shared = LyricLibrary()
    static let transferLimit = 100 * 1_024 * 1_024

    @Published private(set) var saved = [SavedLyrics]()
    @Published private(set) var revision: UInt = 0
    private(set) var storageProblem: String?

    private static let maximumSongs = 10_000
    private let directory: URL
    private let storageURL: URL
    private var persistent: [String: SavedLyrics]
    private var session = [String: LyricDocument]()
    private var temporary: (id: String, document: LyricDocument)?
    private var draftCache = [String: CreatorDraftFile]()

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Lyssna", directoryHint: .isDirectory)) {
        self.directory = directory
        storageURL = directory.appending(path: "lyrics-v1.json")
        if FileManager.default.fileExists(atPath: storageURL.path) {
            do {
                let data = try Data(contentsOf: storageURL)
                persistent = try JSONDecoder().decode([String: SavedLyrics].self, from: data)
                storageProblem = nil
            } catch {
                persistent = [:]
                storageProblem = LibraryError.unreadableStorage.localizedDescription
            }
        } else {
            persistent = [:]
            storageProblem = nil
        }
        saved = sortedSaved(persistent)
    }

    func document(for song: Song) -> LyricDocument? {
        if let override = temporaryDocument(for: song) ?? session[song.uri] { return override }
        guard let entry = persistent[song.uri] else { return nil }
        let document = entry.document
        // Older imports kept the source file but omitted the backing-vocal relationship.
        guard document.lines.contains(where: { $0.backing && $0.backingFor == nil }),
              ["ttml", "xml"].contains(URL(fileURLWithPath: entry.filename).pathExtension.lowercased()),
              let original = entry.original,
              let restored = try? LyricFiles.parse(original, duration: song.duration),
              restored.lines.contains(where: { $0.backingFor != nil }) else { return document }
        var grouped = document
        grouped.lines = restored.lines
        return grouped
    }

    func resetStoredLyricsAndAudio() throws {
        let manager = FileManager.default
        let original = [storageURL, directory.appending(path: "Drafts", directoryHint: .isDirectory),
                        directory.appending(path: "ReviewCorrections", directoryHint: .isDirectory),
                        directory.appending(path: "Recordings", directoryHint: .isDirectory),
                        directory.appending(path: "Wrapped", directoryHint: .isDirectory)]
            .filter { manager.fileExists(atPath: $0.path) }
        let staging = directory.appending(path: ".reset-\(UUID().uuidString)", directoryHint: .isDirectory)
        if !original.isEmpty {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            var moved = [URL]()
            do {
                for item in original {
                    try manager.moveItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
                    moved.append(item)
                }
            } catch {
                for item in moved {
                    try? manager.moveItem(at: staging.appendingPathComponent(item.lastPathComponent), to: item)
                }
                if (try? manager.contentsOfDirectory(atPath: staging.path).isEmpty) == true {
                    try? manager.removeItem(at: staging)
                }
                throw error
            }
        }
        persistent.removeAll()
        session.removeAll()
        temporary = nil
        draftCache.removeAll()
        storageProblem = nil
        saved = []
        revision &+= 1
        if !original.isEmpty { try manager.removeItem(at: staging) }
    }

    func temporaryDocument(for song: Song) -> LyricDocument? {
        guard temporary?.id == song.uri else { return nil }
        return temporary?.document
    }

    func isTemporary(_ song: Song) -> Bool { temporaryDocument(for: song) != nil }

    func trackChanged(to song: Song?) {
        guard let temporary, temporary.id != song?.uri else { return }
        self.temporary = nil
        revision &+= 1
    }

    func reload(_ song: Song) {
        guard isTemporary(song) else { return }
        temporary = nil
        revision &+= 1
    }

    func loadFile(_ url: URL, for song: Song, scope: ImportScope) throws {
        let data = try Self.readFile(url, byteLimit: LyricFiles.byteLimit)
        try load(data, name: url.lastPathComponent, for: song, scope: scope)
    }

    func load(_ data: Data, name: String, for song: Song, scope: ImportScope) throws {
        let document = try LyricFiles.parse(data, duration: song.duration, filename: name)
        switch scope {
        case .temporary:
            temporary = (song.uri, document)
            revision &+= 1
        case .session:
            session[song.uri] = document
            if isTemporary(song) { temporary = nil }
            revision &+= 1
        case .persistent:
            try store([entry(for: song, document: document, name: name, original: data)])
        }
    }

    func saveLyrics(_ document: LyricDocument, for song: Song, name: String = "Creator") throws {
        guard document.usable else { throw LyricFileError.noLyrics }
        try store([entry(for: song, document: document, name: name)])
    }

    func preview(_ document: LyricDocument, for song: Song) throws {
        guard document.usable else { throw LyricFileError.noLyrics }
        temporary = (song.uri, document)
        revision &+= 1
    }

    func remove(_ id: String) throws {
        guard persistent[id] != nil else { return }
        var changed = persistent
        changed.removeValue(forKey: id)
        try commit(changed)
        revision &+= 1
    }

    func saveDraft(_ document: LyricDocument, for song: Song, checkpoint: Bool = false) throws {
        let id = Self.draftID(song.uri)
        let existing = try readDraftFile(id)
        let now = Date()
        let current = existing.map(\.current).flatMap { $0.document == document ? $0 : nil } ??
            LyricDraft(id: UUID(), document: document, updatedAt: now)
        var file = CreatorDraftFile(song: song, current: current, versions: existing?.versions ?? [])
        let due = file.versions.first.map { now.timeIntervalSince($0.updatedAt) >= 600 } ?? true
        if (checkpoint || due), file.versions.first?.document != document {
            file.versions.insert(current, at: 0)
            file.versions = Array(file.versions.prefix(10))
        }
        if existing != file { try writeDraftFile(file, id: id) }
    }

    func drafts(for song: Song) -> [LyricDraft] { (try? readDraftFile(Self.draftID(song.uri)))?.drafts ?? [] }

    func drafts(for entry: CreatorDraftSong) throws -> [LyricDraft] { try readDraftFile(entry.id)?.drafts ?? [] }

    func savedDraftSongs(knownSongs: [Song]) async throws -> [CreatorDraftSong] {
        let folder = draftFolder
        let knownSongs = knownSongs + saved.map(\.song)
        let scan = Task.detached(priority: .userInitiated) {
            try Self.scanDraftSongs(in: folder, knownSongs: knownSongs)
        }
        return try await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    func creatorBeat(for song: Song) -> CreatorBeat? {
        let url = draftURL(for: song).deletingPathExtension().appendingPathExtension("beat")
        guard let data = try? Data(contentsOf: url), let beat = try? JSONDecoder().decode(CreatorBeat.self, from: data),
              CreatorBeat.range.contains(beat.bpm), beat.anchor.isFinite else { return nil }
        return beat
    }

    func saveCreatorBeat(_ beat: CreatorBeat?, for song: Song) throws {
        let url = draftURL(for: song).deletingPathExtension().appendingPathExtension("beat")
        if let beat {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(beat).write(to: url, options: .atomic)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func removeDraft(_ id: UUID, for entry: CreatorDraftSong) throws {
        guard var file = try readDraftFile(entry.id) else { return }
        file.versions.removeAll { $0.id == id }
        if file.current.id == id {
            guard let fallback = file.versions.first else { return try removeDrafts(for: entry) }
            file.current = fallback
        }
        try writeDraftFile(file, id: entry.id)
    }

    func removeDrafts(for entry: CreatorDraftSong) throws {
        let url = draftFolder.appending(path: entry.id + ".json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        draftCache[entry.id] = nil
    }

    func importFiles(_ files: [URL], matching songs: [Song],
                     resolveISRC: (String) async -> Song?) async throws -> BulkImportResult {
        var entries = [SavedLyrics]()
        var seen = Set<String>()
        var result = BulkImportResult()
        var candidateIDs = Set<String>()
        var attempted = Set<String>()
        var resolved = [String: Song]()
        let candidates = songs.filter { candidateIDs.insert($0.uri).inserted }
        for url in files {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            do {
                let data = try Self.readFile(url, byteLimit: LyricFiles.byteLimit)
                let document = try LyricFiles.parse(data, filename: name)
                var song = match(document, filename: name, candidates: candidates)
                if song == nil, let code = document.isrc?.normalizedISRC {
                    if attempted.insert(code).inserted { resolved[code] = await resolveISRC(code) }
                    try Task.checkCancellation()
                    song = resolved[code]
                }
                guard let song else {
                    var issue = BulkImportIssue(name: name, reason: LibraryError.unknownTrack.localizedDescription, file: url)
                    let artistAndTitle = [document.title, document.artist].compactMap { $0?.stripped }.joined(separator: " ").stripped
                    issue.query = artistAndTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : artistAndTitle
                    result.issues.append(issue)
                    continue
                }
                guard seen.insert(song.uri).inserted else { throw LibraryError.duplicateTrack }
                entries.append(entry(for: song, document: document, name: name, original: data))
            } catch {
                result.issues.append(BulkImportIssue(name: name, reason: error.localizedDescription))
            }
        }
        try Task.checkCancellation()
        try store(entries)
        result.imported = entries.count
        return result
    }

    func assign(_ file: URL, to track: String, candidates: [Song] = []) throws {
        guard let uri = track.spotifyTrackURI else { throw LibraryError.invalidSpotifyTrack }
        let known = candidates.first { $0.uri == uri } ?? persistent[uri]?.song
        try assign(file, targets: [(uri, known)])
    }

    func assign(_ file: URL, to tracks: [Song]) throws {
        var seen = Set<String>()
        let targets = tracks.filter { $0.spotifyID != nil && seen.insert($0.uri).inserted }
        guard !targets.isEmpty else { throw LibraryError.invalidSpotifyTrack }
        try assign(file, targets: targets.map { ($0.uri, Optional($0)) })
    }

    private func assign(_ file: URL, targets: [(uri: String, song: Song?)]) throws {
        let data = try Self.readFile(file, byteLimit: LyricFiles.byteLimit)
        let name = file.lastPathComponent
        let entries = try targets.map { target in
            let document = try LyricFiles.parse(data, duration: target.song?.duration ?? 0, filename: name)
            let song = target.song ?? inferredSong(uri: target.uri, document: document, filename: name)
            return entry(for: song, document: document, name: name, original: data)
        }
        try store(entries)
    }

    func transferData(settings: LyssnaSettings) throws -> Data {
        var settings = settings
        settings.normalize()
        let native = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings))
        let tracks = try saved.map { entry -> [String: Any] in
            let export = entry.transferText
            guard export.text.utf8.count <= LyricFiles.byteLimit else { throw LyricFileError.tooLarge }
            var track: [String: Any] = ["uri": entry.id, "kind": export.kind, "text": export.text,
                                        "name": entry.song.title, "artists": entry.song.artist]
            if export.kind == "ttml", let json = entry.desktopJSON {
                guard json.utf8.count <= LyricFiles.byteLimit else { throw LyricFileError.tooLarge }
                track["iosLyricsJSON"] = json
            } else if export.kind == "ttml", entry.document.timing != .text, entry.document.offset != 0 {
                let native = LyricFiles.ttml(entry.document, song: entry.song)
                guard native.utf8.count <= LyricFiles.byteLimit else { throw LyricFileError.tooLarge }
                track["iosTTML"] = native
            }
            if let artwork = entry.song.artwork { track["image"] = artwork.absoluteString }
            return track
        }
        let export: [String: Any] = [
            "format": "lyssna-settings", "version": 1, "source": "standalone",
            "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "standalone": ["settings": DesktopPreferences.export(settings)],
            "ios": native, "lyrics": tracks
        ]
        let data = try JSONSerialization.data(withJSONObject: export, options: [.prettyPrinted, .sortedKeys])
        guard data.count <= Self.transferLimit else { throw LibraryError.largeTransfer }
        return data
    }

    func importTransfer(_ data: Data, into preferences: LyssnaPreferences, matching songs: [Song] = []) throws -> BulkImportResult {
        guard data.count <= Self.transferLimit else { throw LibraryError.largeTransfer }
        guard let export = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              export["format"] as? String == "lyssna-settings", export["version"] as? Int == 1,
              let source = export["source"] as? String, source == "standalone" || source == "plugin",
              let items = export["lyrics"] as? [[String: Any]], items.count <= Self.maximumSongs else {
            throw LibraryError.invalidTransfer
        }
        let standalone = (export["standalone"] as? [String: Any])?["settings"] as? [String: Any]
        let plugin = source == "plugin" ? export["plugin"] as? [String: Any] : nil
        guard source == "plugin" ? plugin != nil : standalone != nil else { throw LibraryError.invalidTransfer }

        let nativeSettings = export["ios"] as? [String: Any]
        var newSettings: LyssnaSettings
        if let native = nativeSettings {
            newSettings = try JSONDecoder().decode(LyssnaSettings.self, from: JSONSerialization.data(withJSONObject: native))
        } else {
            newSettings = DesktopPreferences.update(preferences.values, standalone: standalone ?? [:], plugin: plugin)
        }
        if !preferences.fonts.contains(newSettings.font) { newSettings.font = .inter }
        if !preferences.fonts.contains(newSettings.interfaceFont) { newSettings.interfaceFont = .metropolis }

        var entries = [SavedLyrics]()
        var seen = Set<String>()
        var result = BulkImportResult()
        let knownKeys = transferTrackKeys(songs)
        for item in items {
            let name = (item["name"] as? String).flatMap { $0.stripped.isEmpty ? nil : $0 } ?? item["uri"] as? String ?? "Lyrics"
            do {
                let uriValue = item["uri"] as? String ?? ""
                let linkedURI = uriValue.isEmpty ? ((item["key"] as? String).flatMap { knownKeys[$0] }) : association(uriValue)
                guard let uri = linkedURI else { throw LibraryError.unknownTrack }
                guard !seen.contains(uri) else { throw LibraryError.duplicateTrack }
                guard let kind = item["kind"] as? String, ["ttml", "lrc", "json"].contains(kind),
                      let text = item["text"] as? String else { throw LibraryError.unsupportedLyrics }
                let nativeText = kind == "ttml" && nativeSettings != nil ? item["iosTTML"] as? String : nil
                let nativeData = nativeText.map { Data($0.utf8) }
                let original: Data
                let imported: LyricDocument
                let fileKind: String
                if kind == "ttml", nativeSettings != nil, let json = item["iosLyricsJSON"] as? String,
                   let native = try? DesktopLyrics.decode(Data(json.utf8), duration: 0, source: .local) {
                    original = Data(json.utf8)
                    imported = native
                    fileKind = "json"
                } else if let nativeData, let native = try? LyricFiles.parse(nativeData) {
                    original = nativeData
                    imported = native
                    fileKind = "ttml"
                } else {
                    original = Data(text.utf8)
                    imported = try kind == "json"
                        ? DesktopLyrics.decode(original, duration: 0, source: .local)
                        : LyricFiles.parse(original)
                    fileKind = kind
                }
                let artwork = (item["image"] as? String).flatMap(URL.init(string:)).flatMap { url in
                    url.scheme?.lowercased() == "https" ? url : nil
                }
                let known = songs.first { $0.uri == uri } ?? persistent[uri]?.song
                let title = (item["name"] as? String).flatMap { $0.stripped.isEmpty ? nil : $0 } ?? imported.title
                let song = Song(uri: uri, title: title ?? known?.title ?? uri,
                                artist: (item["artists"] as? String).flatMap { $0.stripped.isEmpty ? nil : $0 }
                                    ?? imported.artist ?? known?.artist ?? "", album: known?.album ?? "",
                                duration: known?.duration ?? 0, isrc: imported.isrc ?? known?.isrc, artwork: artwork ?? known?.artwork)
                seen.insert(uri)
                entries.append(entry(for: song, document: imported, name: name + "." + fileKind, original: original))
            } catch {
                result.issues.append(BulkImportIssue(name: name, reason: error.localizedDescription))
            }
        }
        try store(entries)
        preferences.values = newSettings
        result.imported = entries.count
        return result
    }

    private func transferTrackKeys(_ songs: [Song]) -> [String: String] {
        let uris = Set(songs.map(\.uri) + Array(persistent.keys))
        return uris.reduce(into: [:]) { keys, uri in
            guard let uri = association(uri) else { return }
            let digest = SHA256.hash(data: Data(uri.utf8)).map { String(format: "%02x", $0) }.joined()
            keys[digest] = uri
        }
    }

    static func readTransferFile(_ url: URL) throws -> Data {
        try readFile(url, byteLimit: transferLimit)
    }

    private static func readFile(_ url: URL, byteLimit: Int) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: byteLimit + 1) ?? Data()
        if data.count > byteLimit {
            if byteLimit == transferLimit { throw LibraryError.largeTransfer }
            throw LyricFileError.tooLarge
        }
        return data
    }

    private func entry(for song: Song, document: LyricDocument, name: String, original: Data? = nil) -> SavedLyrics {
        var document = document
        document.source = .local
        document.spotifyURI = song.spotifyID == nil ? document.spotifyURI : song.uri
        return SavedLyrics(name: URL(fileURLWithPath: name).lastPathComponent, song: song, document: document,
                           updatedAt: Date(), original: original)
    }

    private func association(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= 512, !value.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
        if let uri = value.spotifyTrackURI { return uri }
        return value.hasPrefix("spotify:local:") ? value : nil
    }

    private func match(_ document: LyricDocument, filename: String, candidates: [Song]) -> Song? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let inlineID = stem.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.isSpotifyTrackID && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }
        let fileURI = stem.spotifyTrackURI ?? (inlineID.count == 1 ? inlineID[0].spotifyTrackURI : nil)
        if let uri = document.spotifyURI.flatMap(association) ?? fileURI {
            return candidates.first(where: { $0.uri == uri }) ?? persistent[uri]?.song
                ?? inferredSong(uri: uri, document: document, filename: filename)
        }
        if let code = document.isrc?.replacingOccurrences(of: "-", with: "").uppercased() {
            let matches = candidates.filter { $0.recordingCode == code }
            if matches.count == 1 { return matches[0] }
        }

        func comparable(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0.isLetter || $0.isNumber }
        }
        let title = document.title.map(comparable)
        let artist = document.artist.map(comparable)
        let fromFilename = comparable(stem)
        let matches = candidates.filter { song in
            let name = comparable(song.title)
            let who = comparable(song.artist)
            if let title, !title.isEmpty, title == name, artist == nil || artist == who { return true }
            return !fromFilename.isEmpty && (fromFilename == name + who || fromFilename == who + name)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func inferredSong(uri: String, document: LyricDocument, filename: String) -> Song {
        let fallback = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let title = document.title?.stripped ?? ""
        return Song(uri: uri, title: title.isEmpty ? fallback : title, artist: document.artist ?? "", isrc: document.isrc)
    }

    private func store(_ entries: [SavedLyrics]) throws {
        guard !entries.isEmpty else { return }
        var changed = persistent
        for entry in entries { changed[entry.id] = entry }
        try commit(changed)
        for entry in entries {
            session.removeValue(forKey: entry.id)
            if temporary?.id == entry.id { temporary = nil }
        }
        revision &+= 1
    }

    private func commit(_ value: [String: SavedLyrics]) throws {
        guard storageProblem == nil else { throw LibraryError.unreadableStorage }
        guard value.count <= Self.maximumSongs else { throw LibraryError.tooManySongs }
        let data = try JSONEncoder().encode(value)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: storageURL, options: .atomic)
        persistent = value
        saved = sortedSaved(value)
    }

    private func sortedSaved(_ tracks: [String: SavedLyrics]) -> [SavedLyrics] {
        tracks.values.sorted { left, right in
            if left.updatedAt == right.updatedAt { return left.id < right.id }
            return left.updatedAt > right.updatedAt
        }
    }

    private var draftFolder: URL { directory.appending(path: "Drafts", directoryHint: .isDirectory) }

    private nonisolated static func draftID(_ uri: String) -> String {
        SHA256.hash(data: Data(uri.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func draftURL(for song: Song) -> URL {
        draftFolder.appending(path: Self.draftID(song.uri) + ".json")
    }

    private func readDraftFile(_ id: String) throws -> CreatorDraftFile? {
        if let cached = draftCache[id] { return cached }
        let url = draftFolder.appending(path: id + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let file = try CreatorDraftFile.decode(Data(contentsOf: url))
        draftCache[id] = file
        return file
    }

    private func writeDraftFile(_ file: CreatorDraftFile, id: String) throws {
        try FileManager.default.createDirectory(at: draftFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(file).write(to: draftFolder.appending(path: id + ".json"), options: .atomic)
        draftCache[id] = file
    }

    private nonisolated static func scanDraftSongs(in folder: URL, knownSongs: [Song]) throws -> [CreatorDraftSong] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let known = Dictionary(knownSongs.map { (draftID($0.uri), $0) }, uniquingKeysWith: { first, _ in first })
        var entries = [CreatorDraftSong]()
        for url in files where url.pathExtension == "json" {
            try Task.checkCancellation()
            let id = url.deletingPathExtension().lastPathComponent
            guard id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil, let data = try? Data(contentsOf: url),
                  let file = try? CreatorDraftFile.decode(data) else { continue }
            let document = file.current.document
            var song = known[id] ?? file.song.flatMap { draftID($0.uri) == id ? $0 : nil }
            if song == nil, let uri = document.spotifyURI, draftID(uri) == id, let title = document.title, !title.stripped.isEmpty {
                song = Song(uri: uri, title: title, artist: document.artist ?? "", isrc: document.isrc)
            }
            entries.append(CreatorDraftSong(id: id, song: song, title: song?.title ?? document.title ?? "Older draft",
                                            updatedAt: file.current.updatedAt))
        }
        return entries.sorted { $0.updatedAt > $1.updatedAt }
    }
}
