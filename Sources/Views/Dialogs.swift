import SwiftUI

@MainActor
final class FirstUploadNotice: ObservableObject {
    @Published var presented = false
    var available = false
    private var decision: CheckedContinuation<Bool, Never>?

    func confirm() async -> Bool {
        guard available, !Task.isCancelled, decision == nil else { return false }
        return await withCheckedContinuation { continuation in
            decision = continuation
            presented = true
        }
    }

    func finish(_ accepted: Bool) {
        let continuation = decision
        decision = nil
        presented = false
        continuation?.resume(returning: accepted)
    }
}

struct LyssnaPrompt {
    struct Alternative {
        let title: String
        let confirm: () -> Void
    }

    let title: String
    var message: String? = nil
    var button = "OK"
    var cancel: String? = nil
    var destructive = false
    var alternative: Alternative? = nil
    var confirm: () -> Void = {}
}

extension View {
    func firstUploadNotice(_ notice: FirstUploadNotice, presented: Binding<Bool>) -> some View {
        onAppear { notice.available = true }
        .onDisappear {
            notice.available = false
            notice.finish(false)
        }
        .sheet(isPresented: presented, onDismiss: { notice.finish(false) }) {
            NavigationStack {
                LyssnaList {
                    LyssnaSection {
                        Text("Published lyrics stay on Lyssna so the community can keep building on your sync. By uploading, you agree that you can’t remove your lyrics once they’re published.")
                        Link(destination: URL(string: "https://lyssna.org/developers/terms#8-rights-in-the-data")!) {
                            Label("Read the Lyssna terms", systemImage: "book")
                        }
                    }
                }
                .lyssnaPage("Before you upload", close: { notice.finish(false) }) {
                    Button("Agree and upload") { notice.finish(true) }
                        .buttonStyle(LyssnaButtonStyle(primary: true))
                }
            }
        }
    }

    func lyssnaPrompt(_ prompt: LyssnaPrompt?, dismiss: @escaping () -> Void) -> some View {
        modifier(LyssnaPromptOverlay(prompt: prompt, dismiss: dismiss))
    }

    func lyssnaNotice(_ title: String, message: Binding<String?>) -> some View {
        lyssnaPrompt(message.wrappedValue.map { LyssnaPrompt(title: title, message: $0) }) {
            message.wrappedValue = nil
        }
    }
}

private struct LyssnaPromptOverlay: ViewModifier {
    let prompt: LyssnaPrompt?
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(prompt != nil)
            .allowsHitTesting(prompt == nil)
            .accessibilityHidden(prompt != nil)
            .overlay {
                if let prompt {
                    ZStack {
                        Color.black.opacity(0.60)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture(perform: dismiss)
                            .accessibilityHidden(true)
                        LyssnaPromptCard(prompt: prompt, dismiss: dismiss)
                            .padding(20)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: prompt != nil)
    }
}

private struct LyssnaPromptCard: View {
    let prompt: LyssnaPrompt
    let dismiss: () -> Void
    @Environment(\.lyssnaInterfaceFont) private var font
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        ViewThatFits(in: .vertical) {
            cardContent
                .fixedSize(horizontal: false, vertical: true)
            ScrollView { cardContent }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: 440)
        .foregroundStyle(.white)
        .background(Color(white: 0.11), in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(LyssnaSurface.rule) }
        .shadow(color: .black.opacity(0.57), radius: 25, y: 12)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { dismiss() }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(prompt.title)
                .font(font.styled(.title2, size: 21, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .onAppear { titleFocused = true }
            if let message = prompt.message {
                Text(message)
                    .font(font.styled(.subheadline, size: 15))
                    .foregroundStyle(LyssnaSurface.muted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
            }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .trailing, spacing: 8) { actions }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .trailing, spacing: 8) { actions }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(22)
    }

    @ViewBuilder private var actions: some View {
        if let cancel = prompt.cancel {
            Button(cancel, role: .cancel, action: dismiss)
                .buttonStyle(LyssnaButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        if let alternative = prompt.alternative {
            Button(alternative.title) {
                dismiss()
                alternative.confirm()
            }
            .buttonStyle(LyssnaButtonStyle())
        }
        Button(prompt.button, role: prompt.destructive ? .destructive : nil) {
            dismiss()
            prompt.confirm()
        }
        .buttonStyle(LyssnaButtonStyle(primary: !prompt.destructive, destructive: prompt.destructive))
    }
}
