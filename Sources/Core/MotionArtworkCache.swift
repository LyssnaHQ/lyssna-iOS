import CryptoKit
import Foundation

actor MotionArtworkCache {
    static let shared = MotionArtworkCache()
    private static let maximumClipBytes = 48 * 1_024 * 1_024
    private static let budget = 256 * 1_024 * 1_024
    private let folder = URL.cachesDirectory.appending(path: "Lyssna/AnimatedCovers", directoryHint: .isDirectory)
    private var pending = [String: Task<URL?, Never>]()
    private let session: URLSession

    struct Entry: Codable, Identifiable, Sendable {
        let id: String
        let title: String
        let bytes: Int
        var trackURI: String?
        var usedAt: Date
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }

    func cached(for song: Song, touch: Bool = true) -> URL? {
        var entries = index()
        let keys = [Self.key(song), Self.legacyKey(song)]
        guard let id = keys.first(where: { entries[$0] != nil && FileManager.default.fileExists(atPath: file($0).path) }),
              var entry = entries[id] else { return nil }
        let track = song.spotifyID == nil ? nil : song.uri
        if touch && (Date().timeIntervalSince(entry.usedAt) > 60 || (entry.trackURI == nil && track != nil)) {
            entry.usedAt = Date()
            entry.trackURI = entry.trackURI ?? track
            entries[id] = entry
            try? write(entries)
        }
        return file(id)
    }

    func save(_ url: URL, for song: Song) async -> URL? {
        guard Self.isAllowed(url) else { return nil }
        if let hit = cached(for: song) { return hit }
        let id = Self.key(song)
        if let request = pending[id] { return await request.value }
        guard pending.count < 2 else { return nil }
        let title = song.album.stripped.isEmpty ? song.displayName : song.album
        let trackURI = song.spotifyID == nil ? nil : song.uri
        let request = Task { try? await self.download(url, id: id, title: title, trackURI: trackURI) }
        pending[id] = request
        let saved = await request.value
        pending[id] = nil
        return saved
    }

    func entries() -> [Entry] {
        index().values.filter { FileManager.default.fileExists(atPath: file($0.id).path) }
            .sorted { $0.usedAt > $1.usedAt }
    }

    func cachedFile(for entry: Entry) -> URL? {
        guard entry.id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil,
              FileManager.default.fileExists(atPath: file(entry.id).path) else { return nil }
        return file(entry.id)
    }

    func data(for entry: Entry) throws -> Data {
        guard let url = cachedFile(for: entry) else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    func remove(_ id: String) throws {
        guard id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil else { return }
        pending[id]?.cancel()
        let url = file(id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        var entries = index()
        entries[id] = nil
        if FileManager.default.fileExists(atPath: folder.path) { try write(entries) }
    }

    func clear() throws {
        for request in pending.values { request.cancel() }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func download(_ source: URL, id: String, title: String, trackURI: String?) async throws -> URL? {
        let (stream, response) = try await session.bytes(from: source)
        defer { stream.task.cancel() }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.expectedContentLength <= Int64(Self.maximumClipBytes) else { return nil }
        try Task.checkCancellation()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = Date().addingTimeInterval(-3_600)
        let contents = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in contents where item.pathExtension == "part" {
            if let date = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < stale {
                try? fm.removeItem(at: item)
            }
        }
        let temporary = folder.appending(path: UUID().uuidString + ".part")
        defer { try? fm.removeItem(at: temporary) }
        try Data().write(to: temporary, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        var buffer = Data(capacity: 65_536)
        var header = Data()
        var bytes = 0
        for try await byte in stream {
            bytes += 1
            guard bytes <= Self.maximumClipBytes else { return nil }
            if header.count < 8 { header.append(byte) }
            buffer.append(byte)
            if buffer.count == 65_536 {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        guard header.dropFirst(4).elementsEqual("ftyp".utf8),
              response.expectedContentLength < 0 || Int64(bytes) == response.expectedContentLength else { return nil }
        try handle.write(contentsOf: buffer)
        try Task.checkCancellation()

        let destination = file(id)
        var entries = index().filter { fm.fileExists(atPath: file($0.key).path) }
        let stored = Set(entries.keys.map { $0 + ".mp4" })
        for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where item.pathExtension == "mp4" && !stored.contains(item.lastPathComponent) {
            try? fm.removeItem(at: item)
        }
        try fm.moveItem(at: temporary, to: destination)
        var size = bytes + entries.values.reduce(0) { $0 + $1.bytes }
        for old in entries.values.sorted(by: { $0.usedAt < $1.usedAt }) where size > Self.budget {
            do {
                try fm.removeItem(at: file(old.id))
                entries[old.id] = nil
                size -= old.bytes
            } catch { continue }
        }
        guard size <= Self.budget else {
            try fm.removeItem(at: destination)
            return nil
        }
        entries[id] = Entry(id: id, title: title.isEmpty ? "Animated cover" : title, bytes: bytes, trackURI: trackURI, usedAt: Date())
        do { try write(entries) }
        catch {
            try? fm.removeItem(at: destination)
            throw error
        }
        return destination
    }

    private static func key(_ song: Song) -> String {
        if let album = song.albumURI, album.spotifyCatalogLink(kind: "album") != nil { return hash(album) }
        return legacyKey(song)
    }

    private static func legacyKey(_ song: Song) -> String {
        let upc = song.upc?.stripped ?? ""
        return hash(upc.isEmpty ? song.uri : "upc:\(upc)")
    }

    private static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func isAllowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "mvod.itunes.apple.com" &&
            url.user == nil && url.password == nil && url.port == nil && url.pathExtension.lowercased() == "mp4"
    }

    private func file(_ id: String) -> URL { folder.appending(path: id + ".mp4") }
    private var indexFile: URL { folder.appending(path: "index.json") }

    private func index() -> [String: Entry] {
        guard let data = try? Data(contentsOf: indexFile),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return decoded.filter { $0.key == $0.value.id && $0.key.wholeMatch(of: #/[a-f0-9]{64}/#) != nil &&
            (1...Self.maximumClipBytes).contains($0.value.bytes) }
    }

    private func write(_ entries: [String: Entry]) throws {
        try JSONEncoder().encode(entries).write(to: indexFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
