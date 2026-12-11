import SwiftUI

struct CreatorTempoControls: View {
    let audio: EditorAudio
    let elapsed: () -> TimeInterval
    let playing: Bool
    let audioOffset: TimeInterval
    let sourceVersion: Int
    @Binding var beat: CreatorBeat?
    @Binding var subdivision: Int
    @Binding var snap: Bool
    @Binding var click: Bool

    @State private var taps = CreatorBeatTapSequence()
    @State private var candidates = [CreatorTempoAnalysis.Candidate]()
    @State private var analysis: Task<Void, Never>?
    @State private var message: String?

    var body: some View {
        DisclosureGroup {
            HStack(spacing: 12) {
                Button("Tap tempo", systemImage: "hand.tap") {
                    taps.tap(wall: ProcessInfo.processInfo.systemUptime, songTime: playing ? elapsed() : nil)
                }
                if let tapped = taps.estimate(fallbackAnchor: elapsed()) {
                    Button("Use \(bpmLabel(tapped.bpm))") { beat = tapped }
                } else if taps.count > 0 {
                    Text("\(taps.count) taps").font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            if audio.loaded {
                Button(analysis == nil ? "Find BPM in audio" : "Analyzing audio…", systemImage: "waveform", action: search)
                    .disabled(analysis != nil)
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
                Picker("Beat division", selection: $subdivision) {
                    ForEach([1, 2, 3, 4, 8], id: \.self) { Text($0 == 1 ? "Whole beats" : "\($0) per beat").tag($0) }
                }
                Toggle("Snap timing marks to beat", isOn: $snap)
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
        "\(bpm.formatted(.number.precision(.fractionLength(0...2)))) BPM"
    }

    private func search() {
        guard analysis == nil else { return }
        message = nil
        candidates = []
        analysis = Task {
            do {
                let results = try await audio.findTempos()
                guard !Task.isCancelled else { return }
                candidates = results
                if results.isEmpty { message = "No steady beat found. Try a longer clip or tap the tempo." }
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
            if !Task.isCancelled { analysis = nil }
        }
    }
}
