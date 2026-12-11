import AVFAudio
import SwiftUI

enum CreatorTimingTrace {
    static func milliseconds(_ time: TimeInterval) -> String {
        time.isFinite ? String(format: "%.0f", time * 1_000) : "invalid"
    }
}

struct CreatorTapCalibration: View {
    @Binding var offset: Int
    let trace: ((String, [String: String]) -> Void)?
    let pausePlayback: () -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var player: AVAudioPlayer?
    @State private var startTime: TimeInterval?
    @State private var remaining = 10
    @State private var taps: [Int: TimeInterval] = [:]
    @State private var result: Int?
    @State private var problem: String?

    private static let period = 0.6
    private static let duration = 10.0
    private static let minimumTaps = 6
    private static let sampleRate: UInt32 = 24_000

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    if let result {
                        LabeledContent("Saved tap offset", value: "\(result) ms")
                        Text("Creator applies this correction when you mark a timestamp.")
                    } else if startTime != nil {
                        LabeledContent("Tap with the clicks", value: "\(remaining)s left")
                    } else {
                        Text("Use the headphones or speakers you sync with. Tap along for 10 seconds. The first two clicks are a warm-up.")
                    }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                    Button(result != nil ? "Done" : startTime != nil ? "Tap" : "Start", action: press)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.space, modifiers: [])
                }
            }
            .navigationTitle("Calibrate Tap Offset")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if result == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
        .task(id: startTime) { await monitor() }
        .onDisappear { stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, startTime != nil { retry("Calibration was interrupted. Try again.") }
        }
    }

    private func press() {
        if result != nil { dismiss() }
        else if let startTime { tap(at: ProcessInfo.processInfo.systemUptime, start: startTime) }
        else { start() }
    }

    private func start() {
        guard pausePlayback() else {
            problem = "Pause Spotify before starting calibration."
            return
        }
        do {
            let player = try AVAudioPlayer(data: Self.clicks)
            guard player.prepareToPlay() else { throw CocoaError(.fileReadUnknown) }
            let lead = 0.1
            let time = ProcessInfo.processInfo.systemUptime + lead
            guard player.play(atTime: player.deviceCurrentTime + lead) else { throw CocoaError(.fileReadUnknown) }
            self.player = player
            remaining = Int(Self.duration)
            taps = [:]
            problem = nil
            startTime = time
            trace?("Metronome started", [
                "startUptimeMs": CreatorTimingTrace.milliseconds(time),
                "firstClickUptimeMs": CreatorTimingTrace.milliseconds(time + Self.period),
                "beatIntervalMs": CreatorTimingTrace.milliseconds(Self.period)
            ])
        } catch {
            retry("Couldn’t start the metronome. Try again.")
        }
    }

    private func monitor() async {
        guard let player, let startTime else { return }
        var lastBeat = -1
        while !Task.isCancelled {
            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = now - startTime - Self.period
            if trace != nil {
                let beat = Int(floor(min(elapsed, Self.duration - 0.001) / Self.period))
                if beat > lastBeat {
                    for index in (lastBeat + 1)...beat {
                        let scheduled = startTime + Double(index + 1) * Self.period
                        trace?("Metronome beat", [
                            "beat": String(index + 1), "beatUptimeMs": CreatorTimingTrace.milliseconds(scheduled),
                            "observedDelayMs": CreatorTimingTrace.milliseconds(now - scheduled),
                            "audioPositionMs": CreatorTimingTrace.milliseconds(player.currentTime)
                        ])
                    }
                    lastBeat = beat
                }
            }
            if elapsed >= Self.duration - 0.05 {
                finish()
                return
            }
            if elapsed > 0, !player.isPlaying {
                retry("Metronome audio stopped. Try again.")
                return
            }
            remaining = Int(ceil(Self.duration - max(0, elapsed)))
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func tap(at uptime: TimeInterval, start: TimeInterval) {
        let elapsed = uptime - start - Self.period
        let beat = Int(floor((elapsed + 0.15) / Self.period))
        let beatTime = Double(beat) * Self.period
        let delay = elapsed - beatTime
        let eligible = beat >= 2 && beatTime < Self.duration && elapsed < Self.duration && delay <= 0.4
        let accepted = eligible && abs(delay) < abs(taps[beat] ?? .infinity)
        if accepted { taps[beat] = delay }
        trace?(accepted ? "Tap counted" : "Tap skipped", [
            "beat": String(beat + 1), "inputUptimeMs": CreatorTimingTrace.milliseconds(uptime),
            "beatUptimeMs": CreatorTimingTrace.milliseconds(start + Self.period + beatTime),
            "delayMs": CreatorTimingTrace.milliseconds(delay)
        ])
    }

    private func finish() {
        let delays = taps.values.sorted()
        guard delays.count >= Self.minimumTaps else {
            retry("Tap with at least six clicks after the warm-up. Try again.")
            return
        }
        let center = median(delays)
        let consistent = delays.filter { abs($0 - center) <= Self.period / 8 }
        guard consistent.count >= Self.minimumTaps, consistent.count > delays.count / 2 else {
            retry("Tap timing varied too much to save an offset. Try again.")
            return
        }
        let correction = Int((-median(consistent) * 1_000).rounded())
        offset = correction
        result = correction
        trace?("Offset saved", [
            "tapOffsetMs": String(correction), "countedTaps": String(delays.count),
            "usedTaps": String(consistent.count)
        ])
        stop()
    }

    private func median(_ sorted: [TimeInterval]) -> TimeInterval {
        (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
    }

    private func retry(_ message: String) {
        trace?("Calibration could not finish", ["reason": message, "countedTaps": String(taps.count)])
        stop()
        problem = message
    }

    private func stop() {
        player?.stop()
        player = nil
        startTime = nil
    }

    private static let clicks: Data = {
        let count = UInt32((period + duration) * Double(sampleRate))
        let framesPerBeat = UInt32(period * Double(sampleRate))
        return CreatorMetronome.wave(samples: count, sampleRate: sampleRate) { index in
            guard index >= framesPerBeat else { return 0 }
            let frame = (index - framesPerBeat) % framesPerBeat
            let time = Double(frame) / Double(sampleRate)
            guard time < 0.035 else { return 0 }
            let downbeat = (index / framesPerBeat - 1).isMultiple(of: 4)
            let frequency = downbeat ? 1_250.0 : 900.0
            let volume = downbeat ? 0.12 : 0.08
            let envelope = min(1, time / 0.002) * exp(-time / 0.008)
            return Int16(32_767 * volume * envelope * sin(2 * .pi * frequency * time))
        }
    }()
}
