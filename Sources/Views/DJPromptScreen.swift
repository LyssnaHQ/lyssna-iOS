import SwiftUI

struct DJPromptScreen: View {
    let playback: Playback

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var target: String?
    @State private var text = ""
    @State private var notice: String?
    @State private var voice = DJVoiceCapture()

    init(playback: Playback) {
        self.playback = playback
        _target = State(initialValue: playback.djPromptSession)
    }

    private var prompt: String { text.stripped }
    private var count: Int { prompt.unicodeScalars.count }
    private var sessionMatches: Bool { target != nil && target == playback.djPromptSession }
    private var valid: Bool {
        (1...500).contains(count) && !prompt.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0...8, 11...12, 14...31, 127...159: true
            default: false
            }
        }
    }

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection("Music request") {
                    TextField("Describe music, artists, or a mood", text: $text, axis: .vertical)
                        .lineLimit(4...8)
                        .accessibilityLabel("DJ request")
                        .disabled(voice.phase != nil)
                    Text("\(count) / 500").font(.footnote.monospacedDigit())
                        .foregroundStyle(count > 500 ? Color.red : Color.secondary)
                    if !sessionMatches {
                        Text("The DJ session changed. Reopen Ask DJ to send a request.")
                            .foregroundStyle(.secondary)
                    } else if count > 0, count <= 500, !valid {
                        Text("Remove unsupported control characters from your request.")
                            .foregroundStyle(.secondary)
                    }
                    Button("Send to DJ", systemImage: "paperplane") { send() }
                        .disabled(!valid || !sessionMatches || voice.phase != nil)
                }
                if voice.supported {
                    LyssnaSection("Voice request") {
                        if let phase = voice.phase {
                            Text(phase.rawValue).foregroundStyle(.secondary)
                            if phase == .listening {
                                ProgressView("Microphone level", value: voice.level)
                                Button("Finish and send", systemImage: "checkmark", action: voice.finish)
                            }
                            Button("Cancel voice request", systemImage: "xmark", action: voice.cancel)
                        } else {
                            Button("Speak to DJ", systemImage: "mic", action: listen)
                                .disabled(!sessionMatches)
                            Text("English speech is transcribed on this device and sent to DJ as text.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .lyssnaPage("Ask DJ", close: { dismiss() })
            .lyssnaNotice("Ask DJ", message: $notice)
            .onChange(of: sessionMatches) { _, matches in if !matches { voice.cancel() } }
            .onChange(of: scenePhase) { _, phase in if phase == .background { voice.cancel() } }
            .onDisappear { voice.cancel() }
        }
    }

    private func listen() {
        voice.start { transcript, error in
            if let transcript {
                text = transcript
                if valid { send(voiceInput: true) }
                else { notice = "Edit the transcript to fit the 500-character request limit." }
            } else if let error {
                notice = error
            }
        }
    }

    private func send(voiceInput: Bool = false) {
        guard let target, sessionMatches, valid, voice.phase == nil else { return }
        var length = prompt.utf8.count
        var payload = Data([0x0A])
        while length >= 128 {
            payload.append(UInt8(length & 0x7F) | 0x80)
            length >>= 7
        }
        payload.append(UInt8(length))
        payload.append(contentsOf: prompt.utf8)
        payload.append(contentsOf: [0x10, voiceInput ? 0x01 : 0x02])
        if playback.promptDJ?(target, payload.base64EncodedString()) == true {
            dismiss()
        } else {
            notice = "Spotify couldn’t send your DJ request."
        }
    }
}
