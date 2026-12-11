import SwiftUI

struct DJPromptScreen: View {
    let playback: Playback
    let playlist: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var target: String?
    @State private var text = ""
    @State private var notice: String?
    @State private var voice = DJVoiceCapture()
    @State private var pending: Request?
    @State private var waitingForIntro = false

    private struct Request: Equatable {
        let id = UUID()
        let payload: String
    }

    init(playback: Playback, playlist: String? = nil) {
        self.playback = playback
        self.playlist = playlist
        _target = State(initialValue: playback.djPromptSession)
    }

    private var prompt: String { text.stripped }
    private var count: Int { prompt.unicodeScalars.count }
    private var sessionMatches: Bool { target != nil && target == playback.djPromptSession }
    private var canRequest: Bool { playlist == nil ? sessionMatches : playback.startDJPlaylist != nil }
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
                        .disabled(voice.phase != nil || pending != nil)
                    Text("\(count) / 500").font(.footnote.monospacedDigit())
                        .foregroundStyle(count > 500 ? Color.red : Color.secondary)
                    if pending != nil {
                        ProgressView(waitingForIntro ? "Waiting for DJ’s intro" : "Starting Spotify DJ")
                    } else if !canRequest {
                        Text("The DJ session changed. Reopen Ask DJ to send a request.")
                            .foregroundStyle(.secondary)
                    } else if count > 0, count <= 500, !valid {
                        Text("Remove unsupported control characters from your request.")
                            .foregroundStyle(.secondary)
                    }
                    Button("Send to DJ", systemImage: "paperplane") { send() }
                        .disabled(!valid || !canRequest || voice.phase != nil || pending != nil)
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
                                .disabled(!canRequest || pending != nil)
                            Text("English speech is transcribed on this device and sent to DJ as text.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .lyssnaPage("Ask DJ", close: { dismiss() })
            .lyssnaNotice("Ask DJ", message: $notice)
            .task(id: pending) {
                if let pending, let playlist { await startDJ(in: playlist, request: pending) }
            }
            .onChange(of: canRequest) { _, ready in if !ready { voice.cancel() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    voice.cancel()
                    pending = nil
                }
            }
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
        guard canRequest, valid, voice.phase == nil, pending == nil else { return }
        var length = prompt.utf8.count
        var payload = Data([0x0A])
        while length >= 128 {
            payload.append(UInt8(length & 0x7F) | 0x80)
            length >>= 7
        }
        payload.append(UInt8(length))
        payload.append(contentsOf: prompt.utf8)
        payload.append(contentsOf: [0x10, voiceInput ? 0x01 : 0x02])
        let encoded = payload.base64EncodedString()
        if let playlist {
            if playback.playlistURI == playlist, let session = playback.djPromptSession {
                dispatch(encoded, session: session)
            } else {
                pending = Request(payload: encoded)
            }
        } else if let target {
            dispatch(encoded, session: target)
        }
    }

    private func dispatch(_ payload: String, session: String) {
        if playback.promptDJ?(session, payload) == true {
            dismiss()
        } else {
            notice = "Spotify couldn’t send your DJ request."
        }
    }

    @MainActor private func startDJ(in playlist: String, request: Request) async {
        waitingForIntro = false
        defer {
            if pending == request {
                pending = nil
                waitingForIntro = false
            }
        }
        if playback.playlistURI != playlist || !playback.playing {
            guard playback.startDJPlaylist?(playlist) == true else {
                notice = "Spotify couldn’t start this DJ playlist."
                return
            }
        }
        let clock = ContinuousClock()
        let ready = clock.now + .seconds(8)
        while !Task.isCancelled, clock.now < ready {
            if playback.playlistURI == playlist, let session = playback.djPromptSession {
                waitingForIntro = playback.narrating
                let intro = clock.now + .seconds(25)
                while !Task.isCancelled, clock.now < intro {
                    guard playback.playlistURI == playlist,
                          playback.djPromptSession == nil || playback.djPromptSession == session else {
                        notice = "The DJ session changed. Try again."
                        return
                    }
                    if !playback.narrating, playback.djPromptSession == session {
                        if pending == request { dispatch(request.payload, session: session) }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }
                if !Task.isCancelled { notice = "DJ’s intro hasn’t finished. Try again once a song starts." }
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if !Task.isCancelled { notice = "Spotify didn’t enable requests for this DJ playlist." }
    }
}
