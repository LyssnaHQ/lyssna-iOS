import SwiftUI

struct DJPromptScreen: View {
    let playback: Playback

    @Environment(\.dismiss) private var dismiss
    @State private var target: String?
    @State private var text = ""
    @State private var notice: String?

    init(playback: Playback) {
        self.playback = playback
        _target = State(initialValue: playback.djPromptSession)
    }

    private var prompt: String { text.stripped }
    private var count: Int { prompt.unicodeScalars.count }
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
                    Text("\(count) / 500").font(.footnote.monospacedDigit())
                        .foregroundStyle(count > 500 ? Color.red : Color.secondary)
                    if target == nil || target != playback.djPromptSession {
                        Text("The DJ session changed. Reopen Ask DJ to send a request.")
                            .foregroundStyle(.secondary)
                    } else if count > 0, count <= 500, !valid {
                        Text("Remove unsupported control characters from your request.")
                            .foregroundStyle(.secondary)
                    }
                    Button("Send to DJ", systemImage: "paperplane", action: send)
                        .disabled(!valid || target == nil || target != playback.djPromptSession)
                }
            }
            .lyssnaPage("Ask DJ", close: { dismiss() })
            .lyssnaNotice("Ask DJ", message: $notice)
        }
    }

    private func send() {
        guard let target, target == playback.djPromptSession, valid else { return }
        var length = prompt.utf8.count
        var payload = Data([0x0A])
        while length >= 128 {
            payload.append(UInt8(length & 0x7F) | 0x80)
            length >>= 7
        }
        payload.append(UInt8(length))
        payload.append(contentsOf: prompt.utf8)
        payload.append(contentsOf: [0x10, 0x02]) // Text input
        if playback.promptDJ?(target, payload.base64EncodedString()) == true {
            dismiss()
        } else {
            notice = "Spotify couldn’t send your DJ request."
        }
    }
}
