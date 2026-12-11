import AVFoundation
import SwiftUI

struct CreatorRecordingCoverage: Sendable {
    struct Section: Equatable, Sendable {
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
        return plan(for: group)
    }

    func exportPlan(at position: TimeInterval) -> [Section] {
        if percentage == 100, duration > 0 { return plan(for: 0...duration) }
        let position = position.isFinite ? position : 0
        let groups = Self.merged(ranges, tolerance: 0.02)
        guard let closest = groups.min(by: { first, second in
            let a = max(first.lowerBound - position, position - first.upperBound, 0)
            let b = max(second.lowerBound - position, position - second.upperBound, 0)
            if a != b { return a < b }
            return first.upperBound - first.lowerBound > second.upperBound - second.lowerBound
        }) else { return [] }
        return plan(for: closest)
    }

    private func plan(for group: ClosedRange<TimeInterval>) -> [Section] {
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

    private static func composition(for plan: [Section]) async throws -> (mix: AVMutableComposition, joins: [CMTime]) {
        guard let first = plan.first else { throw CocoaError(.fileReadUnknown) }
        let mix = AVMutableComposition()
        guard let output = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        func time(_ seconds: TimeInterval) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
        var previous: Section?
        var previousAudio: (take: URL, end: CMTime)?
        var joins = [CMTime]()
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
            let destination = time(section.range.lowerBound - first.range.lowerBound)
            try output.insertTimeRange(usable, of: track, at: destination)
            if let previousAudio, previousAudio.take != section.take.url,
               abs((destination - previousAudio.end).seconds) <= 0.000_05 {
                joins.append(destination)
            }
            previousAudio = (section.take.url, destination + usable.duration)
        }
        if let last = plan.last {
            let expected = time(last.range.upperBound - first.range.lowerBound)
            if expected > mix.duration {
                output.insertEmptyTimeRange(CMTimeRange(start: mix.duration, end: expected))
            }
        }
        guard mix.duration > .zero else { throw CocoaError(.fileReadCorruptFile) }
        return (mix, joins)
    }

    static func writePCM(_ plan: [Section], to url: URL) async throws {
        guard let first = plan.first else { throw CocoaError(.fileReadUnknown) }
        let (mix, joins) = try await composition(for: plan)
        let tracks = try await mix.loadTracks(withMediaType: .audio)
        let input = try AVAudioFile(forReading: first.take.url)
        let rate = input.processingFormat.sampleRate
        let channels = input.processingFormat.channelCount
        let duration = mix.duration.seconds
        guard rate.isFinite, rate > 0, (1...2).contains(channels), duration.isFinite, duration > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let reader = try AVAssetReader(asset: mix)
        let source = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        source.alwaysCopiesSampleData = false
        guard reader.canAdd(source) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(source)
        let output = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        try writeSamples(from: source, reader: reader, to: output, frames: Int64((duration * rate).rounded()),
                         joins: joins.map { Int64(($0.seconds * rate).rounded()) })
    }

    private static func writeSamples(from source: AVAssetReaderAudioMixOutput, reader: AVAssetReader,
                                     to output: AVAudioFile, frames total: Int64, joins: [Int64]) throws {
        let format = output.processingFormat
        guard total > 0, let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let writer = CreatorRecordingDeclick(output: output, joins: joins)
        silence.frameLength = silence.frameCapacity
        for buffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        var cursor: Int64 = 0
        func fillSilence(through end: Int64) throws {
            while cursor < end {
                try Task.checkCancellation()
                silence.frameLength = AVAudioFrameCount(min(end - cursor, Int64(silence.frameCapacity)))
                try writer.append(silence)
                cursor += Int64(silence.frameLength)
            }
        }
        var copiedAudio = false
        while cursor < total, let sample = source.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite else { throw CocoaError(.fileReadCorruptFile) }
            let start = Int64((time * format.sampleRate).rounded())
            try fillSilence(through: min(start, total))
            let skip = max(0, cursor - start)
            let count = min(Int64(CMSampleBufferGetNumSamples(sample)) - skip, total - cursor)
            guard count > 0 else { continue }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            buffer.frameLength = AVAudioFrameCount(count)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: Int32(skip), frameCount: Int32(count),
                                                              into: buffer.mutableAudioBufferList) == noErr else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try writer.append(buffer)
            cursor += count
            copiedAudio = true
        }
        guard copiedAudio, cursor == total || reader.status == .completed else {
            throw reader.error ?? CocoaError(.fileReadCorruptFile)
        }
        try fillSilence(through: total)
        try writer.finish()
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
