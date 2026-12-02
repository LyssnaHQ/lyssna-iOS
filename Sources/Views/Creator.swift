import SwiftUI
import UniformTypeIdentifiers

struct CreatorScreen: View {
    let session: LyssnaSession

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var audio = EditorAudio()
    @State private var document = LyricDocument()
    @State private var song: Song?
    @State private var selected: UUID?
    @State private var wordIndex = 0
    @State private var wordText = ""
    @State private var useLocalAudio = false
    @State private var spectrogram = false
    @State private var scrub: Double?
    @State private var showTextEditor = false
    @State private var pastedLyrics = ""
    @State private var showPreview = false
    @State private var showSaves = false
    @State private var reviewer = false
    @State private var showImport = false
    @State private var importAudio = false
    @State private var showExport = false
    @State private var export: LyssnaFile?
    @State private var notice: String?
    @State private var showSubmit = false
    @State private var submitting = false
    @State private var dirty = false

    private var matchesHost: Bool { song?.uri == session.playback.song?.uri && song != nil }
    private var live: Bool { useLocalAudio ? audio.playing : matchesHost && session.playback.playing }
    private var duration: Double {
        max(0, useLocalAudio ? audio.duration : song?.duration ?? 0)
    }
    private var elapsed: Double {
        useLocalAudio ? audio.elapsed : (matchesHost ? session.playback.elapsed : 0)
    }
    private var canControl: Bool { useLocalAudio ? audio.loaded : matchesHost }
    private var selectedIndex: Int? { document.lines.firstIndex { $0.id == selected } }

