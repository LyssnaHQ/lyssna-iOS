import SwiftUI
import UniformTypeIdentifiers

struct SubmissionReviewScreen: View {
    let service: LyssnaService
    let staff: Bool
    let owner: UUID?
    var playback: Playback? = nil
    var session: LyssnaSession? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var lane = SubmissionLane.mine
    @State private var displayedLane: SubmissionLane?
    @State private var items = [ReviewSubmission]()
    @State private var history = ReviewHistory()
    @State private var historyOwner: UUID?
    @State private var liveLocks: [UUID: SubmissionLock.Holder]?
    @State private var closedInQueue = Set<UUID>()
    @State private var offset = 0
    @State private var more = false
    @State private var historyTailVisible = false
    @State private var busy = false
    @State private var notice: String?
    @State private var decisionNotice: SubmissionNotice?
    @State private var requestID = UUID()
    @AppStorage("Lyssna.review.ignoredSubmissions") private var ignoredData = Data()
    @State private var showIgnored = false
    @State private var hideInstrumentals = true
    @State private var hideSelfApproved = true
    @State private var selectedID: UUID?
    @State private var selectedItem: ReviewSubmission?
    @State private var reopening = false
    @State private var restoredLocation = false

    private struct Location: Codable {
        var lane: String
        var submission: UUID?
    }

    private var locationKey: String? { owner.map { "Lyssna.review.location.\($0.uuidString)" } }

    private var isQueue: Bool { lane == .priority || lane == .backlog }
    private var nextHistoryOffset: Int? {
        guard lane == .history, more, historyTailVisible, scenePhase == .active, selectedID == nil else { return nil }
        return offset
    }
    private var ignored: [UUID: ReviewIgnoreReason] {
        (try? JSONDecoder().decode([UUID: ReviewIgnoreReason].self, from: ignoredData)) ?? [:]
    }

    var body: some View {
        let ignored = ignored
        let ignoredCount = isQueue ? items.filter { ignored[$0.id] != nil }.count : 0
        let visible = items.filter { item in
            if isQueue, closedInQueue.contains(item.id) { return false }
            if lane == .history {
                return (!hideInstrumentals || item.instrumental != true) && (!hideSelfApproved || !item.selfApproved)
            }
            return !isQueue || showIgnored || ignored[item.id] == nil
        }
        let ordered = lane == .history ? visible.enumerated().sorted { left, right in
            let lhs = history.date(for: left.element) ?? left.element.reviewDate ?? .distantPast
            let rhs = history.date(for: right.element) ?? right.element.reviewDate ?? .distantPast
            return lhs == rhs ? left.offset < right.offset : lhs > rhs
        }.map(\.element) : visible
        LyssnaList {
            if staff {
                Picker("Submissions", selection: $lane) {
                    ForEach(SubmissionLane.allCases) { Text($0.title).tag($0) }
                }
            }
            if lane == .history {
                LyssnaSection("History filters") {
                    Toggle("Hide instrumentals", isOn: $hideInstrumentals)
                    Toggle("Hide self-approved submissions", isOn: $hideSelfApproved)
                }
            }
            if ignoredCount > 0 {
                LyssnaSection {
                    Toggle("Show ignored (\(ignoredCount))", isOn: $showIgnored)
                }
            }
            LyssnaSection(lane.title) {
                if reopening { ProgressView("Reopening submission") }
                else if busy && items.isEmpty { ProgressView("Loading submissions") }
                else if visible.isEmpty && !more {
                    Text(items.isEmpty ? "No submissions" : "No submissions match these filters").foregroundStyle(.secondary)
                }
                ForEach(ordered) { item in
                    queueRow(item, reason: isQueue ? ignored[item.id] : nil)
                }
                if more {
                    Button("Load more", systemImage: "arrow.down") {
                        Task { await load(lane, append: true) }
                    }
                        .disabled(busy)
                        .onAppear { historyTailVisible = true }
                        .onDisappear { historyTailVisible = false }
                }
            }
        }
        .lyssnaPage("Sync feedback")
        .navigationDestination(item: $selectedID) { id in
            if let selectedItem, selectedItem.id == id {
                SubmissionDetailScreen(service: service, item: selectedItem, reviewing: lane != .mine,
                                       playback: playback, session: session, onDecided: recordDecision)
            }
        }
        .onChange(of: selectedID) { _, _ in saveLocation() }
        .onChange(of: lane) { _, _ in
            if !reopening { saveLocation() }
        }
        .task { await restoreLocation() }
        .task(id: lane) {
            let requested = lane
            await load(requested)
            while !Task.isCancelled, requested == .priority || requested == .backlog {
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
                if scenePhase == .active, !busy { await load(requested, quiet: true) }
            }
        }
        .task(id: isQueue && scenePhase == .active) {
            liveLocks = nil
            closedInQueue.removeAll()
            guard isQueue, scenePhase == .active else { return }
            await service.watchReviewLocks { event in
                guard !Task.isCancelled, isQueue else { return }
                switch event {
                case .snapshot(let locks): liveLocks = locks
                case .changed(let id, let lock, _):
                    liveLocks?[id] = lock
                    if lock != nil { closedInQueue.remove(id) }
                case .closed(let id):
                    liveLocks?.removeValue(forKey: id)
                    closedInQueue.insert(id)
                case .state: break
                }
            }
        }
        .task(id: nextHistoryOffset) { [nextHistoryOffset] in
            guard let nextHistoryOffset else { return }
            do { try await Task.sleep(for: .milliseconds(600)) }
            catch { return }
            guard self.nextHistoryOffset == nextHistoryOffset, !busy else { return }
            await load(.history, append: true)
        }
        .refreshable { await load(lane) }
        .modifier(SubmissionNoticeModifier(notice: $decisionNotice))
        .lyssnaNotice("Sync feedback", message: $notice)
    }

