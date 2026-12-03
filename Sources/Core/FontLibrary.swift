import Combine
import CoreText
import Foundation

struct ImportedFont: Identifiable {
    let id: String
    let title: String
    fileprivate let file: URL

    var choice: StageFont { .imported(id) }
}

@MainActor
final class FontLibrary: ObservableObject {
    static let shared = FontLibrary()
    private nonisolated static let byteLimit = 16 * 1024 * 1024
    private let directory = URL.applicationSupportDirectory
        .appending(path: "Lyssna/Fonts", directoryHint: .isDirectory)

    @Published private(set) var fonts: [ImportedFont] = []

    private init() {
        StageTypography.registerBuiltIns()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where ["ttf", "otf"].contains(file.pathExtension) {
            guard let font = try? Self.describe(file), (try? Self.register(file)) != nil else { continue }
            fonts.append(font)
        }
        sortFonts()
    }

    func contains(_ choice: StageFont) -> Bool {
        if case .imported(let name) = choice { return fonts.contains { $0.id == name } }
        return true
    }

    func download(_ address: String) async throws -> ImportedFont {
        guard let url = URL(string: address.stripped), Self.isWebURL(url) else { throw FontImportError.invalidURL }
        let data = try await Self.fetch(url)
        try Task.checkCancellation()

        let type: String
        switch Array(data.prefix(4)) {
        case [0, 1, 0, 0], [0x74, 0x72, 0x75, 0x65]: type = "ttf"
        case [0x4f, 0x54, 0x54, 0x4f]: type = "otf"
        default: throw FontImportError.unsupportedFont
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: UUID().uuidString).appendingPathExtension(type)
        try data.write(to: file, options: .atomic)
        var saved = false
        defer {
            if !saved { try? FileManager.default.removeItem(at: file) }
        }
        let font = try Self.describe(file)
        if let installed = fonts.first(where: { $0.id == font.id }) {
            if try Data(contentsOf: installed.file, options: .mappedIfSafe) == data { return installed }
            throw FontImportError.duplicateName
        }
        try Self.register(file)
        saved = true
        fonts.append(font)
        sortFonts()
        return font
    }

    private func sortFonts() {
        fonts.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func describe(_ file: URL) throws -> ImportedFont {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
              !name.isEmpty else { throw FontImportError.unsupportedFont }
        let displayName = CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String
        return ImportedFont(id: name, title: displayName ?? name, file: file)
    }

    private static func register(_ file: URL) throws {
        var error: Unmanaged<CFError>?
        guard !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) else { return }
        let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
        if code == CTFontManagerError.alreadyRegistered.rawValue || code == CTFontManagerError.duplicatedName.rawValue {
            throw FontImportError.duplicateName
        }
        throw FontImportError.unsupportedFont
    }

    private nonisolated static func isWebURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    private nonisolated static func fetch(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: HTTPSRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw FontImportError.downloadFailed((response as? HTTPURLResponse)?.statusCode)
        }
        guard response.expectedContentLength <= Int64(byteLimit) else { throw FontImportError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < byteLimit else { throw FontImportError.tooLarge }
            data.append(byte)
        }
        return data
    }

    private final class HTTPSRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(FontLibrary.isWebURL) == true ? request : nil)
        }
    }
}

private enum FontImportError: LocalizedError {
    case invalidURL, unsupportedFont, duplicateName, tooLarge, downloadFailed(Int?)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Enter an HTTPS link to the font file."
        case .unsupportedFont: return "This link didn’t provide a readable TTF or OTF font."
        case .duplicateName: return "A font with this internal name is already installed."
        case .tooLarge: return "The font exceeds 16 MB."
        case .downloadFailed(let status):
            return status.map { "Couldn’t download the font (HTTP \($0))." } ?? "Couldn’t download the font."
        }
    }
}
