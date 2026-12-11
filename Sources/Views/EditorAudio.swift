import AVFoundation

struct AudioAnalysis: Sendable {
    var peaks: [Float]
    var bands: [[Float]]

    static func read(_ url: URL, range: ClosedRange<TimeInterval>? = nil, voice: Bool = false) -> AudioAnalysis? {
        let sampleCount = range == nil ? 1_024 : 2_048
        let columns = range == nil ? 108 : 240
        let rows = range == nil ? 28 : 48
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.processingFormat.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(range == nil ? sampleCount : 65_536))
        else { return nil }

        let rate = file.processingFormat.sampleRate
        let spectrum = CreatorSpectrumBandPlan(rate: rate, frames: sampleCount, rows: rows, voice: voice)
        let fileDuration = Double(file.length) / rate
        let low = min(max(0, range?.lowerBound ?? 0), fileDuration)
        let high = min(max(low, range?.upperBound ?? fileDuration), fileDuration)
        let interval = (high - low) / Double(columns)
        let historyLength = voice && interval > 0 ? Int(min(12, floor(0.5 / interval))) : 0
        var history = [[Float]]()
        var peaks = [Float]()
        var bands = [[Float]]()
        var bufferStart: AVAudioFramePosition = -1
        for column in 0..<columns {
            guard !Task.isCancelled else { return nil }
            let time = low + (Double(column) + 0.5) * interval
            let center = min(file.length - 1, AVAudioFramePosition(time * rate))
            let first = max(0, center - AVAudioFramePosition(sampleCount / 2))
            let end = min(file.length, first + AVAudioFramePosition(sampleCount))
            if bufferStart < 0 || first < bufferStart || end > bufferStart + AVAudioFramePosition(buffer.frameLength) {
                file.framePosition = first
                guard (try? file.read(into: buffer)) != nil else { return nil }
                bufferStart = first
            }
            guard let channels = buffer.floatChannelData,
                  end <= bufferStart + AVAudioFramePosition(buffer.frameLength) else { return nil }
            let start = Int(first - bufferStart)
            let count = Int(end - first)
            let channelCount = Int(buffer.format.channelCount)
            guard count > 0, channelCount > 0 else { return nil }

            var peak: Float = 0
            let samples = (0..<count).map { index -> Float in
                var average: Float = 0
                for channel in 0..<channelCount { average += channels[channel][start + index] }
                let amplitude = average / Float(channelCount)
                peak = max(peak, abs(amplitude))
                return amplitude
            }
            peaks.append(min(1, peak))
            let energy = spectrum.power(samples)
            let prior = history
            bands.append(energy.enumerated().map { index, power in
                guard voice else { return 10 * log10(max(power, 0.000_000_001)) }
                let background = prior.count >= 3 ? prior.map { $0[index] }.sorted()[2] * 0.8 : 0
                let tilt = Float(max(1, spectrum.frequencies[index] / 500))
                return 10 * log10(max(max(power * 0.12, power - background) * tilt, 0.000_000_001))
            })
            if historyLength > 0 {
                history.append(energy)
                if history.count > historyLength { history.removeFirst() }
            }
        }
        guard !peaks.isEmpty else { return nil }
        return AudioAnalysis(peaks: peaks, bands: bands)
    }
}
