import SwiftUI

struct LyssnaNotificationsScreen: View {
    let service: LyssnaService
    let staff: Bool
    var delegation: LyssnaDelegation?
    var playback: Playback? = nil
    var session: LyssnaSession? = nil
    var close: (() -> Void)? = nil
    var onUnreadChange: ((Int) -> Void)? = nil
    @State private var entries = [LyssnaNotification]()
    @State private var unread = 0
    @State private var cursor: UUID?
    @State private var accountRevision: Int?
    @State private var busy = false
    @State private var notice: String?
    @State private var spicyPullAccount: UUID?

    var body: some View {
        LyssnaList {
            if delegation == nil, let account = spicyPullAccount, !SpicyPullNotice.wasDismissed(for: account) {
                SpicyPullNoticeSection(account: account) { spicyPullAccount = nil }
            }
            LyssnaSection(unread > 0 ? "Notifications · \(unread) unread" : "Notifications") {
                if let delegation { Text("Viewing \(delegation.account.username)’s notifications").font(.caption) }
                if busy, entries.isEmpty {
                    ProgressView("Loading notifications")
                } else if entries.isEmpty {
                    Text("No notifications").foregroundStyle(.secondary)
                }
            }
            let grouped = Dictionary(grouping: entries, by: \.feedbackSection)
            ForEach(LyssnaNotification.FeedbackSection.allCases) { section in
                let items = grouped[section] ?? []
                let canClear = section == .approved && delegation == nil &&
                    accountRevision != nil && (items.contains { !$0.read } || cursor != nil)
                if !items.isEmpty || canClear {
                    LyssnaSection(section.rawValue) {
                        if canClear {
                            Button("Mark all approvals as read", systemImage: "checkmark.circle", action: markApprovals)
                                .disabled(busy)
                        }
                        ForEach(items) { notificationRow($0) }
                    }
                }
            }
            if let cursor {
                Button("Load older unread notifications") {
                    Task { await load(before: cursor) }
                }
                .disabled(busy)
            }
        }
        .lyssnaPage("What’s new", close: close) {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await load() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .disabled(busy)
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: unread) { _, value in onUnreadChange?(value) }
        .lyssnaNotice("Notifications", message: $notice)
    }

    private func notificationRow(_ entry: LyssnaNotification) -> some View {
        HStack(alignment: .center) {
            if let id = entry.payload?.submissionID, let delegation {
                NavigationLink {
                    DelegatedSubmissionScreen(service: service, delegation: delegation, id: id)
                } label: { label(entry) }
            } else if let id = entry.payload?.submissionID {
                let ids = entries.filter { !$0.read && $0.payload?.submissionID == id }.map(\.id)
                NavigationLink {
                    NotificationSubmission(service: service, id: id, reviewing: staff && entry.isReviewerNotification,
                                           playback: playback, session: session, acknowledge: ids.isEmpty ? nil : { await acknowledge(ids) })
                } label: { label(entry) }
            } else if let url = entry.siteURL, delegation == nil || !entry.isSpicyPull {
                Link(destination: url) { label(entry) }
            } else {
                label(entry)
            }
            if !entry.read && delegation == nil {
                Button("Mark as read", systemImage: "checkmark") { Task { _ = await acknowledge([entry.id]) } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(busy)
                    .accessibilityLabel("Mark \(entry.title) as read")
            }
        }
    }

    private func label(_ entry: LyssnaNotification) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(entry.read ? Color.clear : LyssnaColor.accent)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.subheadline.weight(entry.read ? .medium : .semibold))
                if let subtitle = entry.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                if let date = entry.date {
                    Text(date, format: .dateTime.month().day().year())
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @MainActor private func load(before: UUID? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let page = try await service.notifications(before: before, for: before == nil ? nil : accountRevision, as: delegation)
            try Task.checkCancellation()
            if before == nil {
                entries = page.entries
            } else {
                var known = Set(entries.map(\.id))
                entries.append(contentsOf: page.entries.filter { known.insert($0.id).inserted })
            }
            unread = page.unread ?? entries.filter { !$0.read }.count
            cursor = unread > entries.filter({ !$0.read }).count ? page.nextUnreadPage : nil
            accountRevision = page.accountRevision
            if delegation == nil {
                spicyPullAccount = nil
                if let (profile, account) = try? await service.reviewIdentity(), account == page.accountRevision,
                   let id = profile.id,
                   (try? await service.shouldShowSpicyPull(for: id, account: account, from: entries)) == true,
                   !Task.isCancelled {
                    spicyPullAccount = id
                }
            }
        } catch is CancellationError {
            return
        } catch {
            notice = error.localizedDescription
        }
    }

    private func acknowledge(_ ids: [UUID]) async -> Bool {
        guard !busy, delegation == nil, let accountRevision else { return false }
        let selected = Set(ids.filter { id in entries.contains { $0.id == id && !$0.read } })
        guard !selected.isEmpty else { return true }
        busy = true
        defer { busy = false }
        do {
            try await service.markNotificationsRead(Array(selected), for: accountRevision)
            for index in entries.indices where !entries[index].read && selected.contains(entries[index].id) {
                entries[index].read = true
                unread = max(0, unread - 1)
            }
            if unread <= entries.filter({ !$0.read }).count { cursor = nil }
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }

    private func markApprovals() {
        guard !busy, let accountRevision, delegation == nil else { return }
        busy = true
        Task {
            do {
                try await service.markApprovalNotificationsRead(for: accountRevision)
            } catch {
                notice = error.localizedDescription
            }
            busy = false
            await load()
        }
    }
}

struct SpicyPullNoticeSection: View {
    let account: UUID
    let close: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        LyssnaSection(SpicyPullNotice.title) {
            Text(SpicyPullNotice.message)
            Button("Open request form", systemImage: "envelope") {
                openURL(SpicyPullNotice.requestURL)
                dismiss()
            }
            .buttonStyle(LyssnaButtonStyle(primary: true))
            Link(destination: SpicyPullNotice.profileURL(for: account)) {
                Label("Download your Lyssna data from your profile", systemImage: "arrow.down.to.line")
            }
            Button("Dismiss", role: .cancel, action: dismiss)
        }
    }

    private func dismiss() {
        SpicyPullNotice.dismiss(for: account)
        close()
    }
}

private struct NotificationSubmission: View {
    let service: LyssnaService
    let id: UUID
    let reviewing: Bool
    let playback: Playback?
    let session: LyssnaSession?
    var acknowledge: (() async -> Bool)?
    @State private var item: ReviewSubmission?
    @State private var failure: String?

    var body: some View {
        Group {
            if let item {
                SubmissionDetailScreen(service: service, item: item, reviewing: reviewing, playback: playback,
                                       session: session, acknowledgeFeedback: acknowledge)
            } else if let failure {
                Text(failure).frame(maxWidth: .infinity, maxHeight: .infinity).lyssnaPage("Submission")
            } else {
                ProgressView("Loading submission")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .lyssnaPage("Submission")
            }
        }
        .task {
            do { item = try await service.submission(id: id) }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
