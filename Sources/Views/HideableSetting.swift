import SwiftUI

struct HideableSetting<Content: View>: View {
    let id: String
    let title: String
    @ObservedObject var preferences: LyssnaPreferences
    @ViewBuilder let content: () -> Content

    var body: some View {
        let allowHiding = preferences.values.allowHiddenSettings
        if !allowHiding {
            content()
        } else if preferences.values.hiddenSettingsControls[id] == nil {
            HStack(spacing: 6) {
                content()
                if preferences.values.showSettingsHideButtons {
                    Button(action: hide) {
                        Image(systemName: "eye.slash")
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Hide \(title) in Settings")
                }
            }
            .contextMenu {
                Button("Hide \(title) in Settings", systemImage: "eye.slash", action: hide)
            }
        }
    }

    private func hide() { preferences.values.hiddenSettingsControls[id] = title }
}
