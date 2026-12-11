import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct CreatorRecordingExport: ViewModifier {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case wav, flac
        var id: Self { self }
        var title: String { rawValue.uppercased() }
    }

    struct Request: Equatable, Sendable {
        let take: CreatorTake
        let song: Song?
        let format: Format
    }

    private struct Ready: Identifiable {
        let url: URL
        var id: URL { url }
    }

    @Binding var request: Request?
    @State private var ready: Ready?
    @State private var directory: URL?
    @State private var notice: String?

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let current = request else { return }
                let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
                do {
                    let embedded = current.song.flatMap { LocalArtwork.shared.submissionPNG(for: $0) }
                    let process = Task.detached(priority: .userInitiated) {
                        try await CreatorRecordingEncoder.export(current, embeddedCover: embedded, to: folder)
                    }
                    let url = try await withTaskCancellationHandler {
                        try await process.value
                    } onCancel: {
                        process.cancel()
                    }
                    try Task.checkCancellation()
                    directory = folder
                    ready = Ready(url: url)
                } catch {
                    try? FileManager.default.removeItem(at: folder)
                    if !Task.isCancelled { notice = error.localizedDescription }
                }
                if request == current { request = nil }
            }
            .sheet(item: $ready, onDismiss: cleanup) { export in
                RecordingFilePicker(url: export.url)
            }
            .lyssnaNotice("Audio export", message: $notice)
    }

    private func cleanup() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }
}

struct CreatorRecordingExportMenu: View {
    let take: CreatorTake
    let song: Song?
    @Binding var request: CreatorRecordingExport.Request?

    var body: some View {
        Menu("Export audio", systemImage: "square.and.arrow.up") {
            ShareLink(item: take.url) { Label("Original M4A", systemImage: "waveform") }
            ForEach(CreatorRecordingExport.Format.allCases) { format in
                Button(format.title) { request = .init(take: take, song: song, format: format) }
            }
        }
        .disabled(request != nil)
    }
}

