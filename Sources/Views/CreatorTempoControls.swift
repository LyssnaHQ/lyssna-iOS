import SwiftUI

struct CreatorTempoControls: View {
    let audio: EditorAudio
    let elapsed: () -> TimeInterval
    let playing: Bool
    let audioOffset: TimeInterval
    let sourceVersion: Int
    @Binding var beat: CreatorBeat?
    @Binding var automatic: Bool
    @Binding var subdivision: Int
    @Binding var click: Bool

    @State private var taps = CreatorBeatTapSequence()
    @State private var candidates = [CreatorTempoAnalysis.Candidate]()
    @State private var analysis: Task<Void, Never>?
    @State private var message: String?

    var body: some View {
        let tapped = taps.estimate()
        DisclosureGroup {
            Toggle("Auto Detect BPM", isOn: $automatic)
            HStack(spacing: 12) {
                Button("Tap tempo", systemImage: "hand.tap") {
                    taps.tap(wall: ProcessInfo.processInfo.systemUptime, songTime: playing ? elapsed() : nil)
                }
                if let tapped {
                    Button("Use \(bpmLabel(tapped.bpm))") {
                        beat = CreatorBeat(bpm: tapped.bpm, anchor: tapped.anchor ?? beat?.anchor ?? elapsed())
                    }
                } else if taps.count > 0 {
                    Text("\(taps.count) taps").font(.caption).foregroundStyle(.secondary)
                }
                if taps.count > 0 {
                    Button("Reset taps", systemImage: "arrow.counterclockwise") { taps.reset() }
                        .labelStyle(.iconOnly)
                }
            }
            .buttonStyle(.borderless)
            if audio.loaded {
                Button(analysis == nil ? "Find BPM in audio" : "Analyzing audio…", systemImage: "waveform") { search() }
                    .disabled(analysis != nil)
                if let tapped {
                    Button("Refine taps with audio", systemImage: "waveform.path") { search(near: tapped) }
                        .disabled(analysis != nil)
                }
            }
            if !candidates.isEmpty {
                ForEach(candidates) { candidate in
                    Button(bpmLabel(candidate.beat.bpm), systemImage: "waveform.path") {
                        var chosen = candidate.beat
                        chosen.anchor += audioOffset
                        beat = chosen
                        candidates = []
                    }
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if let beat {
                TextField("Beats per minute", value: tempo(field: \.bpm, fallback: beat.bpm,
                          bounds: CreatorBeat.range), format: .number.precision(.fractionLength(0...2)))
                    .keyboardType(.decimalPad)
                TextField("Beat anchor in seconds", value: tempo(field: \.anchor, fallback: beat.anchor,
                          bounds: -2...604_800), format: .number.precision(.fractionLength(0...3)))
                    .keyboardType(.numbersAndPunctuation)
                Button("Set beat at playhead", systemImage: "scope") { self.beat?.anchor = elapsed() }
                HStack {
                    Button("Half BPM") { self.beat?.bpm = beat.bpm / 2 }
                        .disabled(!CreatorBeat.range.contains(beat.bpm / 2))
                    Button("Double BPM") { self.beat?.bpm = beat.bpm * 2 }
                        .disabled(!CreatorBeat.range.contains(beat.bpm * 2))
                }
                .buttonStyle(.borderless)
                Picker("Beat division", selection: $subdivision) {
                    ForEach([1, 2, 3, 4, 8], id: \.self) { Text($0 == 1 ? "Whole beats" : "\($0) per beat").tag($0) }
                }
                Toggle("Metronome", isOn: $click)
                Button("Clear tempo", systemImage: "xmark.circle") { self.beat = nil }
            } else {
                Button("Set tempo manually", systemImage: "metronome") { beat = CreatorBeat(anchor: elapsed()) }
            }
        } label: {
            Label(beat.map { "Tempo · \(bpmLabel($0.bpm))" } ?? "Tempo and beat grid", systemImage: "metronome")
        }
        .onChange(of: sourceVersion) {
            analysis?.cancel()
            analysis = nil
            candidates = []
            taps.reset()
            message = nil
        }
        .onDisappear { analysis?.cancel(); analysis = nil }
    }

    private func tempo(field: WritableKeyPath<CreatorBeat, Double>, fallback: Double,
                       bounds: ClosedRange<Double>) -> Binding<Double> {
        Binding(get: { beat?[keyPath: field] ?? fallback }, set: {
            if bounds.contains($0) { beat?[keyPath: field] = $0 }
        })
    }

    private func bpmLabel(_ bpm: Double) -> String {
        "\(bpm.formatted(.number.precision(.fractionLength(0)))) BPM"
    }

    private func search(near taps: CreatorBeatTapSequence.Estimate? = nil) {
        guard analysis == nil else { return }
        var localTaps = taps
        localTaps?.anchor = taps?.anchor.map { $0 - audioOffset }
        let hint = localTaps
        message = nil
        candidates = []
        analysis = Task {
            do {
                let results = try await audio.findTempos(near: hint)
                guard !Task.isCancelled else { return }
                candidates = results
                if results.isEmpty {
                    message = hint == nil ? "No steady beat found. Try a longer clip or tap the tempo." :
                        "The audio doesn’t confirm that tempo. You can still use your taps."
                }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            if !Task.isCancelled { analysis = nil }
        }
    }
}
