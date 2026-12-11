import Foundation

enum WinterClassification: String, CaseIterable, Identifiable, Sendable {
    case automatic = "Automatic"
    case winter = "Winter song"
    case excluded = "No winter effect"

    var id: Self { self }
    var fits: Bool? {
        switch self {
        case .automatic: return nil
        case .winter: return true
        case .excluded: return false
        }
    }
}

struct WinterClassificationTarget: Sendable {
    enum Recording: Sendable {
        case song(UUID)
        case isrc(String)
    }

    let recording: Recording
    let account: Int
    let current: WinterClassification?
}

struct WinterSchedule: Codable, Equatable, Sendable {
    var fits: Bool
    var starts: String
    var ends: String
    var decided: Bool?

    var localWindow: Range<Date>? {
        guard fits else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.calendar = Calendar(identifier: .gregorian)
        parser.timeZone = .autoupdatingCurrent
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        func parse(_ text: String) -> Date? {
            guard text.utf8.count == 19, let date = parser.date(from: text), parser.string(from: date) == text else { return nil }
            return date
        }
        guard let begin = parse(starts), let end = parse(ends), begin < end else { return nil }
        return begin..<end
    }

    static func snowfall(for song: Song, reported: Self?, now: Date) -> Self? {
        if reported?.fits == true { return reported }
        if reported?.decided == true { return nil }

        let metadata = (song.title + " " + song.album).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let winterNames = ["christmas", "xmas", "santa claus", "jingle bell", "winter wonderland", "let it snow", "feliz navidad"]
        guard winterNames.contains(where: metadata.contains) else { return nil }
        if var season = reported {
            season.fits = true
            if season.localWindow != nil { return season }
        }

        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        return Self(fits: true, starts: "\(year)-12-01T00:00:00", ends: "\(year + 1)-01-01T00:00:00")
    }
}

struct WinterReply: Decodable {
    struct Gimmicks: Decodable {
        let winter: WinterSchedule?

        init(from decoder: any Decoder) {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            winter = try? values?.decode(WinterSchedule.self, forKey: .winter)
        }

        private enum CodingKeys: String, CodingKey { case winter }
    }

    let gimmicks: Gimmicks?
}
