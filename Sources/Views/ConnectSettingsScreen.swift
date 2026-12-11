import SwiftUI

struct ConnectSettingsScreen: View {
    @AppStorage(ConnectPreferences.nameKey) private var deviceName = ""
    @AppStorage(ConnectPreferences.airPlayKey) private var shareAirPlay = false
    @AppStorage(ConnectPreferences.pickerKey) private var stagePicker = false
    @ObservedObject private var route = ConnectRouteMonitor.shared
    @State private var name = ""

    var body: some View {
        LyssnaList {
            LyssnaSection {
                TextField("Use Spotify’s device name", text: $name)
                    .accessibilityLabel("Spotify Connect device name")
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .onSubmit(save)
                Button("Save device name", action: save)
                    .disabled((ConnectPreferences.label(name) ?? "") == deviceName)
            } header: {
                Text("Device name")
            } footer: {
                Text("Spotify Connect shows this name to your other Spotify clients. Clear it to use Spotify’s device name.")
            }
            LyssnaSection {
                Toggle("Open Spotify device picker from lyrics stage", isOn: $stagePicker)
            } footer: {
                Text("Use Spotify’s device picker from the playback controls. AirPlay stays available in track details.")
            }
            LyssnaSection {
                Toggle("Share active AirPlay receiver", isOn: $shareAirPlay)
                if shareAirPlay, let output = route.output {
                    LabeledContent("Active receiver", value: output.label)
                }
            } header: {
                Text("AirPlay")
            } footer: {
                Text("While AirPlay is active, Spotify Connect shares the receiver’s name and model when available. Local Network access lets Lyssna look up the model.")
            }
        }
        .lyssnaPage("Spotify Connect")
        .onAppear { name = deviceName }
        .onChange(of: shareAirPlay) { route.refresh() }
    }

    private func save() {
        deviceName = ConnectPreferences.label(name) ?? ""
        name = deviceName
    }
}
