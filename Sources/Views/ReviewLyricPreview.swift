import SwiftUI

struct CreatorRepeatRequest: ViewModifier {
    let session: LyssnaSession?
    let song: String?
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { update(song) }
            .onChange(of: song) { _, target in update(target) }
            .onDisappear { update(nil) }
    }

    private func update(_ target: String?) {
        guard let session, !session.preview else { return }
        session.creatorRepeat.update(owner: owner, song: target, playback: session.playback)
    }
}

struct ReviewLyricPreview<Content: View>: View {
    let document: LyricDocument
    let submitted: LyricDocument?
    @ViewBuilder var content: (LyricDocument, LyssnaSettings) -> Content

    @ObservedObject private var preferences = LyssnaPreferences.shared
    @State private var result: (request: Request, translations: [String: String])?

    private struct Request: Equatable {
        let document: LyricDocument
        let submitted: LyricDocument
        let language: String
    }

    var body: some View {
        let settings = preferences.values
        let request = submitted.flatMap { submitted in
            settings.onlineLyricTranslations && settings.translationMode != .off
                ? Request(document: document, submitted: submitted, language: OnlineLyricTranslation.language)
                : nil
        }
        content(displayed(request), settings)
            .task(id: request) {
                guard let request, result?.request != request else { return }
                let translations = await OnlineLyricTranslation.shared.translateReview(
                    request.document, submitted: request.submitted, to: request.language
                )
                guard !Task.isCancelled else { return }
                result = (request, translations)
            }
    }

    private func displayed(_ request: Request?) -> LyricDocument {
        guard let request, let result, result.request == request, !result.translations.isEmpty else { return document }
        var preview = document
        for index in preview.lines.indices where preview.lines[index].translation.stripped.isEmpty {
            let text = OnlineLyricTranslation.normalized(preview.lines[index].text)
            if let translation = result.translations[text] { preview.lines[index].translation = translation }
        }
        return preview
    }
}
