import CoreFoundation
import Foundation

struct AnimatorShareCode {
    let name: String
    let preset: MotionPreset

    private static let prefix = "SLP1:"
    private static let legacyPrefix = "SLAP1:"
    private static let allowedName = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    var encoded: String {
        let label = name.stripped.isEmpty ? "Shared Preset" : name.stripped
        let escaped = label.addingPercentEncoding(withAllowedCharacters: Self.allowedName) ?? "Shared%20Preset"
        var values = preset
        values.normalize()
        let numbers = MotionParameter.desktop.map { String(values[keyPath: $0.key]) }.joined(separator: ",")
        return "\(Self.prefix)\(escaped)|\(numbers)"
    }

    static func decode(_ input: String) throws -> Self {
        guard input.utf8.count <= 65_536 else { throw LyricsServiceError.unavailable("Preset code is too large.") }
        let code = input.stripped
        if code.hasPrefix(prefix) {
            let fields = code.dropFirst(prefix.count).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, let name = String(fields[0]).removingPercentEncoding else { throw invalidCode }
            let numbers = fields[1].split(separator: ",", omittingEmptySubsequences: false)
            guard numbers.count == MotionParameter.desktop.count else {
                throw LyricsServiceError.unavailable("Preset code has missing animator values.")
            }
            var preset = MotionPreset()
            for (parameter, token) in zip(MotionParameter.desktop, numbers) {
                guard let value = Double(String(token).stripped), value.isFinite else { throw invalidCode }
                preset[keyPath: parameter.key] = value
            }
            preset.normalize()
            return Self(name: importName(name), preset: preset)
        }
        if code.hasPrefix(legacyPrefix) {
            var payload = code.dropFirst(legacyPrefix.count).replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            payload += String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
            guard let data = Data(base64Encoded: payload),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let values = json["values"] as? [String: Any] else { throw invalidCode }
            var preset = MotionPreset()
            var hasValue = false
            for parameter in MotionParameter.desktop {
                guard let value = values[parameter.rawValue] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                      value.doubleValue.isFinite else { continue }
                preset[keyPath: parameter.key] = value.doubleValue
                hasValue = true
            }
            guard hasValue else { throw LyricsServiceError.unavailable("Preset has no recognized animator values.") }
            preset.normalize()
            return Self(name: importName(json["name"] as? String ?? ""), preset: preset)
        }
        throw LyricsServiceError.unavailable("That text isn’t an animator preset code.")
    }

    func uniqueName(in saved: [String: MotionPreset]) -> String {
        let taken = Set(saved.keys.map { $0.localizedLowercase })
        if !taken.contains(name.localizedLowercase) { return name }
        var index = 2
        while true {
            let suffix = " (\(index))"
            let candidate = String(name.prefix(80 - suffix.count)) + suffix
            if !taken.contains(candidate.localizedLowercase) { return candidate }
            index += 1
        }
    }

    private static var invalidCode: LyricsServiceError { .unavailable("Preset code is invalid or damaged.") }

    private static func importName(_ name: String) -> String {
        let label = String(name.stripped.prefix(80))
        return label.isEmpty ? "Imported Preset" : label
    }
}
