import Foundation

struct CreatorBeat: Codable, Equatable, Sendable {
    static let range = 30.0...400.0
    var bpm = 120.0
    var anchor: TimeInterval = 0

    var period: TimeInterval { 60 / bpm }

    func snapped(_ seconds: TimeInterval, dividing subdivision: Int, duration: TimeInterval) -> TimeInterval {
        guard Self.range.contains(bpm), anchor.isFinite, seconds.isFinite else { return seconds }
        let step = period / Double(max(1, subdivision))
        let first = ceil(-anchor / step)
        let last = floor((duration - anchor) / step)
        guard first <= last else { return seconds }
        let index = ((seconds - anchor) / step).rounded()
        return max(0, min(duration, anchor + min(last, max(first, index)) * step))
    }
}