private struct RecordingFilePicker: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let dismiss: DismissAction

        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { dismiss() }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { dismiss() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

private enum CreatorRecordingEncoder {
    private struct Tag {
        let name: String
        let value: String
        var id3: String? = nil
        var riff: String? = nil
    }

    private struct Cover {
        let bytes: Data
        let width: Int
        let height: Int
        static let mime = "image/jpeg"
    }

    private static let artworkHTTP = LyricsHTTP()

    static func export(_ request: CreatorRecordingExport.Request, embeddedCover: Data?, to folder: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let title = request.song?.displayName.stripped ?? ""
        let stem = [title.isEmpty ? "Spotify recording" : title, clockText(request.take.offset)].joined(separator: " - ")
        let safeName = stem.replacingOccurrences(of: #"[<>:"/\\|?*\x00-\x1f]"#, with: "_", options: .regularExpression)
        let url = folder.appending(path: String(safeName.prefix(120)) + "." + request.format.rawValue)
        let raw = folder.appending(path: ".audio." + request.format.rawValue)
        try transcode(request.take.url, to: raw, format: request.format)
        defer { try? FileManager.default.removeItem(at: raw) }
        let cover = await artwork(embeddedCover, url: request.song?.artwork)
        try Task.checkCancellation()
        let tags = metadata(request)
        switch request.format {
        case .wav:
            try appendWAV(tags, cover: cover, to: raw)
            try FileManager.default.moveItem(at: raw, to: url)
        case .flac:
            try writeFLAC(tags, cover: cover, from: raw, to: url)
        }
        return url
    }

    private static func transcode(_ source: URL, to target: URL, format: CreatorRecordingExport.Format) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        let formatID = format == .wav ? kAudioFormatLinearPCM : kAudioFormatFLAC
        var settings: [String: Any] = [
            AVFormatIDKey: formatID,
            AVSampleRateKey: input.processingFormat.sampleRate,
            AVNumberOfChannelsKey: input.processingFormat.channelCount,
        ]
        if format == .wav {
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        } else {
            settings[AVEncoderBitDepthHintKey] = 24
        }
        guard input.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8_192) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let output = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try output.write(from: buffer)
        }
        guard output.length > 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func metadata(_ request: CreatorRecordingExport.Request) -> [Tag] {
        let song = request.song
        func tag(_ name: String, _ value: String?, _ id3: String? = nil, _ riff: String? = nil) -> Tag? {
            guard let value = value?.replacingOccurrences(of: "\0", with: "").stripped, !value.isEmpty else { return nil }
            return Tag(name: name, value: String(value.prefix(1_024)), id3: id3, riff: riff)
        }
        return [
            tag("TITLE", song?.title, "TIT2", "INAM"),
            tag("ARTIST", song?.artist, "TPE1", "IART"),
            tag("ALBUM", song?.album, "TALB", "IPRD"),
            tag("DATE", song?.releaseYear.map(String.init), "TDRC", "ICRD"),
            tag("ISRC", song?.recordingCode, "TSRC"),
            tag("UPC", song?.upc),
            tag("SPOTIFY_TRACK_URL", song?.link?.absoluteString, "WOAS"),
            tag("SPOTIFY_ALBUM_URL", song?.albumLink?.absoluteString),
            tag("LYSSNA_START_SECONDS", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), request.take.offset)),
        ].compactMap { $0 }
    }

    private static func artwork(_ embedded: Data?, url: URL?) async -> Cover? {
        var data = embedded
        if data == nil, let url, url.scheme == "https", url.host == "i.scdn.co",
           url.user == nil, url.password == nil, url.port == nil,
           let response = try? await artworkHTTP.request(url), response.succeeded {
            data = response.data
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 768,
              ] as CFDictionary) else { return nil }
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { return nil }
        return Cover(bytes: bytes as Data, width: image.width, height: image.height)
    }

    private static func appendWAV(_ tags: [Tag], cover: Cover?, to url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let header = try file.read(upToCount: 12) ?? Data()
        guard header.prefix(4) == Data("RIFF".utf8), header.suffix(4) == Data("WAVE".utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let length = try file.seekToEnd()
        var info = Data("INFO".utf8)
        var frames = Data()
        for tag in tags {
            if let riff = tag.riff { info.append(chunk(riff, Data((tag.value + "\0").utf8))) }
            let id = tag.id3 ?? "TXXX"
            let payload: Data
            if id.hasPrefix("W") {
                payload = Data(tag.value.utf8)
            } else {
                let text = tag.id3 == nil ? tag.name + "\0" + tag.value : tag.value
                payload = Data([3]) + Data(text.utf8)
            }
            frames.append(frame(id, payload))
        }
        if let cover {
            frames.append(frame("APIC", Data([3]) + Data((Cover.mime + "\0").utf8) + Data([3, 0]) + cover.bytes))
        }
        let id3 = Data("ID3".utf8) + Data([4, 0, 0]) + syncsafe(frames.count) + frames
        let chunks = chunk("LIST", info) + chunk("id3 ", id3)
        guard let size = UInt32(exactly: length + UInt64(chunks.count) - 8) else {
            throw LyricsServiceError.unavailable("The recording is too large for WAV.")
        }
        try file.write(contentsOf: chunks)
        try file.seek(toOffset: 4)
        try file.write(contentsOf: bytes(size.littleEndian))
    }

    private static func writeFLAC(_ tags: [Tag], cover: Cover?, from source: URL, to target: URL) throws {
        let manager = FileManager.default
        guard manager.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let reader = try FileHandle(forReadingFrom: source)
        let writer = try FileHandle(forWritingTo: target)
        defer { try? reader.close(); try? writer.close() }
        let signature = Data("fLaC".utf8)
        guard try reader.read(upToCount: 4) == signature else { throw CocoaError(.fileReadCorruptFile) }
        try writer.write(contentsOf: signature)
        var last = false
        repeat {
            guard let header = try reader.read(upToCount: 4), header.count == 4 else { throw CocoaError(.fileReadCorruptFile) }
            let format = header[0] & 127
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard let data = try reader.read(upToCount: length), data.count == length else {
                if length == 0 { last = header[0] & 128 != 0; continue }
                throw CocoaError(.fileReadCorruptFile)
            }
            if format != 4, format != 6 { try writer.write(contentsOf: block(format, data)) }
            last = header[0] & 128 != 0
        } while !last
        let vendor = Data("Lyssna".utf8)
        var comments = bytes(UInt32(vendor.count).littleEndian) + vendor + bytes(UInt32(tags.count).littleEndian)
        for tag in tags {
            let data = Data("\(tag.name)=\(tag.value)".utf8)
            comments.append(bytes(UInt32(data.count).littleEndian) + data)
        }
        try writer.write(contentsOf: block(4, comments, last: cover == nil))
        if let cover {
            let mime = Data(Cover.mime.utf8)
            var picture = bytes(UInt32(3).bigEndian) + bytes(UInt32(mime.count).bigEndian) + mime
            for entry in [0, cover.width, cover.height, 24, 0, cover.bytes.count] {
                picture.append(bytes(UInt32(entry).bigEndian))
            }
            picture.append(cover.bytes)
            try writer.write(contentsOf: block(6, picture, last: true))
        }
        while let data = try reader.read(upToCount: 65_536), !data.isEmpty {
            try Task.checkCancellation()
            try writer.write(contentsOf: data)
        }
    }

    private static func bytes(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value) { Data($0) }
    }

    private static func chunk(_ name: String, _ data: Data) -> Data {
        Data(name.utf8) + bytes(UInt32(data.count).littleEndian) + data + Data(repeating: 0, count: data.count & 1)
    }

    private static func syncsafe(_ length: Int) -> Data {
        Data([21, 14, 7, 0].map { UInt8((length >> $0) & 127) })
    }

    private static func frame(_ name: String, _ data: Data) -> Data {
        Data(name.utf8) + syncsafe(data.count) + Data([0, 0]) + data
    }

    private static func block(_ format: UInt8, _ data: Data, last: Bool = false) -> Data {
        let size = data.count
        return Data([format | (last ? 128 : 0), UInt8((size >> 16) & 255), UInt8((size >> 8) & 255), UInt8(size & 255)]) + data
    }
}
