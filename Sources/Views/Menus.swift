import SwiftUI
import UniformTypeIdentifiers

struct LyssnaFile: FileDocument {
    static let readableContentTypes: [UTType] = [.xml, .json, .plainText]
    var data: Data

    init(_ data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsScreen: View {
    let session: LyssnaSession
    var onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var preferences: LyssnaPreferences

    init(session: LyssnaSession, onClose: (() -> Void)? = nil) {
        self.session = session
        self.onClose = onClose
        _preferences = ObservedObject(wrappedValue: session.preferences)
    }

    var body: some View {
        NavigationStack {
            List {
                HStack(spacing: 12) {
                    Group {
                        if let microphone = LyssnaBrand.microphone {
                            Image(uiImage: microphone).renderingMode(.template).resizable()
                                .scaledToFit().frame(width: 25, height: 25)
                        } else {
                            Image(systemName: "mic.fill").font(.title2)
                        }
                    }
                    .foregroundStyle(LyssnaColor.accent)
                    .accessibilityHidden(true)
                    Text("Lyssna").font(preferences.values.interfaceFont.styled(.title2, size: 22, weight: .bold))
                }
                .padding(.vertical, 9)
                .listRowBackground(Color.clear)

                Section("Lyrics") {
                    NavigationLink {
                        appearance
                    } label: { Label("Appearance", systemImage: "circle.lefthalf.filled") }
                    NavigationLink {
                        timing
                    } label: { Label("Timing and review", systemImage: "metronome") }
                    NavigationLink {
                        sources
                    } label: { Label("Sources", systemImage: "square.stack") }
                    NavigationLink {
                        LyricFilesView(session: session)
                    } label: { Label("Lyrics library", systemImage: "folder") }
                }

                Section("Spotify") {
                    NavigationLink {
                        declutter
                    } label: { Label("Declutter", systemImage: "line.3.horizontal.decrease") }
                }

                Section("Lyssna") {
                    NavigationLink {
                        LyssnaAccountScreen(session: session)
                    } label: { Label("Account and providers", systemImage: "person.crop.circle") }
                    NavigationLink {
                        SettingsTransferScreen(session: session)
                    } label: { Label("Import and export settings", systemImage: "arrow.left.arrow.right") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LyssnaColor.ink)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { if let onClose { onClose() } else { dismiss() } }
                }
            }
        }
        .tint(LyssnaColor.accent)
    }

    private var appearance: some View {
        Form {
            Section("Stage") {
                Picker("Layout", selection: $preferences.values.mode) {
                    ForEach(StageMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Background", selection: $preferences.values.background) {
                    ForEach(StageBackground.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Pinned credits", selection: $preferences.values.pinnedCreditMode) {
                    ForEach(PinnedCreditMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Show artwork", isOn: $preferences.values.showArtwork)
                Toggle("Show Canvas beside lyrics", isOn: $preferences.values.showCanvas)
                Toggle("Artwork on right on wide screens", isOn: $preferences.values.artworkOnRight)
                Toggle("Show up next", isOn: $preferences.values.showUpcoming)
                Slider(value: $preferences.values.backgroundBrightness, in: 0.2...1.5) { Text("Background brightness") }
                Slider(value: $preferences.values.backgroundBlur, in: 0...1) { Text("Background blur") }
            }
            Section("Floating lyrics") {
                Toggle("Liquid Glass", isOn: $preferences.values.glass)
            }

            Section("Type") {
                Picker("Lyrics font", selection: $preferences.values.font) {
                    ForEach(StageFont.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Interface font", selection: $preferences.values.interfaceFont) {
                    ForEach(StageFont.allCases) { Text($0.rawValue).tag($0) }
                }
                LabeledContent("Lyrics size", value: "\(Int(preferences.values.fontSize * 100))%")
                Slider(value: $preferences.values.fontSize, in: 0.7...1.7, step: 0.05)
                    .accessibilityLabel("Lyrics size")
                Picker("Letter case", selection: $preferences.values.wordCase) {
                    ForEach(LyricWordCase.allCases) { Text($0.rawValue).tag($0) }
                }
            }

            Section("Lyrics layout") {
                Picker("Align lyrics", selection: $preferences.values.lyricAlignment) {
                    ForEach(LyricAlignment.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Flip duet sides", isOn: $preferences.values.flipDuet)
                Toggle("Wide duet lines", isOn: $preferences.values.wideDuet)
                Toggle("Compact spacing", isOn: $preferences.values.compactLyrics)
                Toggle("Simple word animation", isOn: $preferences.values.simpleLyrics)
                Toggle("Fade completed lines", isOn: $preferences.values.minimalLyrics)
                if preferences.values.minimalLyrics {
                    Toggle("Keep overlapping lines", isOn: $preferences.values.keepOverlaps)
                }
            }

            Section("Effects") {
                ForEach(LyricEffect.allCases) { effect in
                    Toggle(effect.rawValue, systemImage: effect.icon, isOn: membership($preferences.values.effects, effect))
                }
                if preferences.values.effects.contains(.highlighter) {
                    ColorPicker("Highlighter color", selection: markerColor, supportsOpacity: false)
                    if preferences.values.highlighterRGB != nil {
                        Button("Use singer colors") { preferences.values.highlighterRGB = nil }
                    }
                }
                if preferences.values.effects.contains(.pulse) {
                    Slider(value: $preferences.values.pulseOpacity, in: 0...1, step: 0.05) {
                        Text("Lyric pulse opacity")
                    }
                }
                NavigationLink("Pinned effects") {
                    Form {
                        ForEach(LyricEffect.allCases) { effect in
                            Toggle(effect.rawValue, systemImage: effect.icon,
                                   isOn: membership($preferences.values.pinnedEffects, effect))
                        }
                    }
                    .navigationTitle("Pinned effects")
                }
                NavigationLink("Animator presets") { MotionSettings(preferences: preferences) }
            }
        }
        .navigationTitle("Appearance")
    }

    private var markerColor: Binding<Color> {
        Binding(get: { preferences.values.highlighterRGB.map(LyssnaColor.rgb) ?? LyssnaColor.mint },
                set: { preferences.values.highlighterRGB = LyssnaColor.rgb(of: $0) })
    }

    private var timing: some View {
        Form {
            Section("Sync") {
                Toggle("Follow current line", isOn: $preferences.values.follow)
                Toggle("Spring scrolling", isOn: $preferences.values.smoothScroll)
                LabeledContent("Scroll lead", value: "\(Int(preferences.values.followLead * 1_000)) ms")
                Slider(value: $preferences.values.followLead, in: 0...1, step: 0.05)
                    .accessibilityLabel("Scroll lead")
                Toggle("Estimate timing for plain lyrics", isOn: $preferences.values.estimatePlainLines)
                Toggle("Estimate missing word timing", isOn: $preferences.values.estimateWords)
                OffsetControl(title: "Global delay", value: $preferences.values.offset)
                if let song = session.playback.song {
                    OffsetControl(title: "Delay for \(song.title)", value: Binding(
                        get: { preferences.values.songOffsets[song.uri] ?? 0 },
                        set: { preferences.values.songOffsets[song.uri] = $0 }
                    ))
                }
            }
            Section("Reviewer") {
                Picker("Default rendering", selection: $preferences.values.reviewer) {
                    Text("Off").tag(LyricReviewerMode.off)
                    Text("Temporary imports").tag(LyricReviewerMode.temporary)
                    Text("Always").tag(LyricReviewerMode.always)
                }
            }
        }
        .navigationTitle("Timing and review")
    }

    private var sources: some View {
        List {
            Section {
                ForEach(preferences.values.sourceOrder) { source in
                    Toggle(isOn: Binding(
                        get: { !preferences.values.disabledSources.contains(source) },
                        set: { enabled in
                            if enabled { preferences.values.disabledSources.remove(source) }
                            else { preferences.values.disabledSources.insert(source) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.title)
                            Text(source.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { preferences.values.sourceOrder.move(fromOffsets: $0, toOffset: $1) }
            } footer: {
                Text("Sources run in order. Edit to rearrange them.")
            }
            Section("Cache") {
                Button("Reload current song", systemImage: "arrow.clockwise") { session.reload() }
                Button("Clear source cache", systemImage: "tray") { session.reload(clearSavedLookups: true) }
            }
        }
        .navigationTitle("Sources")
        .toolbar { EditButton() }
    }

    private var declutter: some View {
        Form {
            Section("Home and Search") {
                declutterRows([.homePromos, .homePreviews, .homePills, .homeEpisodeShelves, .searchPreviews])
            }
            Section {
                declutterRows([.playerExtras, .playerAssistant, .playerArtistInfo, .playerPromotions, .playerStockLyrics, .canvas])
            } header: {
                Text("Now Playing")
            } footer: {
                Text("Reopen the Spotify page to refresh its layout.")
            }
            Section("Sharing") {
                Toggle("Clean Spotify links", isOn: $preferences.values.cleanLinks)
            }
        }
        .navigationTitle("Declutter")
    }

    private func declutterRows(_ items: [DeclutterItem]) -> some View {
        ForEach(items) { item in
            Toggle(item.title, isOn: membership($preferences.values.declutter, item))
        }
    }
}

private func membership<Value: Hashable>(_ values: Binding<Set<Value>>, _ item: Value) -> Binding<Bool> {
    Binding(get: { values.wrappedValue.contains(item) }, set: { enabled in
        if enabled { values.wrappedValue.insert(item) }
        else { values.wrappedValue.remove(item) }
    })
}

private struct OffsetControl: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        Stepper(value: $value, in: -10...10, step: 0.05) {
            LabeledContent(title, value: String(format: "%+.2f s", value))
        }
        if value != 0 { Button("Reset \(title.lowercased())") { value = 0 } }
    }
}

private struct MotionSettings: View {
    @ObservedObject var preferences: LyssnaPreferences
    @State private var name = ""

    var body: some View {
        Form {
            Section("Current preset") {
                Picker("Animator", selection: $preferences.values.animatorPreset) {
                    ForEach(LyricAnimatorPreset.allCases) { Text($0.title).tag($0) }
                }
                if preferences.values.animatorPreset != .custom {
                    Button("Customize this preset") {
                        preferences.values.motion = preferences.values.activeMotion
                        preferences.values.animatorPreset = .custom
                    }
                }
            }
            if preferences.values.animatorPreset == .custom {
                Section("Motion") {
                    ForEach(MotionParameter.allCases.prefix(5)) { slider($0) }
                }
                Section("Springs") {
                    ForEach(MotionParameter.allCases.dropFirst(5)) { slider($0) }
                }
                Button("Reset custom motion") { preferences.values.motion = MotionPreset() }
            }
            Section("Save as preset") {
                TextField("Preset name", text: $name)
                Button("Save preset") {
                    preferences.values.motionPresets[String(name.stripped.prefix(60))] = preferences.values.activeMotion
                    name = ""
                }
                .disabled(name.stripped.isEmpty)
            }
            Section("Saved presets") {
                ForEach(preferences.values.motionPresets.keys.sorted(), id: \.self) { key in
                    Button(key) {
                        if let preset = preferences.values.motionPresets[key] {
                            preferences.values.motion = preset
                            preferences.values.animatorPreset = .custom
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { preferences.values.motionPresets.removeValue(forKey: key) }
                    }
                }
            }
        }
        .navigationTitle("Animator presets")
    }

    private func slider(_ parameter: MotionParameter) -> some View {
        let value = Binding {
            preferences.values.motion[keyPath: parameter.key]
        } set: { next in
            preferences.values.motion[keyPath: parameter.key] = next
        }
        return VStack(alignment: .leading) {
            LabeledContent(parameter.title, value: String(format: "%.2f", value.wrappedValue))
            Slider(value: value, in: parameter.range) { Text(parameter.title) }
        }
    }
}

struct TrackScreen: View {
    let session: LyssnaSession
    var hostActions: [HostAction: () -> Void] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let song = session.playback.song {
                    Section {
                        HStack(alignment: .center, spacing: 15) {
                            CoverArt(song: song, radius: 6).frame(width: 64, height: 64)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(song.title).font(session.preferences.values.interfaceFont.styled(.headline, size: 17, weight: .bold))
                                if !song.byline.isEmpty { Text(song.byline).foregroundStyle(.secondary) }
                                if !song.album.isEmpty {
                                    if let url = song.albumLink {
                                        Link(destination: url) { Text(song.album).underline() }
                                            .font(.caption)
                                    } else {
                                        Text(song.album).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if let isrc = song.recordingCode {
                            LabeledContent("ISRC", value: isrc)
                                .textSelection(.enabled)
                        }
                        if let id = song.spotifyID { LabeledContent("Track ID", value: id).textSelection(.enabled) }
                    }
                    Section("Share") {
                        if let url = song.link {
                            ShareLink(item: url, subject: Text(song.displayName)) {
                                Label("Share clean link", systemImage: "square.and.arrow.up")
                            }
                        }
                        Menu("Copy", systemImage: "doc.on.doc") {
                            Button("Song name") { UIPasteboard.general.string = song.title }
                            Button("Song and artist") { UIPasteboard.general.string = song.displayName }
                            if let id = song.spotifyID { Button("Track ID") { UIPasteboard.general.string = id } }
                            if let url = song.link { Button("Clean link") { UIPasteboard.general.url = url } }
                            if let isrc = song.recordingCode { Button("ISRC") { UIPasteboard.general.string = isrc } }
                        }
                    }
                }
                Section("Audio routes") {
                    LabeledContent {
                        AirPlayRoutePicker().frame(width: 44, height: 44)
                    } label: {
                        Label("AirPlay", systemImage: "airplay.audio")
                    }
                    if let action = hostActions[.devices] {
                        Button("Spotify Connect", systemImage: "hifispeaker", action: action)
                    }
                }
                if !session.playback.queue.isEmpty || hostActions[.queue] != nil {
                    Section("Up next") {
                        ForEach(Array(session.playback.queue.prefix(16).enumerated()), id: \.offset) { _, song in
                            VStack(alignment: .leading) {
                                Text(song.title)
                                Text(song.artist).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if let action = hostActions[.queue] {
                            Button("Open Spotify queue", systemImage: "list.bullet", action: action)
                        }
                    }
                }
                if let document = session.document {
                    Section("Lyrics credits") { LyricCredits(document: document, interfaceFont: session.preferences.values.interfaceFont) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LyssnaColor.ink)
            .navigationTitle("Track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

}

struct LyricFilesScreen: View {
    let session: LyssnaSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LyricFilesView(session: session)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct LyricFilesView: View {
    let session: LyssnaSession
    @ObservedObject private var library: LyricLibrary
    @State private var scope: ImportScope = .persistent
    @State private var picking = false
    @State private var bulk = false
    @State private var notice: String?
    @State private var filter = ""
    @State private var exporting = false
    @State private var export: LyssnaFile?
    @State private var exportName = "Lyrics"
    @State private var exportType = UTType.xml
    @State private var removal: SavedLyrics?
    @State private var unassigned = [BulkImportIssue]()
    @State private var assignment: BulkImportIssue?

    init(session: LyssnaSession) {
        self.session = session
        _library = ObservedObject(wrappedValue: session.library)
    }

    var body: some View {
        List {
            Section {
                Picker("Keep lyrics", selection: $scope) {
                    ForEach(ImportScope.allCases) { Text($0.title).tag($0) }
                }
                Button("Load for current song", systemImage: "doc.badge.plus") { bulk = false; picking = true }
                    .disabled(session.playback.song == nil)
                Button("Bulk load files", systemImage: "tray.and.arrow.down") { bulk = true; picking = true }
            } header: {
                Text("TTML, XML and LRC")
            } footer: {
                Text("Also supports Lyssna for Windows lyric JSON. Bulk load matches a Spotify track ID, ISRC, or song name in your queue.")
            }
            if !unassigned.isEmpty {
                Section("Unmatched files") {
                    ForEach(unassigned) { issue in
                        Button(issue.name, systemImage: "link.badge.plus") { assignment = issue }
                    }
                }
            }
            Section("Saved lyrics · \(library.saved.count)") {
                ForEach(library.saved.filter(matches)) { record in
                    Menu {
                        Button("Export TTML", systemImage: "square.and.arrow.up") {
                            exportName = record.song.title.isEmpty ? record.name : record.song.title
                            export = LyssnaFile(Data(LyricFiles.ttml(record.document, song: record.song).utf8))
                            exportType = UTType(filenameExtension: "ttml", conformingTo: .xml) ?? .xml
                            exporting = true
                        }
                        if record.original != nil {
                            Button("Export original file", systemImage: "doc") {
                                let file = URL(fileURLWithPath: record.filename)
                                exportName = file.deletingPathExtension().lastPathComponent
                                exportType = UTType(filenameExtension: file.pathExtension) ?? .data
                                export = LyssnaFile(record.fileData)
                                exporting = true
                            }
                        }
                        Button("Remove saved lyrics", systemImage: "trash", role: .destructive) { removal = record }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.song.title.isEmpty ? record.name : record.song.title)
                                    .foregroundStyle(.primary)
                                Text(record.song.artist.isEmpty ? record.name : record.song.artist)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
        }
        .searchable(text: $filter, prompt: "Search saved lyrics")
        .navigationTitle("Lyrics library")
        .fileImporter(isPresented: $picking, allowedContentTypes: lyricTypes, allowsMultipleSelection: bulk) { result in
            handleImport(result)
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: exportType, defaultFilename: exportName) { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .alert("Lyrics library", isPresented: present($notice), actions: {
            Button("OK", role: .cancel) { notice = nil }
        }, message: { Text(notice ?? "") })
        .confirmationDialog("Remove saved lyrics?", isPresented: present($removal), titleVisibility: .visible,
                            presenting: removal) { record in
            Button("Remove", role: .destructive) {
                do { try library.remove(record.id); session.localLyricsChanged() }
                catch { notice = error.localizedDescription }
            }
        }
        .sheet(item: $assignment) { issue in
            TrackAssignment(filename: issue.name) { track in
                guard let file = issue.file else { return }
                try library.assign(file, to: track, candidates: candidateSongs)
                unassigned.removeAll { $0.id == issue.id }
                session.localLyricsChanged()
            }
        }
    }

    private func matches(_ record: SavedLyrics) -> Bool {
        filter.stripped.isEmpty || [record.name, record.song.title, record.song.artist, record.song.uri]
            .contains { $0.localizedCaseInsensitiveContains(filter) }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            let files = try result.get()
            if bulk {
                let report = try library.importFiles(files, matching: candidateSongs)
                for issue in report.issues where issue.file != nil {
                    unassigned.removeAll { $0.file == issue.file }
                    unassigned.append(issue)
                }
                notice = importReport(report)
            } else if let song = session.playback.song, let file = files.first {
                try library.loadFile(file, for: song, scope: scope)
                notice = "Loaded lyrics for \(song.title)."
            }
            session.localLyricsChanged()
        } catch { notice = error.localizedDescription }
    }

    private var candidateSongs: [Song] { [session.playback.song].compactMap { $0 } + session.playback.queue }
}

private struct TrackAssignment: View {
    let filename: String
    let apply: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var track = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("File", value: filename)
                    TextField("Spotify track link or ID", text: $track)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Assign lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try apply(track); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                    .disabled(track.spotifyTrackURI == nil)
                }
            }
        }
    }
}

private struct SettingsTransferScreen: View {
    let session: LyssnaSession
    @State private var importing = false
    @State private var exporting = false
    @State private var export: LyssnaFile?
    @State private var notice: String?

    var body: some View {
        Form {
            Section {
                Button("Import settings", systemImage: "square.and.arrow.down") { importing = true }
                Button("Export settings", systemImage: "square.and.arrow.up") {
                    do {
                        export = LyssnaFile(try session.library.transferData(settings: session.preferences.values))
                        exporting = true
                    } catch { notice = error.localizedDescription }
                }
            } footer: {
                Text("Transfer compatible preferences, timing offsets, and saved lyrics with Lyssna for Desktop.")
            }
        }
        .navigationTitle("Settings transfer")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let data = try externalData(url, maxBytes: 100_000_000)
                let songs = [session.playback.song].compactMap { $0 } + session.playback.queue
                let report = try session.library.importTransfer(data, into: session.preferences, matching: songs)
                session.localLyricsChanged()
                notice = importReport(report)
            } catch { notice = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: export, contentType: .json, defaultFilename: "Lyssna Settings") { result in
            if case .failure(let error) = result { notice = error.localizedDescription }
        }
        .alert("Settings transfer", isPresented: present($notice), actions: {
            Button("OK", role: .cancel) { notice = nil }
        }, message: { Text(notice ?? "") })
    }
}

let lyricTypes: [UTType] = [.xml, .plainText, .json] + ["ttml", "lrc"].compactMap { UTType(filenameExtension: $0) }

func present<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}

func externalData(_ url: URL, maxBytes: Int) throws -> Data {
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
    guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
    return data
}

private func importReport(_ report: BulkImportResult) -> String {
    let summary = "Saved \(report.imported) lyric files."
    let issues = report.issues.prefix(5).map { "\($0.name) · \($0.reason)" }
    let more = report.issues.count > issues.count ? ["\(report.issues.count - issues.count) more skipped"] : []
    return ([summary] + issues + more).joined(separator: "\n")
}
