import AVFoundation
import SwiftUI

struct CreatorRecordingCoverage: Sendable {
    struct Section: Sendable {
        let take: CreatorTake
        let range: ClosedRange<TimeInterval>
    }

    let duration: TimeInterval
    let sections: [Section]
    let ranges: [ClosedRange<TimeInterval>]

    init(takes: [CreatorTake], duration: TimeInterval) {
        let length = duration.isFinite ? max(0, duration) : 0
        self.duration = length
        sections = takes.compactMap { take in
            guard !Task.isCancelled, let file = try? AVAudioFile(forReading: take.url),
                  file.processingFormat.sampleRate > 0, file.length > 0 else { return nil }
            let end = take.offset + Double(file.length) / file.processingFormat.sampleRate
            let upper = length > 0 ? min(end, length) : end
            guard upper.isFinite, upper > take.offset else { return nil }
            return Section(take: take, range: take.offset...upper)
        }
        ranges = Self.merged(sections.map(\.range))
    }

    private static func merged(_ ranges: [ClosedRange<TimeInterval>], tolerance: TimeInterval = 0) -> [ClosedRange<TimeInterval>] {
        var result = [ClosedRange<TimeInterval>]()
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound + tolerance {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    var recorded: TimeInterval {
        ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }

    var percentage: Int? {
        guard duration > 0 else { return nil }
        if ranges.isEmpty { return 0 }
        if gaps.isEmpty { return 100 }
        return min(99, max(1, Int((100 * recorded / duration).rounded())))
    }

    private var gaps: [ClosedRange<TimeInterval>] {
        guard duration > 0 else { return [] }
        var latest = 0.0
        var gaps = [ClosedRange<TimeInterval>]()
        for range in ranges {
            if range.lowerBound - latest > 0.02 { gaps.append(latest...range.lowerBound) }
            latest = range.upperBound
        }
        if duration - latest > 0.02 { gaps.append(latest...duration) }
        return gaps
    }

    func nextMissing(after position: TimeInterval) -> TimeInterval? {
        guard !ranges.isEmpty else { return nil }
        let significant = gaps.filter {
            ($0.lowerBound > 0 && $0.upperBound < duration) || $0.upperBound - $0.lowerBound > 0.28
        }
        let candidates = significant.isEmpty ? gaps : significant
        return (candidates.first { $0.upperBound > position } ?? candidates.first).map { max(0, $0.lowerBound - 1) }
    }

    func replayPlan(at position: TimeInterval) -> [Section] {
        let continuous = Self.merged(ranges, tolerance: 0.02)
        guard let group = continuous.first(where: { $0.upperBound > position }) ?? continuous.first else { return [] }
        var plan = [Section]()
        var cursor = group.lowerBound
        while cursor < group.upperBound {
            let source = sections.filter { $0.range.lowerBound <= cursor + 0.02 && $0.range.upperBound > cursor }
                .max { $0.range.upperBound < $1.range.upperBound }
            guard let source else { break }
            let next = min(source.range.upperBound, group.upperBound)
            plan.append(Section(take: source.take, range: max(cursor, source.range.lowerBound)...next))
            cursor = next
        }
        return plan
    }

    @MainActor static func stitch(_ plan: [Section], to url: URL) async throws {
        guard let first = plan.first else { throw CocoaError(.fileReadUnknown) }
        let mix = AVMutableComposition()
        guard let output = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        func time(_ seconds: TimeInterval) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
        var previous: Section?
        var correction: TimeInterval = 0
        for section in plan {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: section.take.url)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let trackRange = try await track.load(.timeRange)
            let aligned: TimeInterval
            if let previous, previous.take.url != section.take.url {
                let lastCorrection = correction
                let worker = Task.detached(priority: .userInitiated) {
                    CreatorRecordingAlignment.correction(previous: previous, previousCorrection: lastCorrection, next: section)
                }
                aligned = await withTaskCancellationHandler { await worker.value ?? 0 } onCancel: { worker.cancel() }
                try Task.checkCancellation()
            } else {
                aligned = correction
            }
            let nominal = section.range.lowerBound - section.take.offset
            correction = nominal + aligned >= 0 ? aligned : 0
            previous = section
            let start = CMTimeAdd(trackRange.start, time(nominal + correction))
            let wanted = CMTimeRange(start: start, duration: time(section.range.upperBound - section.range.lowerBound))
            let usable = wanted.intersection(trackRange)
            guard usable.isValid, usable.duration > .zero else { continue }
            try output.insertTimeRange(usable, of: track, at: time(section.range.lowerBound - first.range.lowerBound))
        }
        if let last = plan.last {
            let expected = time(last.range.upperBound - first.range.lowerBound)
            if expected > mix.duration {
                output.insertEmptyTimeRange(CMTimeRange(start: mix.duration, end: expected))
            }
        }
        guard mix.duration > .zero, let exporter = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if #available(iOS 18.0, *) {
            try await exporter.export(to: url, as: .m4a)
        } else {
            exporter.outputURL = url
            exporter.outputFileType = .m4a
            await exporter.export()
            guard exporter.status == .completed else { throw exporter.error ?? CocoaError(.fileWriteUnknown) }
        }
        try Task.checkCancellation()
    }
}

struct CreatorRecordingMeter: View {
    let coverage: CreatorRecordingCoverage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Recorded audio", value: coverage.percentage.map { "\($0)%" } ?? clockText(coverage.recorded))
            if coverage.duration > 0 {
                Canvas { context, size in
                    context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4),
                                 with: .color(.white.opacity(0.15)))
                    for range in coverage.ranges {
                        let start = range.lowerBound / coverage.duration * size.width
                        let width = (range.upperBound - range.lowerBound) / coverage.duration * size.width
                        context.fill(Path(CGRect(x: start, y: 0, width: width, height: size.height)),
                                     with: .color(LyssnaColor.accent))
                    }
                }
                .frame(height: 6)
                .clipShape(.capsule)
                .accessibilityHidden(true)
            }
        }
    }
}
