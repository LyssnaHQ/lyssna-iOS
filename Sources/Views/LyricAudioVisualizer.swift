import SwiftUI

struct LyricAudioVisualizer: View {
    let session: LyssnaSession
    let song: Song
    let opacity: Double
    let frameRate: Int
    let fallback: LyricDocument?
    @Environment(\.scenePhase) private var phase
    @State private var window: SpectrumWindow?

    private struct SpectrumWindow {
        let range: Range<TimeInterval>
        let bands: [[Float]]

        func at(_ position: TimeInterval) -> [Float]? {
            guard range.contains(position), !bands.isEmpty else { return nil }
            let progress = (position - range.lowerBound) / (range.upperBound - range.lowerBound)
            let column = min(bands.count - 1, Int(progress * Double(bands.count)))
            return bands[column]
        }
    }

    private struct Request: Equatable {
        let uri: String
        let active: Bool
        let recordedRevision: Int
    }

    private var request: Request {
        Request(uri: song.uri, active: phase == .active, recordedRevision: session.autoCapture.savedRevision)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Double(max(1, min(30, frameRate))),
                                paused: !session.playback.playing || phase != .active)) { _ in
            let levels = session.playback.playing && session.playback.song?.uri == song.uri
                ? session.autoCapture.latestSpectrum(for: song.uri, now: ProcessInfo.processInfo.systemUptime)
                    ?? window?.at(session.playback.elapsed)
                : nil
            if let levels {
                let tint = ArtworkColors.shared.color(for: song) ?? LyssnaColor.accent
                Canvas { context, size in
                    let width = size.width / CGFloat(levels.count)
                    for (index, decibels) in levels.enumerated() {
                        let amount = CGFloat(min(1, max(0, (decibels + 65) / 51)))
                        let height = size.height * amount
                        guard height >= 1 else { continue }
                        let rect = CGRect(x: width * (CGFloat(index) + 0.19), y: size.height - height,
                                          width: width * 0.62, height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: min(4, width * 0.2)),
                                     with: .color(tint.opacity(opacity)))
                    }
                }
                .frame(height: 144)
            } else if let fallback {
                LyricPulse(playback: session.playback, lines: fallback.lines,
                           offset: session.offset + fallback.offset, opacity: opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { session.autoCapture.setSpectrumVisible(true) }
        .onDisappear { session.autoCapture.setSpectrumVisible(false) }
        .task(id: request) { [request] in
            window = nil
            guard request.active else { return }
            await followSavedAudio()
        }
    }

    private func followSavedAudio() async {
        let song = song
        let scan = Task.detached(priority: .utility) {
            CreatorRecordingCoverage(takes: CreatorTake.takes(for: song), duration: song.duration)
        }
        let coverage = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
        guard !coverage.sections.isEmpty else { return }
        var attempted: Range<TimeInterval>?
        while !Task.isCancelled {
            let position = session.playback.elapsed
            if session.playback.playing, session.playback.song?.uri == song.uri, attempted?.contains(position) != true,
               let section = coverage.sections.filter({ position >= $0.range.lowerBound && position < $0.range.upperBound })
                    .max(by: { $0.range.upperBound < $1.range.upperBound }) {
                let start = max(section.range.lowerBound, position - 0.35)
                let end = min(section.range.upperBound, start + 8)
                attempted = start..<end
                let worker = Task.detached(priority: .utility) {
                    AudioAnalysis.read(section.take.url, range: (start - section.take.offset)...(end - section.take.offset))
                }
                let analysis = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { window = analysis.map { SpectrumWindow(range: start..<end, bands: $0.bands) } }
            }
            do { try await Task.sleep(for: .milliseconds(150)) }
            catch { return }
        }
    }
}
