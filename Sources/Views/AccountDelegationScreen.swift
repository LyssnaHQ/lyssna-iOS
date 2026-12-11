import SwiftUI
import UniformTypeIdentifiers

struct AccountDelegationScreen: View {
    let service: LyssnaService
    @State private var query = ""
    @State private var matches = [LyssnaAccountMatch]()
    @State private var delegation: LyssnaDelegation?
    @State private var searching = false
    @State private var feedback: String?
    @State private var prompt: LyssnaPrompt?

    var body: some View {
        LyssnaList {
            if let delegation {
                LyssnaSection("Acting as \(delegation.account.username)") {
                    LabeledContent("Expires") { Text(delegation.expires, style: .time) }
                    NavigationLink("Notifications") {
                        LyssnaNotificationsScreen(service: service, staff: false, delegation: delegation)
                    }
                    NavigationLink("Submissions and feedback") {
                        DelegatedSubmissionsScreen(service: service, delegation: delegation)
                    }
                    Button("Stop acting as \(delegation.account.username)") {
                        Task {
                            await service.stopDelegation()
                            self.delegation = nil
                        }
                    }
                }
            } else {
                LyssnaSection("Choose a Lyssna account") {
                    TextField("Account name or ID", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if searching { ProgressView("Searching accounts") }
                    if let feedback { Text(feedback).foregroundStyle(.secondary) }
                    ForEach(matches) { account in
                        Button(account.username) { confirm(account) }
                    }
                }
            }
        }
        .lyssnaPage("Act as another user")
        .task { delegation = await service.activeDelegation() }
        .task(id: query) { await search(query) }
        .task(id: delegation?.expires) {
            guard let current = delegation else { return }
            try? await Task.sleep(for: .seconds(max(0, current.expires.timeIntervalSinceNow)))
            if !Task.isCancelled, delegation == current { delegation = await service.activeDelegation() }
        }
        .lyssnaPrompt(prompt) { prompt = nil }
    }

    private func search(_ text: String) async {
        matches = []
        feedback = nil
        searching = !text.stripped.isEmpty
        guard searching else { return }
        defer { if !Task.isCancelled { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = try await service.searchAccounts(text)
            try Task.checkCancellation()
            matches = result
            if result.isEmpty { feedback = "No accounts found." }
        } catch {
            if !Task.isCancelled { feedback = error.localizedDescription }
        }
    }

    private func confirm(_ account: LyssnaAccountMatch) {
        prompt = LyssnaPrompt(title: "Act as \(account.username)?",
                              message: "View this account’s feedback and choose it when submitting lyrics.",
                              button: "Act as user", cancel: "Cancel") {
            Task {
                do {
                    delegation = try await service.startDelegation(to: account)
                    query = ""
                } catch {
                    feedback = error.localizedDescription
                }
            }
        }
    }
}

private struct DelegatedSubmissionsScreen: View {
    let service: LyssnaService
    let delegation: LyssnaDelegation
    @State private var submissions = [ReviewSubmission]()
    @State private var loading = true
    @State private var notice: String?

    var body: some View {
        LyssnaList {
            LyssnaSection(delegation.account.username) {
                if loading { ProgressView("Loading submissions") }
                else if submissions.isEmpty { Text("No submissions").foregroundStyle(.secondary) }
                ForEach(submissions) { submission in
                    NavigationLink {
                        DelegatedSubmissionScreen(service: service, delegation: delegation, id: submission.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(submission.songTitle)
                            Text(submission.statusText).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .lyssnaPage("Submissions and feedback")
        .task { await load() }
        .refreshable { await load() }
        .lyssnaNotice("Submissions", message: $notice)
    }

    private func load() async {
        defer { loading = false }
        do { submissions = try await service.delegatedSubmissions(delegation) }
        catch {
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }
}

struct DelegatedSubmissionScreen: View {
    let service: LyssnaService
    let delegation: LyssnaDelegation
    let id: UUID
    @State private var submission: ReviewSubmission?
    @State private var comments = [ReviewComment]()
    @State private var prompt: LyssnaPrompt?
    @State private var importing = false
    @State private var submitting = false

    var body: some View {
        LyssnaList {
            LyssnaSection(delegation.account.username) {
                if let submission {
                    LabeledContent("Track", value: submission.songTitle)
                    LabeledContent("Status", value: submission.statusText)
                    if let note = submission.decisionNote, !note.stripped.isEmpty { Text(note) }
                    if submission.canResubmit {
                        Button("Resubmit TTML as \(delegation.account.username)", systemImage: "arrow.up.doc") { importing = true }
                            .disabled(submitting)
                    }
                } else {
                    ProgressView("Loading submission")
                }
            }
            if !comments.isEmpty {
                LyssnaSection("Review comments") {
                    ForEach(comments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            if let author = comment.author { Text(author).font(.caption).foregroundStyle(.secondary) }
                            Text(comment.body).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .lyssnaPage("Submission feedback")
        .task { await load() }
        .refreshable { await load() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, UTType(filenameExtension: "ttml") ?? .xml]) { result in
            prepare(result)
        }
        .lyssnaPrompt(prompt) { prompt = nil }
    }

    private func load() async {
        do {
            let (head, thread) = try await service.delegatedSubmission(id, as: delegation)
            submission = head
            comments = thread
        } catch {
            if !Task.isCancelled { show(error) }
        }
    }

    private func prepare(_ result: Result<URL, Error>) {
        guard let submission else { return }
        do {
            let data = try externalData(result.get(), maxBytes: LyricFiles.byteLimit)
            let document = try LyricFiles.parse(data)
            guard document.timing != .text, !document.instrumental else { throw LyricFileError.invalidTTML }
            let text = LyricFiles.ttml(document)
            prompt = LyssnaPrompt(title: "Resubmit as \(delegation.account.username)?", message: submission.songTitle,
                                  button: "Resubmit", cancel: "Cancel") {
                submitting = true
                Task {
                    defer { submitting = false }
                    do { self.submission = try await service.resubmitDelegated(submission, ttml: text, as: delegation) }
                    catch { show(error) }
                }
            }
        } catch { show(error) }
    }

    private func show(_ error: any Error) {
        prompt = LyssnaPrompt(title: "Lyssna submission", message: error.localizedDescription)
    }
}
