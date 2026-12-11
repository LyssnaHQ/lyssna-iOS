import SwiftUI

struct LyssnaVisiblePlay: ViewModifier {
    let session: LyssnaSession
    let enabled: Bool
    @Environment(\.scenePhase) private var phase

    private struct Playback: Equatable {
        let id: UUID
        let enabled: Bool
        let ready: Bool
        let playing: Bool
        let foreground: Bool
    }

    func body(content: Content) -> some View {
        let canReport = enabled && !session.preview
        let playback = Playback(id: session.playbackGeneration, enabled: canReport,
                                ready: session.document?.attribution?.songID != nil || session.document?.appleTrackID != nil,
                                playing: session.playback.playing, foreground: phase == .active)
        content.task(id: playback) {
            guard canReport, playback.ready, playback.playing, playback.foreground else { return }
            await session.recordVisiblePlay(generation: playback.id)
        }
    }
}

struct LyssnaPresence: ViewModifier {
    let service: LyssnaService
    let enabled: Bool
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let active = enabled && phase == .active
        content.task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                let interval = await service.updatePresence()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        .onChange(of: active) { _, active in
            if !active { Task { await service.leavePresence() } }
        }
        .onDisappear {
            if active { Task { await service.leavePresence() } }
        }
    }
}
