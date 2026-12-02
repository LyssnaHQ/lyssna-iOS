import SwiftUI
import Translation

struct LyricTranslationRequest: Equatable {
    let id = UUID()
    var songURI: String
    var document: LyricDocument
    var language: Locale.Language
}

struct LyricTranslationModifier: ViewModifier {
    var request: LyricTranslationRequest?
    var completed: (LyricTranslationRequest, Result<[UUID: String], Error>) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(TranslationTask(request: request, completed: completed))
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct TranslationTask: ViewModifier {
    var request: LyricTranslationRequest?
    var completed: (LyricTranslationRequest, Result<[UUID: String], Error>) -> Void
    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) { _, _ in
                guard let request else {
                    configuration = nil
                    return
                }
                if configuration?.target == request.language { configuration?.invalidate() }
                else { configuration = TranslationSession.Configuration(target: request.language) }
            }
            .translationTask(configuration) { translator in
                guard let request else { return }
                let missing = request.document.lines.filter { $0.translation.isEmpty && !$0.text.stripped.isEmpty }
                let unique = Dictionary(grouping: missing, by: \.text)
                let requests = unique.values.compactMap { lines in
                    lines.first.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id.uuidString) }
                }
                do {
                    var applied = [UUID: String]()
                    let responses = try await translator.translations(from: requests)
                    for response in responses {
                        guard let originals = unique[response.sourceText] else { continue }
                        for line in originals { applied[line.id] = response.targetText }
                    }
                    if !Task.isCancelled { completed(request, .success(applied)) }
                } catch {
                    if !Task.isCancelled { completed(request, .failure(error)) }
                }
            }
    }
}
