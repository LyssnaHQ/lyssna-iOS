import Foundation

struct WinterSchedule: Codable, Equatable, Sendable {
    var fits: Bool
    var starts: String
    var ends: String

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
