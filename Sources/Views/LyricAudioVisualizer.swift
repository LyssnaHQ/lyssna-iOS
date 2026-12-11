import SwiftUI
import UIKit

@MainActor final class LyricSpectrumSurface {
    nonisolated static let barFill: CGFloat = 0.62
    private weak var view: UIView?
    private var heights = [CGFloat]()
    private var rise = [CGFloat]()
    private var stamp: TimeInterval = 0

    func update(view: UIView, heights: [CGFloat], stamp: TimeInterval) {
        let delta = stamp - self.stamp
        if self.view === view, self.heights.count == heights.count, delta >= 0.004, delta < 0.25 {
            rise = zip(heights, self.heights).map { ($0 - $1) / CGFloat(delta) }
        } else {
            rise = Array(repeating: 0, count: heights.count)
        }
        self.view = view
        self.heights = heights
        self.stamp = stamp
    }

    func frame(in field: UIView, at stamp: TimeInterval) -> LyricSpectrumFrame? {
        guard let view, let window = view.window, window === field.window,
              abs(stamp - self.stamp) < 0.25, !heights.isEmpty else { return nil }
        let bounds = field.convert(view.bounds, from: view)
        guard bounds.width > 0, bounds.height > 0, bounds.intersects(field.bounds) else { return nil }
        return LyricSpectrumFrame(bounds: bounds, heights: heights, rise: rise)
    }
}

struct LyricSpectrumFrame {
    let bounds: CGRect
    let heights: [CGFloat]
    let rise: [CGFloat]

    func contact(center: CGPoint, ink: CGRect, angle: CGFloat) -> (depth: CGFloat, offset: CGFloat, rise: CGFloat)? {
        let transform = CGAffineTransform(rotationAngle: angle).concatenating(.init(translationX: center.x, y: center.y))
        let box = ink.applying(transform)
        guard box.intersects(bounds) else { return nil }
        let slot = bounds.width / CGFloat(heights.count)
        let first = max(0, Int(floor((max(box.minX, bounds.minX) - bounds.minX) / slot)))
        let last = min(heights.count - 1, Int(floor((min(box.maxX, bounds.maxX) - bounds.minX) / slot)))
        guard first <= last else { return nil }
        let corners = [
            CGPoint(x: ink.minX, y: ink.minY), CGPoint(x: ink.maxX, y: ink.minY),
            CGPoint(x: ink.maxX, y: ink.maxY), CGPoint(x: ink.minX, y: ink.maxY)
        ].map { $0.applying(transform) }

        var depth: CGFloat = 0
        var sumX: CGFloat = 0
        var speed: CGFloat = 0
        var count: CGFloat = 0
        for index in first...last {
            let height = heights[index] * bounds.height
            let top = bounds.maxY - height
            guard height >= 1, top < box.maxY else { continue }
            let barWidth = slot * LyricSpectrumSurface.barFill
            let left = bounds.minX + slot * (CGFloat(index) + (1 - LyricSpectrumSurface.barFill) / 2)
            let right = left + barWidth
            let foot = lowestPoint(corners, from: left, through: right, centerX: center.x)
            let penetration = foot.y - top
            guard penetration > 0 else { continue }
            if count == 0 || penetration > depth + 0.5 {
                depth = penetration
                sumX = foot.x
                speed = rise[index]
                count = 1
            } else if penetration >= depth - 0.5 {
                depth = max(depth, penetration)
                sumX += foot.x
                speed = max(speed, rise[index])
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let offset = (center.x - sumX / count) / max(box.width / 2, slot)
        return (depth, min(1, max(-1, offset)), speed * bounds.height)
    }

    private func lowestPoint(_ corners: [CGPoint], from left: CGFloat, through right: CGFloat, centerX: CGFloat) -> CGPoint {
        var foot = CGPoint(x: min(right, max(left, centerX)), y: -.infinity)
        for index in corners.indices {
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            if (left...right).contains(a.x), a.y > foot.y { foot = a }
            for edge in [left, right] where edge > min(a.x, b.x) && edge < max(a.x, b.x) {
                let y = a.y + (b.y - a.y) * (edge - a.x) / (b.x - a.x)
                if y > foot.y { foot = CGPoint(x: edge, y: y) }
            }
        }
        // A level bottom edge should push straight up when centered over a bar.
        if corners[2].y == corners[3].y { foot.x = min(right, max(left, centerX)) }
        return foot
    }
}

private struct LyricSpectrumMarker: UIViewRepresentable {
    let surface: LyricSpectrumSurface
    let heights: [CGFloat]
    let stamp: TimeInterval

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        surface.update(view: view, heights: heights, stamp: stamp)
    }
}

struct LyricAudioVisualizer: View {
    let session: LyssnaSession
    let song: Song
    let opacity: Double
    let frameRate: Int
    let fallback: LyricDocument?
    let surface: LyricSpectrumSurface?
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
            let stamp = CACurrentMediaTime()
            let levels = session.playback.playing && phase == .active && session.playback.song?.uri == song.uri
                ? session.autoCapture.latestSpectrum(for: song.uri, now: ProcessInfo.processInfo.systemUptime)
                    ?? window?.at(session.playback.elapsed)
                : nil
            if let levels, !levels.isEmpty {
                let heights = levels.map { CGFloat(min(1, max(0, ($0 + 65) / 51))) }
                let tint = ArtworkColors.shared.color(for: song) ?? LyssnaColor.accent
                Canvas { context, size in
                    let width = size.width / CGFloat(heights.count)
                    let fill = LyricSpectrumSurface.barFill
                    for (index, amount) in heights.enumerated() {
                        let height = size.height * amount
                        guard height >= 1 else { continue }
                        let rect = CGRect(x: width * (CGFloat(index) + (1 - fill) / 2), y: size.height - height,
                                          width: width * fill, height: height)
                        context.fill(Path(roundedRect: rect, cornerRadius: min(4, width * 0.2)),
                                     with: .color(tint.opacity(opacity)))
                    }
                }
                .frame(height: 144)
                .background {
                    if let surface {
                        LyricSpectrumMarker(surface: surface, heights: heights, stamp: stamp)
                    }
                }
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
