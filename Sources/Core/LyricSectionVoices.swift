import Foundation

struct LyricSectionVoices: Sendable {
    struct Name: Equatable, Sendable {
        let separator: String
        let text: String
        let rgb: Int
    }

    struct Row: Equatable, Sendable {
        let heading: [Name]
        let voices: [Name]
        let singer: Singer

        func color(for wordSinger: Singer? = nil) -> Int? {
            let index = (wordSinger ?? singer).index
            return voices.indices.contains(index) ? voices[index].rgb : voices.first?.rgb
        }

        func name(for singer: Singer) -> String? {
            voices.indices.contains(singer.index) ? voices[singer.index].text : nil
        }
    }

    private(set) var rows = [UUID: Row]()

    init(_ lines: [LyricLine]) {
        var palette = Palette()
        var current = [Name]()
        for line in lines {
            var heading = [Name]()
            if let section = line.section {
                let text = CreatorLyricText.sectionFields(section).singers
                heading = Self.names(in: text).map { separator, name in
                    Name(separator: separator, text: name, rgb: palette.color(for: name))
                }
                current = heading
            }
            if !current.isEmpty { rows[line.id] = Row(heading: heading, voices: current, singer: line.singer) }
        }
    }

    private static let separator = #/(?i)\s*(?:&|\band\b)\s*/#

    static func voiceNames(in text: String) -> [String] { names(in: text).map(\.1) }

    static func defaultColor(for singer: Singer) -> Int { Palette.color(at: singer.index, group: false) }

    private static func artists(in text: String) -> [String] {
        var names = Set<String>()
        return text.split(separator: separator).map { String($0).stripped }.filter {
            !$0.isEmpty && names.insert($0).inserted
        }
    }

    private static func names(in text: String) -> [(String, String)] {
        if text.contains(",") {
            return text.split(separator: ",").map { artists(in: String($0)).joined(separator: " & ") }
                .filter { !$0.isEmpty }.enumerated().map { ($0.offset == 0 ? "" : ", ", $0.element) }
        }
        let artists = artists(in: text)
        let separators = text.matches(of: separator).map { String($0.output) }
        return artists.enumerated().map { index, name in
            (index == 0 ? "" : separators[index - 1], name)
        }
    }

    private struct Palette {
        private static let solos = [0x6ab8ff, 0xff8a5c, 0x6ee7b7, 0xff8ac4, 0xfdd35e, 0xa5b4fc]
        private static let groups = [0xc79bff]
        private static let soloTiers = [(0.78, 0.16), (0.84, 0.125), (0.72, 0.19), (0.81, 0.15), (0.75, 0.14)]
        private static let groupTiers = [(0.8, 0.145), (0.74, 0.175), (0.85, 0.115), (0.77, 0.16)]
        private var assigned = [String: Int]()
        private var soloCount = 0
        private var groupCount = 0

        mutating func color(for voice: String) -> Int {
            let artists = LyricSectionVoices.artists(in: voice).map { $0.lowercased() }.sorted()
            let key = artists.joined(separator: " & ")
            if let color = assigned[key] { return color }
            let group = artists.count > 1
            let index = group ? groupCount : soloCount
            if group { groupCount += 1 } else { soloCount += 1 }
            let color = Self.color(at: index, group: group)
            assigned[key] = color
            return color
        }

        static func color(at index: Int, group: Bool) -> Int {
            let seeds = group ? groups : solos
            let tiers = group ? groupTiers : soloTiers
            if seeds.indices.contains(index) {
                return seeds[index]
            }
            let extra = index - seeds.count
            let (lightness, chroma) = tiers[extra % tiers.count]
            let degrees = (group ? 295 : 195) + Double(extra + (group ? 1 : 0)) * 137.50776405003785
            return Self.srgb(lightness: lightness, chroma: chroma, angle: degrees.truncatingRemainder(dividingBy: 360) * .pi / 180)
        }

        private static func srgb(lightness: Double, chroma: Double, angle: Double) -> Int {
            func linearRGB(_ chroma: Double) -> [Double] {
                let a = chroma * cos(angle)
                let b = chroma * sin(angle)
                let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
                let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
                let s = pow(lightness - 0.0894841775 * a - 1.291485548 * b, 3)
                return [
                    4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s
                ]
            }

            var rgb = linearRGB(chroma)
            if !rgb.allSatisfy({ (0...1).contains($0) }) {
                var low = 0.0
                var high = chroma
                for _ in 0..<10 {
                    let mid = (low + high) / 2
                    let candidate = linearRGB(mid)
                    if candidate.allSatisfy({ (0...1).contains($0) }) {
                        low = mid
                        rgb = candidate
                    } else {
                        high = mid
                    }
                }
            }
            return rgb.reduce(0) { packed, channel in
                let linear = min(1, max(0, channel))
                let encoded = linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
                return (packed << 8) | Int((encoded * 255).rounded())
            }
        }
    }
}
