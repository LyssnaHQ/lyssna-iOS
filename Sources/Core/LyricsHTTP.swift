import Foundation

struct LyricCreditLink: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var url: URL
    var role: String? = nil
    var avatarURL: URL?
    var discordID: String?
    var discordUsername: String?

    var id: String { "\(role ?? ""):\(url.absoluteString)" }
}

enum CreditPortrait {
    static func url(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value.stripped), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), url.user == nil, url.password == nil, url.port == nil else { return nil }
        if host == "lyssna.org" || host.hasSuffix(".lyssna.org") ||
            host == "cdn.discordapp.com" || host == "media.discordapp.net" || host == "avatars.githubusercontent.com" {
            return url
        }
        return nil
    }
}

struct AppleOriginal: Codable, Equatable, Sendable {
    var appleID: String
    var sha256: String
    var isrc: String
}

enum LyricsServiceError: LocalizedError {
    case unavailable(String)
    case rejected(String, status: Int)
    case responseTooLarge
    case rateLimited
    case signedOut
    case staleConfiguration
    case keychain(Int32)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        case .rejected(let provider, let status): return "\(provider) returned HTTP \(status)."
        case .responseTooLarge: return "The lyrics response exceeds 4 MB."
        case .rateLimited: return "The lyrics service is rate limiting requests. Try again later."
        case .signedOut: return "Connect your Lyssna account to continue."
        case .staleConfiguration: return "The Lyssna connection changed. Try again."
        case .keychain(let status): return "Couldn’t access the Lyssna Keychain entry (\(status))."
        }
    }
}

struct LyricsHTTP: Sendable {
    struct Reply: Sendable {
        var data: Data
        var response: HTTPURLResponse

        var status: Int { response.statusCode }
        var succeeded: Bool { (200..<300).contains(status) }

        func retryDate(fallback: TimeInterval = 60) -> Date {
            let now = Date()
            guard let header = response.value(forHTTPHeaderField: "Retry-After") else {
                return now.addingTimeInterval(fallback)
            }
            if let delay = TimeInterval(header), delay.isFinite, delay >= 0 {
                return now.addingTimeInterval(delay)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return max(formatter.date(from: header) ?? now.addingTimeInterval(fallback), now)
        }

        func decode<T: Decodable>(_ type: T.Type) throws -> T {
            try JSONDecoder().decode(type, from: data)
        }
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private let streamSession: URLSession
    private static let maxBytes = 4 * 1024 * 1024

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 3_600
        streamSession = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
    }

    static func url(host: String, path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        // Form-style servers interpret a bare plus in a query value as a space.
        if let encoded = components.percentEncodedQuery, encoded.contains("+") {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        // Callers pass a constant host and a slash-prefixed path. URLComponents escapes values.
        return components.url!
    }

    func request(
        _ url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil
    ) async throws -> Reply {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Lyssna-iOS/0.1 (https://lyssna.org)", forHTTPHeaderField: "User-Agent")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let (bytes, result) = try await session.bytes(for: request)
        guard let response = result as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard response.expectedContentLength <= Int64(Self.maxBytes) else {
            bytes.task.cancel()
            throw LyricsServiceError.responseTooLarge
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.maxBytes else {
                bytes.task.cancel()
                throw LyricsServiceError.responseTooLarge
            }
            data.append(byte)
        }
        return Reply(data: data, response: response)
    }

    func events(_ url: URL, headers: [String: String],
                receive: @Sendable (String, Data) async throws -> Void) async throws -> Reply {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Lyssna-iOS/0.1 (https://lyssna.org)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (bytes, result) = try await streamSession.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = result as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            var data = Data()
            for try await byte in bytes {
                if data.count >= 16_384 { break }
                data.append(byte)
            }
            return Reply(data: data, response: response)
        }
        guard response.mimeType?.lowercased() == "text/event-stream" else { throw URLError(.cannotParseResponse) }

        let maximumEventBytes = 1_048_576
        var line = Data()
        var payload = Data()
        var event = ""
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte != 10 {
                guard line.count < maximumEventBytes else { throw LyricsServiceError.responseTooLarge }
                line.append(byte)
                continue
            }
            if line.last == 13 { line.removeLast() }
            if line.isEmpty {
                if !event.isEmpty, !payload.isEmpty { try await receive(event, payload) }
                event = ""
                payload.removeAll(keepingCapacity: true)
            } else if line.starts(with: "event:".utf8) {
                event = String(decoding: line.dropFirst(6), as: UTF8.self).stripped
            } else if line.starts(with: "data:".utf8) {
                var value = line.dropFirst(5)
                if value.first == 32 { value = value.dropFirst() }
                guard payload.count + value.count + 1 <= maximumEventBytes else { throw LyricsServiceError.responseTooLarge }
                if !payload.isEmpty { payload.append(10) }
                payload.append(contentsOf: value)
            }
            line.removeAll(keepingCapacity: true)
        }
        return Reply(data: Data(), response: response)
    }
}
