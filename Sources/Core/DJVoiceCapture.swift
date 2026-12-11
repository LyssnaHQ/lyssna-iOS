import AVFoundation
import Observation
import Speech

@MainActor @Observable final class DJVoiceCapture {
    enum Phase: String {
        case permission = "Waiting for microphone and speech permissions…"
        case listening = "Listening… Pause or tap Finish when you’re done."
        case transcribing = "Transcribing on this device…"
    }

    private(set) var phase: Phase?
    private(set) var level: Double = 0
    var supported: Bool { recognizer?.supportsOnDeviceRecognition == true }

    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognition: SFSpeechRecognitionTask?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var session: UUID?
    @ObservationIgnored private var completion: ((String?, String?) -> Void)?
    @ObservationIgnored private var previousAudio: AudioConfiguration?
    @ObservationIgnored private var recordingAudio: AudioConfiguration?
    @ObservationIgnored private var transcript = ""
    @ObservationIgnored private var started = 0.0
    @ObservationIgnored private var lastChange = 0.0
    private struct AudioConfiguration: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let policy: AVAudioSession.RouteSharingPolicy
        let options: AVAudioSession.CategoryOptions

        init(_ audio: AVAudioSession) {
            category = audio.category
            mode = audio.mode
            policy = audio.routeSharingPolicy
            options = audio.categoryOptions
        }

        func restore(to audio: AVAudioSession) throws {
            try audio.setCategory(category, mode: mode, policy: policy, options: options)
        }
    }

    func start(completion: @escaping (String?, String?) -> Void) {
        guard phase == nil, supported else { return }
        let id = UUID()
        session = id
        self.completion = completion
        phase = .permission
        Task {
            let speech = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard session == id else { return }
            guard speech == .authorized else {
                complete(error: "Allow Speech Recognition for Lyssna in Settings to use voice requests.")
                return
            }
            let microphone = await AVAudioApplication.requestRecordPermission()
            guard session == id else { return }
            guard microphone else {
                complete(error: "Allow microphone access for Lyssna in Settings to use voice requests.")
                return
            }
            guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
                complete(error: "On-device English speech recognition is unavailable.")
                return
            }
            do {
                try beginRecording(recognizer: recognizer, id: id)
            } catch {
                complete(error: "Couldn’t start the microphone. Try again or type your request.")
            }
        }
    }

    func finish() {
        guard phase == .listening else { return }
        phase = .transcribing
        stopRecording()
        request?.endAudio()
        lastChange = ProcessInfo.processInfo.systemUptime
    }

    func cancel() {
        completion = nil
        complete()
    }

    private func beginRecording(recognizer: SFSpeechRecognizer, id: UUID) throws {
        let audio = AVAudioSession.sharedInstance()
        previousAudio = AudioConfiguration(audio)
        try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        recordingAudio = AudioConfiguration(audio)
        try audio.setActive(true)

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            complete(error: "No microphone input is available.")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        self.request = request
        self.engine = engine
        input.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var peak: Float = 0
            for index in stride(from: 0, to: Int(buffer.frameLength), by: 16) {
                peak = max(peak, abs(samples[index]))
            }
            let level = Double(min(1, peak * 4))
            Task { @MainActor [weak self] in
                guard self?.session == id, self?.phase == .listening else { return }
                self?.level = level
            }
        }
        try engine.start()

        phase = .listening
        started = ProcessInfo.processInfo.systemUptime
        lastChange = started
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString.stripped
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.session == id else { return }
                if let text, !text.isEmpty, text != self.transcript {
                    self.transcript = text
                    if self.phase == .listening { self.lastChange = ProcessInfo.processInfo.systemUptime }
                }
                if final {
                    self.completeTranscript()
                } else if failed {
                    self.complete(error: "Couldn’t recognize your request. Try again or type it.")
                }
            }
        }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.session == id else { return }
                self.checkDeadline()
            }
        }
    }

    private func checkDeadline() {
        let now = ProcessInfo.processInfo.systemUptime
        switch phase {
        case .listening:
            if now - started >= 15 || (!transcript.isEmpty && now - lastChange >= 1.6) {
                finish()
            } else if transcript.isEmpty, now - started >= 7 {
                complete(error: "No speech detected. Try again or type your request.")
            }
        case .transcribing where now - lastChange >= 3:
            complete(error: "Voice recognition timed out. Try again or type your request.")
        default:
            break
        }
    }

    private func completeTranscript() {
        if transcript.isEmpty { complete(error: "No speech detected. Try again or type your request.") }
        else { complete(text: transcript) }
    }

    private func stopRecording() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        let audio = AVAudioSession.sharedInstance()
        if let previousAudio, recordingAudio == AudioConfiguration(audio) {
            try? previousAudio.restore(to: audio)
        }
        previousAudio = nil
        recordingAudio = nil
        level = 0
    }

    private func complete(text: String? = nil, error: String? = nil) {
        session = nil
        timer?.cancel()
        timer = nil
        stopRecording()
        recognition?.cancel()
        recognition = nil
        request = nil
        transcript = ""
        phase = nil
        let callback = completion
        completion = nil
        callback?(text, error)
    }
}
