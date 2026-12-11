import SwiftUI

struct LyssnaAccountScreen: View {
    let session: LyssnaSession
    @ObservedObject private var preferences = LyssnaPreferences.shared

    @Environment(\.openURL) private var openURL
    @State private var configuration = LyssnaConfiguration()
    @State private var saved = LyssnaConfiguration()
    @State private var profile: LyssnaProfile?
    @State private var pending: LyssnaSignIn?
    @State private var pasted = ""
    @State private var busy = false
    @State private var notice: String?

    var body: some View {
        LyssnaList {
            LyssnaSection("Lyssna account") {
                if let account = profile, pending == nil {
                    LabeledContent("Signed in as", value: account.username)
                    if let role = account.role { LabeledContent("Role", value: role.capitalized) }
                    if !account.emailVerified {
                        Link("Verify your email on Lyssna", destination: URL(string: "https://lyssna.org/account")!)
                    }
                    NavigationLink("What’s new") {
                        LyssnaNotificationsScreen(service: session.service, staff: account.canReview,
                                                  playback: session.playback, session: session)
                            .environment(\.lyssnaPageBack, true)
                    }
                    NavigationLink("Sync feedback") {
                        SubmissionReviewScreen(service: session.service, staff: account.canReview,
                                               playback: session.playback, session: session)
                            .environment(\.lyssnaPageBack, true)
                    }
                    if account.canReview {
                        Button("Connect staff access", systemImage: "checkmark.shield") { beginSignIn(staff: true) }
                    }
                    if account.isAdministrator {
                        NavigationLink("Act as another user") {
                            AccountDelegationScreen(service: session.service)
                                .environment(\.lyssnaPageBack, true)
                        }
                    }
                    Button("Sign out", role: .destructive) {
                        perform {
                            try await session.service.signOut()
                            profile = nil
                        }
                    }
                } else if pending != nil {
                    TextField("Paste Lyssna sign-in result", text: $pasted, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Connect account") { connect() }
                        .buttonStyle(LyssnaButtonStyle(primary: true))
                        .disabled(pasted.stripped.isEmpty)
                    Button("Start over", role: .cancel) { pending = nil; pasted = "" }
                } else {
                    Button("Sign in with Lyssna", systemImage: "person.crop.circle") {
                        beginSignIn()
                    }
                    .buttonStyle(LyssnaButtonStyle(primary: true))
                    .disabled(!saved.accountAvailable || session.preview)
                }
                if busy {
                    ProgressView("Updating account").tint(.white)
                        .font(.footnote)
                }
            }

            LyssnaSection {
                publicField("Lyssna publishable key", text: $configuration.projectKey)
                publicField("Lyssna client ID", text: $configuration.clientID)
                publicField("Spicy Lyrics publishable key", text: $configuration.spicyKey)
                Toggle("Look up Apple Music motion covers", isOn: $configuration.allowAppleArtwork)
                Button("Save provider settings") {
                    perform {
                        try await session.service.configure(configuration)
                        saved = await session.service.configuration()
                        configuration = saved
                        pending = nil
                        pasted = ""
                        session.reload(clearSavedLookups: true)
                        profile = try await session.service.profile()
                    }
                }
                .buttonStyle(LyssnaButtonStyle(primary: true))
                .disabled(configuration == saved)
            } header: {
                Text("Provider access")
            } footer: {
                Text("Lyssna includes publishable keys for Lyssna and Spicy Lyrics. To use a different Spicy Lyrics key, enable native access for it. Motion cover lookup sends the album UPC to Apple.")
            }
            if !session.preview {
                LyssnaSection {
                    Toggle("Share Lyssna listening activity", isOn: $preferences.values.reportLyssnaActivity)
                } footer: {
                    Text("Report a play when Lyssna or Apple Music lyrics are visible. Lyssna can also count this device as active while its screen is open.")
                }
            }
        }
        .lyssnaPage("Account and providers")
        .disabled(busy)
        .task {
            saved = await session.service.configuration()
            configuration = saved
            if !session.preview {
                do { profile = try await session.service.profile() }
                catch { notice = error.localizedDescription }
            }
        }
        .lyssnaNotice("Lyssna account", message: $notice)
    }

    private func publicField(_ title: String, text: Binding<String>) -> some View {
        SecureField(title, text: text)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(10)
            .background(LyssnaSurface.field, in: .rect(cornerRadius: LyssnaSurface.corner))
    }

    private func beginSignIn(staff: Bool = false) {
        perform {
            let signIn = try await session.service.beginSignIn(staff: staff)
            pending = signIn
            openURL(signIn.url)
        }
    }

    private func connect() {
        guard let pending else { return }
        perform {
            profile = try await session.service.finishSignIn(pending, response: pasted)
            self.pending = nil
            pasted = ""
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() }
            catch { notice = error.localizedDescription }
        }
    }
}
