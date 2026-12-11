import SwiftUI
import UIKit

struct SubmissionNotice: Equatable, Identifiable {
    let id = UUID()
    let message: String
    let celebrate: Bool
}

struct SubmissionNoticeModifier: ViewModifier {
    @Binding var notice: SubmissionNotice?
    @Environment(\.lyssnaReduceMotion) private var reduceMotion
    @Environment(\.lyssnaInterfaceFont) private var font

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let notice {
                Text(notice.message)
                    .font(font.styled(.subheadline, size: 15, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(LyssnaColor.ink, in: .rect(cornerRadius: 14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.18))
                    }
                    .background {
                        if notice.celebrate, !reduceMotion { SubmissionConfetti().id(notice.id) }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: notice?.id)
        .task(id: notice?.id) { [notice] in
            guard let notice else { return }
            UIAccessibility.post(notification: .announcement, argument: notice.message)
            do { try await Task.sleep(for: .seconds(4)) }
            catch { return }
            if self.notice?.id == notice.id { self.notice = nil }
        }
    }
}

private struct SubmissionConfetti: View {
    @State private var expanded = false
    @State private var faded = false
    private let particles: [(CGFloat, CGFloat, Double)] = [
        (-94, -29, -180), (-72, -64, 200), (-49, -45, -115), (-31, -78, 140), (-9, -56, -205),
        (15, -82, 175), (35, -49, -135), (50, -72, 240), (70, -44, -195), (94, -23, 180)
    ]
    private let colours: [Color] = [.green, .yellow, .purple, .cyan, .pink]

    var body: some View {
        ZStack {
            ForEach(particles.indices, id: \.self) { index in
                let (x, y, spin) = particles[index]
                RoundedRectangle(cornerRadius: 1)
                    .fill(colours[index % colours.count])
                    .frame(width: 5, height: 8)
                    .rotationEffect(.degrees(expanded ? spin : 0))
                    .offset(x: expanded ? x : 0, y: expanded ? y : 0)
            }
        }
        .opacity(faded ? 0 : 1)
        .accessibilityHidden(true)
        .task {
            withAnimation(.easeOut(duration: 0.55)) { expanded = true }
            do { try await Task.sleep(for: .milliseconds(330)) }
            catch { return }
            withAnimation(.easeOut(duration: 0.3)) { faded = true }
        }
    }
}