    var body: some View {
        NavigationStack {
            Form {
                if let song {
                    Section {
                        LabeledContent("Song", value: song.title)
                        if !matchesHost && !useLocalAudio {
                            Text("Return to this song or open a local audio file to keep timing.").foregroundStyle(.secondary)
                        }
                        transport
                    }
                    input
                    lineList
                    if let index = selectedIndex {
                        let line = document.lines[index]
                        lineTiming(line, index: index)
                        wordTiming(index)
                        reading(line)
                    }
                } else {
                    ContentUnavailableView("Play a song", systemImage: "music.note")
                }
            }
            .navigationTitle("TTML Creator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { saveDraft(); dismiss() }
                }
                ToolbarItem(placement: .primaryAction) { actions }
            }
        }
        .preferredColorScheme(.dark)
        .task { start() }
        .onDisappear { saveDraft(); audio.close() }
        .task(id: document) {
            guard dirty else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { saveDraft() }
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: importAudio ? [.audio] : lyricTypes) { result in
            Task { await readFile(result) }
        }
        .fileExporter(isPresented: $showExport, document: export, contentType: .xml, defaultFilename: song?.title ?? "Timed Lyrics") { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .sheet(isPresented: $showTextEditor) { pasteSheet }
        .sheet(isPresented: $showPreview) { previewSheet }
        .sheet(isPresented: $showSaves) { savesSheet }
        .alert("TTML Creator", isPresented: present($notice), actions: {
            Button("OK", role: .cancel) { notice = nil }
        }, message: { Text(notice ?? "") })
        .confirmationDialog("Submit lyrics to Lyssna?", isPresented: $showSubmit, titleVisibility: .visible) {
            Button("Submit to Lyssna") { send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This uploads the timed lyrics and Spotify song metadata to Lyssna for publication or review.")
        }
    }

    private var input: some View {
        Section("Start from") {
            Button("Current lyrics", systemImage: "text.quote") {
                if let current = session.document, matchesHost { replace(with: current) }
            }
            .disabled(!matchesHost || session.document == nil)
            Button("Import lyrics", systemImage: "doc.badge.plus") { importAudio = false; showImport = true }
            Button("Paste text", systemImage: "clipboard") {
                pastedLyrics = document.lines.map(\.text).joined(separator: "\n")
                showTextEditor = true
            }
        }
    }

    private var lineList: some View {
        Section("Lines · \(document.lines.count)") {
            ForEach(document.lines) { line in
                Button {
                    select(line)
                } label: {
                    HStack {
                        Image(systemName: line.id == selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(line.id == selected ? LyssnaColor.mint : Color.secondary)
                        Text(line.text.isEmpty ? "Untitled line" : line.text).lineLimit(2).foregroundStyle(.primary)
                        Spacer()
                        if line.end > line.start {
                            Text(String(format: "%.2f", line.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(line.id == selected ? [.isSelected] : [])
            }
            .onDelete { offsets in
                document.lines.remove(atOffsets: offsets)
                if selectedIndex == nil { select(document.lines.first) }
                changed()
            }
            Button("Add line", systemImage: "plus") {
                let line = LyricLine(text: "")
                document.lines.append(line)
                select(line)
                changed()
            }
        }
    }

    private func lineTiming(_ line: LyricLine, index: Int) -> some View {
        Section("Selected line") {
            TextField("Lyric text", text: lineField(line, \.text), axis: .vertical)
            Picker("Voice", selection: lineField(line, \.singer)) {
                ForEach(Singer.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Backing vocal", isOn: lineField(line, \.backing))
            TextField("Section label", text: Binding(get: {
                lineField(line, \.section).wrappedValue ?? ""
            }, set: { value in
                lineField(line, \.section).wrappedValue = value.isEmpty ? nil : value
            }))
            HStack {
                Button("Mark start", systemImage: "flag") { markStart() }
                    .disabled(!canControl)
                Spacer()
                Button("Mark end", systemImage: "flag.checkered") { markEnd() }
                    .disabled(!canControl)
            }
            .buttonStyle(.borderless)
            timestamp("Start", value: lineField(line, \.start))
            timestamp("End", value: lineField(line, \.end))
            HStack {
                Button("Previous line", systemImage: "chevron.up") { select(document.lines[index - 1]) }
                    .disabled(index == 0)
                Spacer()
                Button("Next line", systemImage: "chevron.down") { select(document.lines[index + 1]) }
                    .disabled(index + 1 >= document.lines.count)
            }
            .buttonStyle(.borderless)
        }
    }

    private func wordTiming(_ index: Int) -> some View {
        Section {
            TextField("Words or syllables", text: $wordText, axis: .vertical)
            Button("Prepare timing", systemImage: "scissors") { prepareWords() }
                .disabled(wordText.stripped.isEmpty)
            let words = document.lines[index].words
            if !words.isEmpty {
                Text(words.indices.contains(wordIndex) ? "Next · \(words[wordIndex].text.stripped)" : "Timing marked")
                    .font(.subheadline.weight(.semibold))
                HStack {
                    Button(wordIndex < words.count ? "Mark onset" : "Mark last end", systemImage: "metronome") { markWord() }
                        .disabled(!canControl || wordIndex > words.count)
                    Spacer()
                    Button("Restart timing", systemImage: "arrow.counterclockwise") { prepareWords() }
                }
                .buttonStyle(.borderless)
                ForEach(Array(words.enumerated()), id: \.offset) { wordIndex, word in
                    LabeledContent(word.text.stripped, value: String(format: "%.2f–%.2f s", word.start, word.end))
                        .font(.caption.monospacedDigit())
                }
            }
        } header: {
            Text("Words and syllables")
        } footer: {
            Text("Separate syllables with |. Tap once at each onset, then mark the last end.")
        }
    }

    private func reading(_ line: LyricLine) -> some View {
        Section("Reading") {
            TextField("Translation", text: lineField(line, \.translation), axis: .vertical)
            TextField("Romanization", text: lineField(line, \.romanization), axis: .vertical)
        }
    }

    private var transport: some View {
        Group {
            Button("Open local audio", systemImage: "waveform.badge.plus") { importAudio = true; showImport = true }
            if audio.loaded {
                Toggle("Use \(audio.name ?? "local audio")", isOn: $useLocalAudio)
                    .onChange(of: useLocalAudio) { _, enabled in if !enabled { audio.pause() } }
                if useLocalAudio {
                    Picker("Playback speed", selection: $audio.rate) {
                        ForEach([Float(0.5), 0.65, 0.8, 1, 1.2], id: \.self) { rate in
                            Text("\(rate, specifier: "%.2f")×").tag(rate)
                        }
                    }
                    Toggle("Spectrogram", isOn: $spectrogram)
                }
            }
            TimelineView(.animation(minimumInterval: 0.08, paused: !live)) { _ in
                let time = scrub ?? elapsed
                if useLocalAudio, let analysis = audio.waveform {
                    EditorWaveform(analysis: analysis, spectrogram: spectrogram, progress: duration > 0 ? time / duration : 0)
                }
                if duration > 0 {
                    Slider(value: Binding(get: { min(max(time, 0), duration) }, set: { scrub = $0 }),
                           in: 0...duration, onEditingChanged: { editing in
                        if !editing, let scrub {
                            seek(scrub)
                            self.scrub = nil
                        }
                    })
                    .accessibilityLabel("Editor playback position")
                }
                HStack(spacing: 14) {
                    Button { seek(max(0, elapsed - 3)) } label: {
                        Image(systemName: "gobackward.5").frame(minWidth: 36, minHeight: 35)
                    }.accessibilityLabel("Back three seconds")
                    Button { togglePlayback() } label: {
                        Image(systemName: live ? "pause.fill" : "play.fill").frame(minWidth: 36, minHeight: 35)
                    }.accessibilityLabel(live ? "Pause" : "Play")
                    Button { seek(min(duration, elapsed + 3)) } label: {
                        Image(systemName: "goforward.5").frame(minWidth: 36, minHeight: 35)
                    }.accessibilityLabel("Forward three seconds")
                    Spacer()
                    Text(String(format: "%.2f / %.2f s", time, duration)).font(.footnote.monospacedDigit())
                }
                .buttonStyle(.borderless)
                .disabled(!canControl)
            }
        }
    }

    private var actions: some View {
        Menu {
            Button("Preview lyrics", systemImage: "eye") { showPreview = true }.disabled(!document.usable)
            Button("Preview in lyrics stage", systemImage: "rectangle.inset.filled") { previewOnStage() }
                .disabled(!document.usable || !matchesHost)
            Button("Use for this song", systemImage: "checkmark.circle") { useForSong() }.disabled(song == nil || !document.usable)
            Button("Saves", systemImage: "clock.arrow.circlepath") { saveDraft(); showSaves = true }.disabled(song == nil)
            Section {
                Button("Copy TTML", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = LyricFiles.ttml(prepared(), song: song)
                }.disabled(!document.usable)
                Button("Export TTML", systemImage: "square.and.arrow.up") {
                    export = LyssnaFile(Data(LyricFiles.ttml(prepared(), song: song).utf8))
                    showExport = true
                }.disabled(!document.usable)
                if !session.preview {
                    Button("Submit to Lyssna", systemImage: "paperplane") { showSubmit = true }
                        .disabled(document.timing == .text || !document.usable || submitting)
                }
            }
        } label: { Label("Creator actions", systemImage: "ellipsis.circle") }
    }

    private var pasteSheet: some View {
        NavigationStack {
            TextEditor(text: $pastedLyrics)
                .padding()
                .navigationTitle("Paste lyrics")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showTextEditor = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Use text") {
                            let lines = pastedLyrics.split(whereSeparator: \.isNewline).map { LyricLine(text: String($0)) }
                            replace(with: LyricDocument(lines: lines))
                            showTextEditor = false
                        }.disabled(pastedLyrics.stripped.isEmpty)
                    }
                }
        }
    }

    private var previewSheet: some View {
        let preview = prepared()
        return NavigationStack {
            TimelineView(.animation(minimumInterval: reduceMotion ? 0.12 : 1 / 30, paused: !live)) { _ in
                LyricReader(document: preview, time: elapsed - document.offset, settings: session.preferences.values,
                            reviewing: reviewer, seek: { seek($0 + document.offset) })
                    .padding(.horizontal, 17)
            }
            .background {
                StageBackdrop(song: song, background: session.preferences.values.background, motionCover: session.motionCover,
                              gravity: false, focus: .zero)
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Toggle("Reviewer", isOn: $reviewer)
                    Button(live ? "Pause" : "Play", systemImage: live ? "pause.fill" : "play.fill") { togglePlayback() }
                        .buttonStyle(.bordered)
                        .disabled(!canControl)
                }
                .padding(13)
                .background(.regularMaterial)
            }
            .navigationTitle("Draft preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showPreview = false } } }
        }
    }

    private var savesSheet: some View {
        NavigationStack {
            List {
                if let song {
                    ForEach(session.library.drafts(for: song)) { draft in
                        Button {
                            replace(with: draft.document)
                            showSaves = false
                        } label: {
                            VStack(alignment: .leading) {
                                Text(draft.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                Text("\(draft.document.lines.count) lines · \(draft.document.timing.title)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Saved drafts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSaves = false } } }
        }
    }

    private func start() {
        guard song == nil, let current = session.playback.song else { return }
        song = current
        document = session.library.drafts(for: current).first?.document ?? session.document ?? LyricDocument()
        select(document.lines.first)
    }

    private func replace(with document: LyricDocument) {
        self.document = document
        select(document.lines.first)
        changed()
    }

    private func select(_ line: LyricLine?) {
        selected = line?.id
        wordIndex = (line?.words.isEmpty != false ? 0 : (line?.words.count ?? 0) + 1)
        wordText = line?.text ?? ""
    }

    private func lineField<Value>(_ captured: LyricLine, _ key: WritableKeyPath<LyricLine, Value>) -> Binding<Value> {
        Binding(get: {
            (document.lines.first { $0.id == captured.id } ?? captured)[keyPath: key]
        }, set: { value in
            guard let index = document.lines.firstIndex(where: { $0.id == captured.id }) else { return }
            document.lines[index][keyPath: key] = value
            if key == \LyricLine.text {
                document.lines[index].words.removeAll()
                if captured.id == selected {
                    wordText = document.lines[index].text
                    wordIndex = 0
                }
            }
            if key == \LyricLine.romanization { document.lines[index].romanizedWords = nil }
            changed()
        })
    }

    private func timestamp(_ title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number.precision(.fractionLength(2)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .font(.body.monospacedDigit())
            Text("s").foregroundStyle(.secondary)
        }
    }

    private func markStart() {
        guard let index = selectedIndex else { return }
        document.lines[index].start = max(0, elapsed)
        changed()
    }

    private func markEnd() {
        guard let index = selectedIndex else { return }
        document.lines[index].end = max(document.lines[index].start + 0.02, elapsed)
        changed()
    }

    private func prepareWords() {
        guard let index = selectedIndex else { return }
        let pieces = wordText.split(whereSeparator: \.isWhitespace).enumerated().flatMap { wordIndex, word in
            word.split(separator: "|").enumerated().map { pieceIndex, piece in
                (wordIndex > 0 && pieceIndex == 0 ? " " : "") + piece
            }
        }
        guard !pieces.isEmpty else { return }
        document.lines[index].text = pieces.joined()
        document.lines[index].words = pieces.map { LyricWord(text: $0, start: 0, end: 0) }
        wordIndex = 0
        changed()
    }

    private func markWord() {
        guard let line = selectedIndex else { return }
        let count = document.lines[line].words.count
        guard wordIndex <= count, count > 0 else { return }
        let time = max(0, elapsed)
        if wordIndex > 0 {
            let previous = wordIndex - 1
            let finish = max(time, document.lines[line].words[previous].start + 0.02)
            document.lines[line].words[previous].end = finish
        }
        if wordIndex < count {
            let previousEnd = wordIndex == 0 ? 0 : document.lines[line].words[wordIndex - 1].end
            document.lines[line].words[wordIndex].start = max(time, previousEnd)
        }
        if wordIndex == 0 { document.lines[line].start = time }
        if wordIndex == count { document.lines[line].end = document.lines[line].words[count - 1].end }
        wordIndex += 1
        changed()
    }

    private func changed() {
        if document.lines.contains(where: { $0.words.contains(where: { $0.end > $0.start }) }) {
            document.timing = .word
        } else if document.lines.contains(where: { $0.start > 0 || $0.end > 0 }) {
            document.timing = .line
        } else {
            document.timing = .text
        }
        dirty = true
    }

    private func prepared() -> LyricDocument {
        var result = document
        result.lines = result.lines.map { line in
            var line = line
            if line.words.contains(where: { $0.end <= $0.start }) { line.words.removeAll() }
            return line
        }
        if result.timing == .word, !result.lines.contains(where: { !$0.words.isEmpty }) { result.timing = .line }
        result.source = .local
        result.spotifyURI = song?.uri
        result.isrc = song?.recordingCode
        return result.prepared(for: duration)
    }

    private func saveDraft() {
        guard dirty, let song, document.usable else { return }
        do { try session.library.saveDraft(document, for: song); dirty = false }
        catch { notice = error.localizedDescription }
    }

    private func useForSong() {
        guard let song else { return }
        do {
            try session.library.saveLyrics(prepared(), for: song)
            saveDraft()
            session.localLyricsChanged()
            notice = "Saved for \(song.title)."
        } catch { notice = error.localizedDescription }
    }

    private func previewOnStage() {
        guard let song, matchesHost else { return }
        do {
            try session.library.preview(prepared(), for: song)
            saveDraft()
            session.localLyricsChanged()
            dismiss()
        } catch { notice = error.localizedDescription }
    }

    private func readFile(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            if importAudio {
                try await audio.load(url)
                useLocalAudio = true
            } else {
                let data = try externalData(url, maxBytes: 8_000_000)
                replace(with: try LyricFiles.parse(data, duration: duration))
            }
        } catch { notice = error.localizedDescription }
    }

    private func togglePlayback() {
        if useLocalAudio { audio.toggle() }
        else if matchesHost, !session.playback.command(.toggle) { notice = "Spotify playback control is unavailable." }
    }

    private func seek(_ position: Double) {
        if useLocalAudio { audio.seek(position) }
        else if matchesHost, !session.playback.seek(position) { notice = "Spotify seeking is unavailable." }
    }

    private func send() {
        guard let song, !submitting else { return }
        saveDraft()
        let result = prepared()
        submitting = true
        Task {
            defer { submitting = false }
            do {
                let response = try await session.service.submit(result, for: song)
                notice = response.message
                if response.approved { session.reload(clearSavedLookups: true) }
            } catch { notice = error.localizedDescription }
        }
    }
}