    private func queueRow(_ item: ReviewSubmission, reason: ReviewIgnoreReason?) -> some View {
        Button {
            reopening = false
            selectedItem = item
            selectedID = item.id
        } label: {
            ReviewTrackLabel(item: item, service: service) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(rowStatus(item)).font(.caption).foregroundStyle(.secondary)
                    let submitter = [item.submitterName, item.submitterRole].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !submitter.isEmpty {
                        Text(submitter).font(.caption).foregroundStyle(.secondary)
                    }
                    if lane == .history {
                        if let date = history.date(for: item) {
                            HStack(spacing: 4) {
                                Text("Active")
                                Text(date, style: .relative)
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        } else if let date = item.reviewDate {
                            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                    } else if isQueue {
                        if let lock = liveLocks.map({ $0[item.id] }) ?? item.reviewLock,
                           lock.expiresAt == nil || (ReviewMessage.parse(lock.expiresAt) ?? .distantPast) > Date() {
                            Label("\(lock.reviewerName) is reviewing", systemImage: "lock")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let date = item.submissionDate {
                            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let reason {
                        Label(reason.rawValue, systemImage: "eye.slash").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if isQueue {
                if reason != nil {
                    Button("Restore to queue", systemImage: "eye") { setIgnored(nil, for: item.id) }
                } else {
                    Button("Ignore submission", systemImage: "eye.slash") { setIgnored(.ignored, for: item.id) }
                    Menu("Ignore with reason") {
                        ForEach(ReviewIgnoreReason.allCases.filter { $0 != .ignored }) { reason in
                            Button(reason.rawValue) { setIgnored(reason, for: item.id) }
                        }
                    }
                }
            }
        }
    }

    private func saveLocation() {
        guard restoredLocation, let locationKey else { return }
        let location = Location(lane: lane.rawValue, submission: selectedID)
        if let data = try? JSONEncoder().encode(location) { UserDefaults.standard.set(data, forKey: locationKey) }
    }

    private func restoreLocation() async {
        guard !restoredLocation else { return }
        restoredLocation = true
        guard let owner, let locationKey, let data = UserDefaults.standard.data(forKey: locationKey),
              let location = try? JSONDecoder().decode(Location.self, from: data),
              let savedLane = SubmissionLane(rawValue: location.lane), staff || savedLane == .mine else { return }
        reopening = location.submission != nil
        lane = savedLane
        guard let id = location.submission else { return }
        defer { reopening = false }
        do {
            let (profile, account) = try await service.reviewIdentity()
            guard profile.id == owner, savedLane == .mine || profile.canReview else { return }
            let item = try await service.submission(id: id, account: account)
            guard !Task.isCancelled, reopening, lane == savedLane, selectedID == nil else { return }
            if savedLane == .mine, item.submitterID != owner { return }
            selectedItem = item
            selectedID = id
        } catch {
            guard !Task.isCancelled, reopening, lane == savedLane, selectedID == nil else { return }
            if case LyricsServiceError.staleConfiguration = error { return }
            notice = "Couldn’t reopen the last submission."
        }
    }

    private func recordDecision(_ item: ReviewSubmission, notice: SubmissionNotice) {
        if isQueue {
            closedInQueue.insert(item.id)
            items.removeAll { $0.id == item.id }
        } else if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = item
        }
        decisionNotice = notice
        Task { await load(lane, quiet: true) }
    }

    private func rowStatus(_ item: ReviewSubmission) -> String {
        let kind: String?
        if item.instrumental == true { kind = "Instrumental" }
        else if item.kind == "edit" { kind = "Edit" }
        else if item.kind == "new" { kind = "New" }
        else { kind = nil }
        let priority = item.majorRewrite == true ? "Major rewrite" : item.lightReview == true ? "Light review" : nil
        return [item.statusText, kind, priority].compactMap { $0 }.joined(separator: " · ")
    }

    private func setIgnored(_ reason: ReviewIgnoreReason?, for id: UUID) {
        var updated = ignored
        updated[id] = reason
        if let data = try? JSONEncoder().encode(updated) { ignoredData = data }
    }

    private func load(_ requested: SubmissionLane, append: Bool = false, quiet: Bool = false) async {
        guard requested == lane, !append || !busy else { return }
        let id = UUID()
        let previouslyClosed = closedInQueue
        requestID = id
        if displayedLane != requested {
            items = []
            history = ReviewHistory()
            historyOwner = nil
            offset = 0
            more = false
            displayedLane = requested
        }
        busy = !quiet
        defer { if requestID == id { busy = false } }
        do {
            var appendPage = append
            let profile: LyssnaProfile?
            let account: Int?
            if requested == .history {
                let identity = try await service.reviewIdentity()
                profile = identity.0
                account = identity.1
                guard identity.0.canReview else { throw LyricsServiceError.signedOut }
                guard !Task.isCancelled, requested == lane, requestID == id else { return }
                if historyOwner != profile?.id {
                    historyOwner = profile?.id
                    history = historyOwner.map { ReviewHistory.load(for: $0) } ?? ReviewHistory()
                    items = history.rows
                    offset = 0
                    more = false
                    appendPage = false
                }
            } else {
                profile = nil
                account = nil
            }
            let historyLimit = hideSelfApproved ? 150 : hideInstrumentals ? 100 : 50
            let page = try await service.submissions(in: requested, offset: appendPage ? offset : 0,
                                                     historyLimit: historyLimit, account: account)
            guard !Task.isCancelled, requested == lane, requestID == id else { return }
            if isQueue { closedInQueue.subtract(previouslyClosed) }
            if !appendPage {
                items = []
                offset = 0
            }
            var known = Set(items.map(\.id))
            let visible = requested == .history ? page.filter(\.hasDecision) : page
            items.append(contentsOf: visible.filter { known.insert($0.id).inserted })
            offset += page.count
            more = requested == .history && page.count >= historyLimit && offset <= 100_000
            if let owner = profile?.id {
                if !appendPage, await service.activeDelegation() == nil,
                   let notifications = try? await service.notifications(before: nil, for: account) {
                    guard !Task.isCancelled, requested == lane, requestID == id else { return }
                    history.record(notifications.entries)
                }
                guard !Task.isCancelled, requested == lane, requestID == id else { return }
                history.rows = Array(items.prefix(200))
                history.save(for: owner)
            }
        } catch {
            if !quiet, !Task.isCancelled, requested == lane, requestID == id { notice = error.localizedDescription }
        }
    }
}

struct SubmissionDetailScreen: View {
    let service: LyssnaService
    let item: ReviewSubmission
    let reviewing: Bool
    var playback: Playback? = nil
    var session: LyssnaSession? = nil
    var onDecided: ((ReviewSubmission, SubmissionNotice) -> Void)?
    var acknowledgeFeedback: (() async -> Bool)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var loaded: ReviewSubmission?
    @State private var comments = [ReviewComment]()
    @State private var decisions = [ReviewTimeline.Event]()
    @State private var reviewers = [UUID: ReviewProfile]()
    @State private var reviewerPage: CreditPage?
    @State private var markingFeedback = false
    @State private var feedbackRead = false
    @State private var linkPolicy: ReviewLinkPolicy?
    @State private var account: Int?
    @State private var lock: SubmissionLock?
    @State private var attemptedAutoLock = false
    @State private var lockUpdate: String?
    @State private var busy = false
    @State private var draftAccount: UUID?
    @State private var reply = ""
    @State private var decisionDraft = SubmissionDecisionDraft()
    @State private var preview: LyricDocument?
    @State private var showingPreview = false
    @State private var followsPreviewPlayback = false
    @State private var previewPlaybackNotice: String?
    @State private var previewTrack: (submission: UUID, uri: String)?
    @State private var comparison: ReviewDiff?
    @State private var comparisonDocument: LyricDocument?
    @State private var showingComparison = false
    @State private var importing = false
    @State private var prompt: LyssnaPrompt?
    @State private var decisionNotice: SubmissionNotice?
    @State private var visible = false
    @State private var seekRequest: SeekRequest?
    @State private var editing: Edit?
    @State private var correction: SubmissionLyricDraft?
    @State private var pendingCorrection: ReviewCorrectionDraft?
    @State private var correctionExport: LyssnaFile?
    @State private var exportingCorrection = false
    @State private var quotedDraft: ReviewQuoteDestination?
    @FocusState private var focusedDraft: ReviewQuoteDestination?

    private struct Edit: Identifiable {
        let id = UUID()
        let song: Song
        let head: UUID
        let original: LyricDocument
        let source: Data
        let document: LyricDocument
    }

    private struct SeekRequest: Equatable {
        let id = UUID()
        let position: TimeInterval
    }

    private var submission: ReviewSubmission { loaded ?? item }
    private var drafts: SubmissionDrafts? {
        draftAccount.map { SubmissionDrafts(account: $0, submission: submission, reviewing: reviewing) }
    }

    var body: some View {
        ScrollViewReader { scroller in
            reviewList
                .onChange(of: focusedDraft) { _, destination in
                    if let destination { scroller.scrollTo(destination, anchor: .center) }
                }
        }
    }

    private var reviewList: some View {
        LyssnaList {
            LyssnaSection(submission.songTitle) {
                LabeledContent("Status", value: submission.statusText)
                if let acknowledgeFeedback, !feedbackRead {
                    Button("Mark feedback as read", systemImage: "checkmark") {
                        markingFeedback = true
                        Task {
                            feedbackRead = await acknowledgeFeedback()
                            markingFeedback = false
                            if !feedbackRead { prompt = LyssnaPrompt(title: "Couldn’t mark feedback as read") }
                        }
                    }
                    .disabled(markingFeedback)
                }
                ReviewTrackLabel(item: submission, service: service) {
                    if let author = submission.submitterName {
                        Text([author, submission.submitterRole].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if playback != nil {
                    Button("Play song", systemImage: "play", action: playSubmission)
                        .disabled(account == nil)
                }
                Link(destination: LyricsHTTP.url(host: "lyssna.org", path: "/submission",
                                                 query: [.init(name: "id", value: submission.id.uuidString.lowercased())])) {
                    Label("Open on Lyssna", systemImage: "arrow.up.right.square")
                }
                if submission.headRevision != nil {
                    Button("Read submitted lyrics", systemImage: "doc.text", action: readLyrics)
                        .disabled(account == nil)
                }
                if let base = submission.baseRevision, let head = submission.headRevision, base != head {
                    Button("Compare lyric revisions", systemImage: "arrow.left.arrow.right") {
                        compare(base: base, head: head)
                    }
                    .disabled(account == nil)
                }
                if !reviewing, submission.canResubmit, account != nil {
                    if session != nil {
                        Button(correction == nil ? "Revise in TTML Creator" : "Continue editing revision",
                               systemImage: "square.and.pencil", action: openCorrection)
                    }
                    if let correction, let head = submission.headRevision {
                        Button("Resubmit Creator edit", systemImage: "paperplane") {
                            confirmResubmission(correction.ttml, head: head)
                        }
                        Button("Export Creator edit", systemImage: "square.and.arrow.up") {
                            correctionExport = LyssnaFile(Data(correction.ttml.utf8))
                            exportingCorrection = true
                        }
                        Button("Discard Creator edit", systemImage: "arrow.uturn.backward") { saveCorrection(nil) }
                    }
                    Button("Resubmit TTML", systemImage: "arrow.up.doc") { importing = true }
                }
                if busy { ProgressView() }
            }
            if reviewing, submission.awaitingReview, account != nil { reviewControls }
            if let pendingCorrection { savedCorrectionControls(pendingCorrection) }
            LyssnaSection("Review conversation") {
                ForEach(conversation) { message in
                    conversationRow(message)
                }
                if account != nil {
                    TextField("Write a comment", text: Binding(get: { reply }, set: updateReply), axis: .vertical)
                        .focused($focusedDraft, equals: .comment)
                        .id(ReviewQuoteDestination.comment)
                    Button("Send comment", systemImage: "paperplane", action: sendComment)
                        .disabled(reply.stripped.isEmpty || (reviewing && lock?.ours != true))
                }
            }
        }
        .lyssnaPage(reviewing ? "Review submission" : "Submission feedback")
        .disabled(busy)
        .task {
            visible = true
            await load()
        }
        .task { linkPolicy = await ReviewLinkPolicy.load() }
        .task(id: reviewing && draftAccount != nil && submission.awaitingReview && scenePhase == .active) {
            guard reviewing, let account, let reviewer = draftAccount, submission.awaitingReview, scenePhase == .active else { return }
            await service.watchReviewLocks(for: item.id, account: account) { event in
                guard !Task.isCancelled, visible, submission.awaitingReview else { return }
                switch event {
                case .state(let state):
                    lock = state
                    if !busy, !attemptedAutoLock, state.lock == nil, submission.status == "pending",
                       let submitter = submission.submitterID, submitter != reviewer {
                        attemptedAutoLock = true
                        acquireLock()
                    }
                case .changed(let id, let holder, let reason) where id == item.id:
                    let ours = holder?.user.id == reviewer
                    if lock?.ours == true, !ours {
                        if reason == "takeover", let holder { lockUpdate = "\(holder.reviewerName) took over this review." }
                        else if reason == "expired" { lockUpdate = "Your review lock expired." }
                    }
                    lock = SubmissionLock(lock: holder, ours: ours,
                                          canTakeOver: lock?.canTakeOver == true || (holder != nil && !ours))
                case .closed(let id) where id == item.id:
                    lock = nil
                    if !busy { await load() }
                default: break
                }
            }
        }
        .onDisappear {
            visible = false
            seekRequest = nil
            guard lock?.ours == true, let account else { return }
            let item = submission
            lock = nil
            Task { await service.releaseReviewLock(for: item, account: account) }
        }
        .task(id: seekRequest) {
            if let seekRequest { await seek(to: seekRequest.position) }
        }
        .sheet(isPresented: $showingPreview, onDismiss: focusQuotedDraft) {
            if let preview { NavigationStack {
                submittedLyrics(preview)
            } }
        }
        .sheet(isPresented: $showingComparison, onDismiss: focusQuotedDraft) {
            if let comparison, let comparisonDocument {
                ReviewDiffScreen(title: submission.songTitle, diff: comparison, quoteDestinations: quoteDestinations) { row, destination in
                    let quote: String?
                    if let line = row.after {
                        quote = ReviewQuote.format(line: line, in: comparisonDocument)
                    } else {
                        quote = row.before.flatMap { ReviewQuote.format(line: $0, in: LyricDocument()) }
                    }
                    if let quote, insertQuote(quote, into: destination) { showingComparison = false }
                }
                .modifier(previewRepeat(for: comparisonDocument))
                .task(id: submission.id) { await resolvePreviewTrack(for: comparisonDocument) }
            }
        }
        .sheet(item: $editing) { draft in
            if let session {
                CreatorScreen(session: session, review: .init(song: draft.song, document: draft.document, submitted: draft.original) { document in
                    guard submission.headRevision == draft.head else {
                        show(LyricsServiceError.unavailable("The submitted revision changed while Creator was open."))
                        return
                    }
                    let baseline = draft.original.prepared(for: draft.song.duration)
                    let unchanged = document.lines == baseline.lines && document.offset == baseline.offset &&
                        document.title == baseline.title && document.artist == baseline.artist && document.album == baseline.album &&
                        document.writers == baseline.writers && document.contributors == baseline.contributors &&
                        document.ttmlMetadata == baseline.ttmlMetadata
                    if unchanged { saveCorrection(nil) }
                    else {
                        let ttml = LyricFiles.reviewTTML(document, original: baseline, source: draft.source)
                        saveCorrection(SubmissionLyricDraft(document: document, reviewedTTML: ttml))
                    }
                })
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, UTType(filenameExtension: "ttml") ?? .xml]) { result in
            prepareResubmission(result)
        }
        .fileExporter(isPresented: $exportingCorrection, document: correctionExport, contentType: .xml,
                      defaultFilename: "Lyric correction.ttml") { result in
            if case .failure(let error) = result { show(error) }
            correctionExport = nil
        }
        .lyssnaPrompt(prompt) { prompt = nil }
        .modifier(SubmissionNoticeModifier(notice: $decisionNotice))
        .sheet(item: $reviewerPage) { page in CreditPageBrowser(url: page.url) }
        .task(id: reviewerIDs) {
            for id in reviewerIDs where reviewers[id] == nil {
                let reviewer = await service.publicReviewer(id)
                guard !Task.isCancelled else { return }
                if let reviewer { reviewers[id] = reviewer }
            }
        }
    }

    private var conversation: [ReviewMessage] {
        ReviewMessage.thread(comments, decisions: decisions, submission: submission)
    }

    private var reviewerIDs: [UUID] {
        var seen = Set<UUID>()
        return Array(conversation.reversed().compactMap(\.reviewerID).filter { seen.insert($0).inserted }.prefix(12))
    }

    private func conversationRow(_ message: ReviewMessage) -> some View {
        let reviewer = message.reviewerID.flatMap { reviewers[$0] }
        return HStack(alignment: .top, spacing: 9) {
            AsyncImage(url: message.avatar ?? CreditPortrait.url(reviewer?.avatar)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit().foregroundStyle(.secondary)
            }
            .frame(width: 28, height: 28)
            .clipShape(.circle)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                let name = reviewer?.username.stripped ?? message.author ?? (message.decision == nil ? "Lyssna member" : "Reviewer")
                if let url = reviewer?.link {
                    Button { reviewerPage = CreditPage(url: url) } label: {
                        Label(name, systemImage: "arrow.up.right").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                } else {
                    Text(name).font(.caption.weight(.semibold))
                }
                if let decision = message.decision {
                    Text(decision.replacingOccurrences(of: "_", with: " ").capitalized)
                        .font(.caption.weight(.medium))
                }
                if let date = message.date {
                    Text(date, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Text(ReviewQuote.messageLinks(message.body, timestamps: playback != nil, policy: linkPolicy))
                    .textSelection(.enabled)
                    .environment(\.openURL, OpenURLAction { url in
                        if url.scheme == "lyssna-review", url.host == "timestamp",
                           let ms = Int(url.lastPathComponent), ms >= 0 {
                            seekRequest = SeekRequest(position: Double(ms) / 1_000)
                            return .handled
                        }
                        return linkPolicy?.url(url.absoluteString) == nil ? .discarded : .systemAction
                    })
            }
        }
    }

    private func savedCorrectionControls(_ draft: ReviewCorrectionDraft) -> some View {
        LyssnaSection("Saved correction") {
            if draft.uploadUncertain {
                Text("Upload status is unknown. Check your submissions before sending this correction again.")
                    .foregroundStyle(.secondary)
            } else if submission.status == "approved", submission.headRevision == draft.head {
                Button("Retry correction upload", systemImage: "arrow.clockwise") {
                    run { revision in await uploadCorrection(draft, approved: submission, account: revision) }
                }
                .disabled(account == nil)
            }
            Button("Export correction", systemImage: "square.and.arrow.up") {
                correctionExport = LyssnaFile(Data(draft.ttml.utf8))
                exportingCorrection = true
            }
            Button("Discard saved correction", systemImage: "trash", role: .destructive) {
                prompt = LyssnaPrompt(title: "Discard saved correction?", message: submission.songTitle,
                                      button: "Discard", cancel: "Cancel", destructive: true) {
                    do { try draft.remove(); pendingCorrection = nil }
                    catch { show(error) }
                }
            }
        }
    }

    private var reviewControls: some View {
        LyssnaSection("Review") {
            if let lockUpdate { Text(lockUpdate).font(.footnote).foregroundStyle(.secondary) }
            if lock?.ours == true {
                if session != nil, submission.songID != nil, submission.headRevision != nil, submission.instrumental != true {
                    Button(correction == nil ? "Edit in TTML Creator" : "Edit correction", systemImage: "square.and.pencil",
                           action: openCorrection)
                    if correction != nil {
                        Button("Discard correction", systemImage: "arrow.uturn.backward") { saveCorrection(nil) }
                    } else {
                        Button("Use saved song draft", systemImage: "clock.arrow.circlepath") { openCorrection(usingSongDraft: true) }
                    }
                }
                Picker("Decision", selection: decisionBinding(\.decision)) {
                    ForEach(SubmissionDecision.allCases) { Text($0.title).tag($0) }
                }
                if decisionDraft.decision == .approve {
                    Picker("Grade", selection: decisionBinding(\.grade)) {
                        Text("Clean").tag(3)
                        Text("Minor fixes").tag(2)
                        Text("Heavy fixes").tag(1)
                    }
                }
                if decisionDraft.decision == .reject {
                    Picker("Reason", selection: decisionBinding(\.reason)) {
                        ForEach(SubmissionRejection.allCases) { Text($0.title).tag($0) }
                    }
                }
                TextField("Review note", text: decisionBinding(\.note), axis: .vertical)
                    .focused($focusedDraft, equals: .decision)
                    .id(ReviewQuoteDestination.decision)
                let actionTitle = decisionDraft.decision == .approve && correction != nil ?
                    "Approve and submit correction" : decisionDraft.decision.title
                Button(actionTitle, systemImage: "checkmark.circle") {
                    let selected = decisionDraft.decision
                    let message = selected == .approve && correction != nil ?
                        "Approve the submitted revision and send your correction as a separate revision." : submission.songTitle
                    prompt = LyssnaPrompt(title: "\(actionTitle)?", message: message,
                                          button: actionTitle, cancel: "Cancel", destructive: selected == .reject) {
                        saveDecision(selected)
                    }
                }
                .disabled(decisionDraft.decision == .requestChanges && decisionDraft.note.stripped.isEmpty)
            } else if let lock, let holder = lock.lock?.reviewerName {
                LabeledContent("Reviewer", value: holder)
                if lock.canTakeOver {
                    Button("Take over review") {
                        prompt = LyssnaPrompt(title: "Take over this review?", message: "The review will move from \(holder) to your account.",
                                              button: "Take over", cancel: "Cancel") { acquireLock(takeover: true) }
                    }
                }
            } else {
                Button("Start review", systemImage: "lock.open") { acquireLock() }
            }
        }
    }

    private func load() async {
        busy = true
        defer { busy = false }
        do {
            let (item, thread, notes, revision) = try await service.submissionDetails(submission)
            try Task.checkCancellation()
            loaded = item
            comments = thread
            decisions = notes
            account = revision
            let profile = try await service.profile(account: revision)
            try Task.checkCancellation()
            draftAccount = profile?.id
            if let id = profile?.id {
                let local = SubmissionDrafts(account: id, submission: item, reviewing: reviewing)
                reply = SubmissionDrafts.load(String.self, from: local.reply) ?? ""
                if reviewing, item.awaitingReview {
                    decisionDraft = SubmissionDrafts.load(SubmissionDecisionDraft.self, from: local.decision) ?? .init()
                }
                if reviewing ? item.awaitingReview : item.canResubmit {
                    correction = SubmissionLyricDraft.load(from: local.lyrics)
                }
            }
            if reviewing, item.status == "approved", let profile, profile.canReview {
                let draft = try ReviewCorrectionDraft.load(submissionID: item.id, reviewer: profile.username)
                if !Task.isCancelled { pendingCorrection = draft }
            }
        } catch {
            if !Task.isCancelled { show(error) }
        }
    }

    private func updateReply(_ value: String) {
        reply = value
        if let drafts { try? SubmissionDrafts.save(value.isEmpty ? nil : value, to: drafts.reply) }
    }

    private func decisionBinding<Value>(_ keyPath: WritableKeyPath<SubmissionDecisionDraft, Value>) -> Binding<Value> {
        Binding(get: { decisionDraft[keyPath: keyPath] }, set: { value in
            decisionDraft[keyPath: keyPath] = value
            if let drafts { try? SubmissionDrafts.save(decisionDraft, to: drafts.decision) }
        })
    }

    private func saveCorrection(_ draft: SubmissionLyricDraft?) {
        correction = draft
        guard let drafts else { return }
        do { try SubmissionDrafts.save(draft, to: drafts.lyrics) }
        catch { show(error) }
    }

    private func acquireLock(takeover: Bool = false) {
        run(diagnostic: takeover ? "Take over review lock" : "Acquire review lock") { revision in
            let item = submission
            let acquired = try await service.reviewLock(for: item, takeover: takeover, account: revision)
            if visible {
                lock = acquired
                if acquired.ours { lockUpdate = nil }
            }
            else if acquired.ours { await service.releaseReviewLock(for: item, account: revision) }
        }
    }

    private func sendComment() {
        run { revision in
            let entry = try await service.comment(on: submission, body: reply, reviewing: reviewing, account: revision)
            comments.append(entry)
            updateReply("")
        }
    }

    private func saveDecision(_ selected: SubmissionDecision) {
        run(diagnostic: selected.title) { revision in
            let item = submission
            let decisionFile = drafts?.decision
            let edit = selected == .approve ? correction : nil
            var reviewer: String?
            if edit != nil {
                let current = try await service.submission(id: item.id)
                guard current.awaitingReview, let head = item.headRevision, current.headRevision == head,
                      current.instrumental != true else {
                    throw LyricsServiceError.unavailable("This submission changed. Reopen it before approving a correction.")
                }
                guard let profile = try await service.profile(account: revision), profile.canReview else { throw LyricsServiceError.signedOut }
                reviewer = profile.username
            }
            let decided = try await service.decide(selected, for: item, grade: decisionDraft.grade,
                                                    reason: decisionDraft.reason, note: decisionDraft.note, account: revision)
            loaded = decided
            if let decisionFile { try? SubmissionDrafts.save(nil as SubmissionDecisionDraft?, to: decisionFile) }
            if let note = decided.decisionNote, !note.stripped.isEmpty,
               !decisions.contains(where: { $0.at == decided.decidedAt && $0.kind == decided.status && $0.note == note }) {
                decisions.append(.init(kind: decided.status, note: note, at: decided.decidedAt, actorID: decided.decidedBy))
            }
            lock = nil
            if decided.status == "approved" { session?.reload(clearSavedLookups: true) }
            await service.releaseReviewLock(for: item, account: revision)
            guard let edit, let reviewer, let head = decided.headRevision else {
                let message: String
                switch selected {
                case .approve: message = "Approved \(decided.songTitle)."
                case .reject: message = "Rejected \(decided.songTitle)."
                case .requestChanges: message = "Requested changes to \(decided.songTitle)."
                }
                finishDecision(decided, message: message)
                return
            }
            let draft = ReviewCorrectionDraft(submissionID: decided.id, head: head, reviewer: reviewer,
                                              ttml: edit.ttml)
            pendingCorrection = draft
            await uploadCorrection(draft, approved: decided, account: revision)
        }
    }

    private func uploadCorrection(_ draft: ReviewCorrectionDraft, approved: ReviewSubmission, account: Int) async {
        guard !draft.uploadUncertain else { return }
        var sending = draft
        sending.uploadUncertain = true
        let result: ReviewSubmission
        do {
            try sending.save()
            pendingCorrection = sending
            result = try await service.submitReviewCorrection(approved, ttml: draft.ttml,
                                                              reviewer: draft.reviewer, account: account)
        } catch {
            if error is ReviewCorrectionError {
                pendingCorrection = sending
            } else {
                do { try draft.save(); pendingCorrection = draft }
                catch { pendingCorrection = sending }
            }
            prompt = LyssnaPrompt(title: "Original approved", message: error.localizedDescription)
            return
        }
        saveCorrection(nil)
        try? sending.remove()
        pendingCorrection = nil
        if result.status == "approved" { session?.reload(clearSavedLookups: true) }
        let correction = result.status == "approved" ? "Your correction is live." : "Your correction was submitted for review."
        finishDecision(approved, message: "Approved \(approved.songTitle). \(correction)")
    }

    private func finishDecision(_ item: ReviewSubmission, message: String) {
        let notice = SubmissionNotice(message: message, celebrate: true)
        if let onDecided {
            dismiss()
            onDecided(item, notice)
        } else {
            decisionNotice = notice
        }
    }

    private func openCorrection() { openCorrection(usingSongDraft: false) }

    private func openCorrection(usingSongDraft: Bool) {
        guard (reviewing ? lock?.ours == true : submission.canResubmit),
              let head = submission.headRevision else { return }
        run { revision in
            let item = submission
            let source = try await service.revisionTTML(head, account: revision)
            let original = try LyricFiles.parse(source)
            let title = original.title ?? item.songTitle
            let track: String?
            if let sourceURI = original.spotifyURI { track = sourceURI }
            else if usingSongDraft { track = try await service.reviewTrackURI(for: item, account: revision) }
            else { track = try? await service.reviewTrackURI(for: item, account: revision) }
            let uri = track ?? "lyssna:submission:\(item.id.uuidString)"
            let song = playback?.song.flatMap { $0.uri == uri ? $0 : nil } ??
                Song(uri: uri, title: title, artist: original.artist ?? "", isrc: original.isrc)
            guard visible, submission.headRevision == head, !reviewing || lock?.ours == true else { return }
            let document: LyricDocument
            if usingSongDraft {
                guard track != nil, let saved = session?.library.drafts(for: song).first else {
                    throw LyricsServiceError.unavailable("No saved Creator draft was found for this Spotify track.")
                }
                guard let merged = ReviewSongDraft.merge(saved.document, into: original) else {
                    throw LyricsServiceError.unavailable("The saved draft’s lyrics don’t match this revision closely enough to reuse its timing.")
                }
                document = merged
            } else {
                document = correction?.document ?? original
            }
            editing = Edit(song: song, head: head, original: original, source: source, document: document)
        }
    }

    private func playSubmission() {
        guard let playback else { return }
        run { revision in
            let item = submission
            var uri = try await service.reviewTrackURI(for: item, account: revision)
            if uri == nil, let head = item.headRevision {
                let document = try LyricFiles.parse(await service.revisionTTML(head, account: revision))
                uri = document.spotifyURI
            }
            guard visible else { return }
            guard let uri else { throw LyricsServiceError.unavailable("This submission has no Spotify track link.") }
            if playback.song?.uri == uri {
                if playback.playing || playback.command(.toggle) { return }
            } else if playback.playTrack?(uri) == true {
                return
            }
            throw LyricsServiceError.unavailable("Spotify couldn’t play this track.")
        }
    }

    private func submittedLyrics(_ document: LyricDocument) -> some View {
        let uri = resolvedPreviewTrack(for: document)
        let canSync = playback != nil && uri != nil && document.timing != .text && !document.instrumental
        return ReviewLyricPreview(document: document, submitted: document) { preview, settings in
            VStack(spacing: 0) {
                if canSync {
                    Picker("Lyrics view", selection: $followsPreviewPlayback) {
                        Text("Text").tag(false)
                        Text("Synced").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                }
                if canSync, followsPreviewPlayback, let playback, let uri {
                    syncedSubmission(preview, original: document, settings: settings, playback: playback, uri: uri)
                } else {
                    submittedText(preview, original: document, settings: settings)
                }
            }
        }
        .lyssnaPage("Submitted lyrics", close: { showingPreview = false })
        .lyssnaNotice("Playback", message: $previewPlaybackNotice)
        .modifier(previewRepeat(for: document))
        .task(id: submission.id) { await resolvePreviewTrack(for: document) }
    }

    private func submittedText(_ preview: LyricDocument, original: LyricDocument, settings: LyssnaSettings) -> some View {
        LyssnaList {
            LyssnaSection(submission.songTitle) {
                ForEach(preview.lines) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        if reviewing { ReviewVocalLabels(line: line) }
                        if preview.timing != .text {
                            Text(clockText(line.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Text(line.text).textSelection(.enabled)
                        if settings.translationMode != .off, !line.translation.stripped.isEmpty {
                            Text(line.translation).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if !quoteDestinations.isEmpty {
                            Menu("Quote lyrics", systemImage: "quote.bubble") {
                                ReviewLyricQuoteActions(line: line, destinations: quoteDestinations) { line, index, destination in
                                    quote(line, word: index, in: original, into: destination)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }

    private func syncedSubmission(_ preview: LyricDocument, original: LyricDocument, settings: LyssnaSettings,
                                  playback: Playback, uri: String) -> some View {
        let matchesTrack = playback.song?.uri == uri
        let offset = settings.offset + (settings.songOffsets[uri] ?? 0) + preview.offset
        let quotes = LyricReader.ReviewQuoteOptions(
            lines: Dictionary(original.lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            destinations: quoteDestinations
        ) { line, word, destination in
            quote(line, word: word, in: original, into: destination)
        }
        var lyrics = preview.prepared(for: matchesTrack ? playback.song?.duration ?? 0 : 0)
        LyricWording(filter: .original, romanization: settings.romanizationMode, translation: settings.translationMode,
                     romajiAsWritten: settings.romajiAsWritten).apply(to: &lyrics)
        let seek: ((TimeInterval) -> Void)? = matchesTrack && playback.seekAction != nil ? {
            if !playback.seek($0 + offset) { previewPlaybackNotice = "Spotify couldn’t seek to this lyric." }
        } : nil

        return VStack(spacing: 8) {
            LyricPlaybackTimeline(playing: matchesTrack && playback.playing, framesPerSecond: settings.animationFrameRate) { frame in
                LyricReader(document: lyrics, time: (matchesTrack ? playback.time(at: frame) : 0) - offset,
                            settings: settings, frame: frame, reviewing: true, playback: playback,
                            seek: seek, reviewQuote: quotes)
                    .padding(.horizontal, 14)
            }
            Button(matchesTrack && playback.playing ? "Pause" : "Play song",
                   systemImage: matchesTrack && playback.playing ? "pause.fill" : "play.fill") {
                let accepted = matchesTrack ? playback.command(.toggle) : playback.playTrack?(uri) == true
                if !accepted { previewPlaybackNotice = "Spotify couldn’t change playback." }
            }
            .buttonStyle(LyssnaButtonStyle())
            .padding(.bottom, 10)
        }
    }

    private func previewRepeat(for document: LyricDocument) -> CreatorRepeatRequest {
        CreatorRepeatRequest(session: session, song: resolvedPreviewTrack(for: document))
    }

    private func resolvedPreviewTrack(for document: LyricDocument) -> String? {
        previewTrackURI(for: document) ?? (previewTrack?.submission == submission.id ? previewTrack?.uri : nil)
    }

    private func previewTrackURI(for document: LyricDocument) -> String? {
        document.spotifyURI?.spotifyTrackURI ?? submission.proposedLinks?.lazy
            .filter { $0.platform == "spotify" }.compactMap { $0.externalID.spotifyTrackURI }.first
    }

    private func resolvePreviewTrack(for document: LyricDocument) async {
        guard session != nil, previewTrackURI(for: document) == nil, previewTrack?.submission != submission.id,
              let account else { return }
        let item = submission
        if let uri = try? await service.reviewTrackURI(for: item, account: account), !Task.isCancelled {
            previewTrack = (item.id, uri)
        }
    }

    private func readLyrics() {
        guard let head = submission.headRevision else { return }
        run { revision in
            let document = try LyricFiles.parse(await service.revisionTTML(head, account: revision))
            let track = resolvedPreviewTrack(for: document)
            preview = document
            followsPreviewPlayback = track != nil && playback?.song?.uri == track
            showingPreview = true
        }
    }

    private var quoteDestinations: [ReviewQuoteDestination] {
        guard account != nil, !reviewing || lock?.ours == true else { return [] }
        return reviewing && submission.awaitingReview ? [.comment, .decision] : [.comment]
    }

    private func quote(_ line: LyricLine, word: Int? = nil, in document: LyricDocument, into destination: ReviewQuoteDestination) {
        guard let quote = ReviewQuote.format(line: line, word: word, in: document) else { return }
        if insertQuote(quote, into: destination) { showingPreview = false }
    }

    private func insertQuote(_ quote: String, into destination: ReviewQuoteDestination) -> Bool {
        guard quoteDestinations.contains(destination) else { return false }
        let previous = destination == .comment ? reply : decisionDraft.note
        let separator = previous.isEmpty || previous.hasSuffix("\n") ? "" : "\n"
        let next = previous + separator + quote
        guard next.utf8.count <= 8_000 else {
            showingPreview = false
            showingComparison = false
            show(LyricsServiceError.unavailable("The quote would make this draft larger than 8 KB."))
            return false
        }
        if destination == .comment { updateReply(next) }
        else { decisionBinding(\.note).wrappedValue = next }
        quotedDraft = destination
        return true
    }

    private func focusQuotedDraft() {
        if let quotedDraft { focusedDraft = quotedDraft }
        quotedDraft = nil
    }

    private func seek(to position: TimeInterval) async {
        guard let playback, let account, let head = submission.headRevision else { return }
        do {
            let document: LyricDocument
            if let preview { document = preview }
            else { document = try LyricFiles.parse(await service.revisionTTML(head, account: account)) }
            try Task.checkCancellation()
            guard let uri = document.spotifyURI, uri.spotifyCatalogLink(kind: "track") != nil else {
                throw LyricsServiceError.unavailable("This revision has no Spotify track to seek in.")
            }
            preview = document
            if playback.song?.uri != uri {
                guard playback.playTrack?(uri) == true else {
                    throw LyricsServiceError.unavailable("Spotify couldn’t open this track.")
                }
                let deadline = ProcessInfo.processInfo.systemUptime + 5
                while (playback.song?.uri != uri || !playback.playing), ProcessInfo.processInfo.systemUptime < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            try Task.checkCancellation()
            guard playback.song?.uri == uri, playback.seek(position) else {
                throw LyricsServiceError.unavailable("Spotify couldn’t seek to this timestamp.")
            }
        } catch {
            if !Task.isCancelled { show(error) }
        }
    }

    private func compare(base: UUID, head: UUID) {
        run(diagnostic: "Compare revisions") { revision in
            async let earlier = service.revisionTTML(base, account: revision)
            async let pending = service.revisionTTML(head, account: revision)
            let (baseFile, headFile) = try await (earlier, pending)
            let work = Task.detached(priority: .userInitiated) {
                let submitted = try LyricFiles.parse(headFile)
                return (try ReviewDiff.compare(LyricFiles.parse(baseFile), submitted), submitted)
            }
            let (diff, document) = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            comparison = diff
            comparisonDocument = document
            showingComparison = true
        }
    }

    private func prepareResubmission(_ result: Result<URL, Error>) {
        do {
            let file = try result.get()
            let data = try externalData(file, maxBytes: LyricFiles.byteLimit)
            let document = try LyricFiles.parse(data)
            guard document.timing != .text else { throw LyricFileError.invalidTTML }
            if let head = submission.headRevision { confirmResubmission(LyricFiles.ttml(document), head: head) }
        } catch {
            show(error)
        }
    }

    private func confirmResubmission(_ ttml: String, head: UUID) {
        let item = submission
        prompt = LyssnaPrompt(title: "Resubmit lyrics?", message: item.songTitle, button: "Resubmit", cancel: "Cancel") {
            run { revision in
                guard submission.headRevision == head, item.headRevision == head else {
                    throw LyricsServiceError.unavailable("This submission changed. Reopen it before resubmitting.")
                }
                let result = try await service.resubmit(item, ttml: ttml, account: revision)
                saveCorrection(nil)
                loaded = result
                preview = nil
                comparison = nil
                prompt = LyssnaPrompt(title: "Lyrics resubmitted", message: "\(item.songTitle) is waiting for review.")
            }
        }
    }

    private func run(diagnostic: String? = nil, _ operation: @escaping @MainActor (Int) async throws -> Void) {
        guard !busy, let account else { return }
        busy = true
        Task {
            defer { busy = false }
            let started = Date()
            do {
                try await operation(account)
                if let diagnostic { session?.recordDiagnostic("Review", diagnostic, started: started, details: ["result": "completed"]) }
            } catch {
                if let diagnostic { session?.recordDiagnostic("Review", diagnostic, started: started, details: ["result": "failed"]) }
                show(error)
            }
        }
    }

    private func show(_ error: any Error) {
        prompt = LyssnaPrompt(title: "Lyssna submission", message: error.localizedDescription)
    }
}

private struct ReviewTrackLabel<Content: View>: View {
    let item: ReviewSubmission
    let service: LyssnaService
    @ViewBuilder let content: () -> Content
    @State private var metadata: ReviewTrackMetadata?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: metadata?.cover) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Image(systemName: "music.note")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LyssnaSurface.field)
            }
            .frame(width: 40, height: 40)
            .clipShape(.rect(cornerRadius: 5))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.songTitle).font(.subheadline.weight(.semibold))
                if let artists = metadata?.artists {
                    Text(artists).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: item.headRevision) {
            if let result = await service.reviewTrackMetadata(for: item), !Task.isCancelled { metadata = result }
        }
    }
}
