import SwiftUI

struct CreatorTour: View {
    enum Action {
        case paste, audio, calibration, shortcuts, saves
    }

    let keyBindings: Data
    let finish: (Action?) -> Void
    @State private var index = 0

    private struct Step {
        let title: String
        let icon: String
        let text: String
        var action: Action? = nil
        var button: String? = nil
    }

    private var steps: [Step] {
        let keys = CreatorShortcut.bindings(keyBindings)
        func key(_ action: CreatorShortcut) -> String { (keys[action] ?? action.defaultKey).uppercased() }
        return [
            Step(title: "Start a draft", icon: "doc.text",
                 text: "Start with the current song’s lyrics, import a timed file, or paste text. Put each lyric line on its own row.",
                 action: .paste, button: "Paste lyrics"),
            Step(title: "Time lines and words", icon: "metronome",
                 text: "Play the song and select a line. Mark its start and end at the playhead. To time words or syllables, split the line into pieces and use Mark as each piece begins or ends."),
            Step(title: "Edit pieces and readings", icon: "scissors",
                 text: "Select a word to preview, replace, split, or merge it. Under Reading, you can generate romanization and set separate timestamps for its syllables."),
            Step(title: "Edit several lines", icon: "checkmark.circle",
                 text: "Use Select lines to group lyrics. Open Line actions to copy, move, or shift timing for the selection. Press and hold a section heading to select the whole section."),
            Step(title: "See the audio", icon: "waveform",
                 text: "Open local audio or record Spotify in Creator. Zoom the waveform or spectrogram, slow down local playback, and drag selected lyric boundaries in the timing lanes.",
                 action: .audio, button: "Open local audio"),
            Step(title: "Calibrate your taps", icon: "timer",
                 text: "Use the headphones or speakers you sync with. Creator measures your tap delay against a metronome and uses the saved correction when marking new timestamps.",
                 action: .calibration, button: "Calibrate tap offset"),
            Step(title: "Use a hardware keyboard", icon: "keyboard",
                 text: "Focus Keyboard timing. Use \(key(.start)) to start a word, \(key(.next)) to end it and start the next, and \(key(.end)) to end it. Arrow keys change the selection. Space plays or pauses.",
                 action: .shortcuts, button: "Configure shortcuts"),
            Step(title: "Preview, save, and share", icon: "square.and.arrow.up",
                 text: "Open Creator actions to preview your draft, use it for the song, or export TTML. Saves keeps the latest draft and dated versions. Undo and redo are in the same menu.",
                 action: .saves, button: "Open saves"),
        ]
    }

    var body: some View {
        let pages = steps
        let step = pages[index]
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label(step.title, systemImage: step.icon)
                        .font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(step.text).font(.body)
                    if let action = step.action, let button = step.button {
                        Button(button) { finish(action) }
                            .buttonStyle(LyssnaButtonStyle())
                    }
                }
                .frame(maxWidth: 500, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(24)
                .id(index)
            }
            .background(LyssnaColor.panel)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    ProgressView(value: Double(index + 1), total: Double(pages.count))
                        .accessibilityLabel("Step \(index + 1) of \(pages.count)")
                    HStack {
                        Button("Back") { index -= 1 }.disabled(index == 0)
                            .buttonStyle(LyssnaButtonStyle())
                        Spacer()
                        Button(index == pages.count - 1 ? "Done" : "Next") {
                            if index == pages.count - 1 { finish(nil) }
                            else { index += 1 }
                        }
                        .buttonStyle(LyssnaButtonStyle(primary: true))
                    }
                }
                .padding(20)
                .background(LyssnaColor.panel)
            }
            .navigationTitle("Creator Tour")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { finish(nil) } }
            }
        }
    }
}
