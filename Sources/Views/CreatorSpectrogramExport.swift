import Accelerate
import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct CreatorSpectrogramExport: ViewModifier {
    struct Request: Equatable {
        let audio: URL
        let name: String
    }

    @Binding var request: Request?
    @State private var image: LyssnaFile?
    @State private var filename = "Spectrogram"
    @State private var exporting = false
    @State private var notice: String?
    private var spectrumPreferences = CreatorSpectrumPreferences()

    func body(content: Content) -> some View {
        content
            .task(id: request) {
                guard let current = request else { return }
                let style = spectrumPreferences.style
                let render = Task.detached(priority: .userInitiated) {
                    try CreatorSpectrogramPNG.render(current.audio, style: style)
                }
                do {
                    let data = try await withTaskCancellationHandler {
                        try await render.value
                    } onCancel: {
                        render.cancel()
                    }
                    guard !Task.isCancelled, request == current else { return }
                    image = LyssnaFile(data)
                    filename = "\(current.name) - Spectrogram"
                    exporting = true
                } catch {
                    if !Task.isCancelled { notice = error.localizedDescription }
                }
                if request == current { request = nil }
            }
            .fileExporter(isPresented: $exporting, document: image, contentType: .png, defaultFilename: filename) { result in
                if case .failure(let error) = result { notice = error.localizedDescription }
            }
            .lyssnaNotice("Spectrogram export", message: $notice)
    }
}

private enum CreatorSpectrogramPNG {
    static func render(_ url: URL, style: CreatorSpectrumStyle) throws -> Data {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let sampleRate = file.processingFormat.sampleRate
        let channelCount = Int(file.processingFormat.channelCount)
        let length = file.length
        let logSize: vDSP_Length = 12
        let size = 1 << Int(logSize)
        let rows = 512
        let blockSize: AVAudioFrameCount = 65_536
        guard length > 0, sampleRate.isFinite, sampleRate > 40, channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockSize),
              let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else {
            throw LyricsServiceError.unavailable("No audio could be read for the spectrogram.")
        }
        defer { vDSP_destroy_fftsetup(setup) }
        let duration = Double(length) / sampleRate
        let width = Int(min(16_384, max(1, ceil(duration / 0.005))))
        let window = (0..<size).map { index in
            Float(0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(size - 1)))
        }
        let upperFrequency = min(20_000, sampleRate / 2)
        let bins = (0..<rows).map { row in
            let frequency = 20 * pow(upperFrequency / 20, 1 - Double(row) / Double(rows - 1))
            return min(Double(size / 2), frequency * Double(size) / sampleRate)
        }
        var pixels = [UInt8](repeating: 255, count: width * rows * 4)
        var real = [Float](repeating: 0, count: size)
        var imaginary = real
        var bufferStart: AVAudioFramePosition = -1
        let normalization = Float(size * size) / 16
        for column in 0..<width {
            try Task.checkCancellation()
            let center = AVAudioFramePosition((Double(column) + 0.5) * Double(length) / Double(width))
            let start = center - AVAudioFramePosition(size / 2)
            let first = max(0, start)
            let end = min(length, start + AVAudioFramePosition(size))
            if bufferStart < 0 || first < bufferStart || end > bufferStart + AVAudioFramePosition(buffer.frameLength) {
                file.framePosition = first
                try file.read(into: buffer)
                bufferStart = first
            }
            guard let channels = buffer.floatChannelData,
                  end <= bufferStart + AVAudioFramePosition(buffer.frameLength) else {
                throw LyricsServiceError.unavailable("Audio ended before the spectrogram was complete.")
            }
            for index in 0..<size {
                let frame = start + AVAudioFramePosition(index)
                var value: Float = 0
                if frame >= first, frame < end {
                    let offset = Int(frame - bufferStart)
                    for channel in 0..<channelCount { value += channels[channel][offset] }
                }
                real[index] = value.isFinite ? value / Float(channelCount) * window[index] : 0
                imaginary[index] = 0
            }
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    vDSP_fft_zip(setup, &split, 1, logSize, FFTDirection(kFFTDirection_Forward))
                }
            }
            for (row, bin) in bins.enumerated() {
                let lower = Int(bin)
                let upper = min(lower + 1, size / 2)
                let low = real[lower] * real[lower] + imaginary[lower] * imaginary[lower]
                let high = real[upper] * real[upper] + imaginary[upper] * imaginary[upper]
                let power = (low + (high - low) * Float(bin - Double(lower))) / normalization
                let level = 10 * log10(max(power, 0.000_000_001))
                let color = style.colors[style.colorIndex(decibels: level)]
                let pixel = (row * width + column) * 4
                pixels[pixel] = UInt8((color >> 16) & 255)
                pixels[pixel + 1] = UInt8((color >> 8) & 255)
                pixels[pixel + 2] = UInt8(color & 255)
            }
        }
        try Task.checkCancellation()
        return try png(pixels, width: width, height: rows)
    }

    private static func png(_ pixels: [UInt8], width: Int, height: Int) throws -> Data {
        let output = NSMutableData()
        guard let source = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let target = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw LyricsServiceError.unavailable("Couldn’t create the spectrogram image.")
        }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else {
            throw LyricsServiceError.unavailable("Couldn’t encode the spectrogram image.")
        }
        return output as Data
    }
}
