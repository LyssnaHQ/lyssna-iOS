import AVFoundation
import Combine
import Foundation

enum ConnectPreferences {
    static let nameKey = "Lyssna.connect.deviceName"
    static let airPlayKey = "Lyssna.connect.shareAirPlay"
    static let pickerKey = "Lyssna.connect.stagePicker"

    static var deviceName: String? { label(UserDefaults.standard.string(forKey: nameKey)) }
    static var sharesAirPlay: Bool { UserDefaults.standard.bool(forKey: airPlayKey) }

    static func label(_ input: String?) -> String? {
        guard let input else { return nil }
        let value = String(input.stripped.prefix(64))
        return value.isEmpty ? nil : value
    }
}

struct ConnectAirPlayOutput: Equatable {
    let name: String
    var model: String?
    var label: String {
        guard let model, name.range(of: model, options: .caseInsensitive) == nil else { return name }
        return "\(name) (\(model))"
    }

    static func currentPorts() -> [AVAudioSessionPortDescription] {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.allSatisfy { $0.portType == .airPlay } ? outputs : []
    }

    static func named(_ ports: [AVAudioSessionPortDescription]) -> Self? {
        let names = ports.compactMap { ConnectPreferences.label($0.portName) }
        guard !names.isEmpty else { return nil }
        return Self(name: Array(Set(names)).sorted().joined(separator: ", "))
    }
}

private final class AirPlayOutputCache: @unchecked Sendable {
    private let lock = NSLock()
    private var route = [String]()
    private var output: ConnectAirPlayOutput?

    func read(for ports: [AVAudioSessionPortDescription]) -> ConnectAirPlayOutput? {
        lock.withLock { route == ports.map(\.uid).sorted() ? output : nil }
    }

    func update(_ output: ConnectAirPlayOutput?, for ports: [AVAudioSessionPortDescription]) {
        lock.withLock {
            route = ports.map(\.uid).sorted()
            self.output = output
        }
    }
}

@MainActor
final class ConnectRouteMonitor: NSObject, ObservableObject, NetServiceDelegate {
    static let shared = ConnectRouteMonitor()
    private nonisolated static let cache = AirPlayOutputCache()

    @Published private(set) var output: ConnectAirPlayOutput?
    private var service: NetService?
    private var models = [String: String]()
    private var attempts = [String: Date]()

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged),
                                               name: AVAudioSession.routeChangeNotification, object: nil)
        refresh()
    }

    nonisolated static var sharedOutput: ConnectAirPlayOutput? {
        guard ConnectPreferences.sharesAirPlay else { return nil }
        let ports = ConnectAirPlayOutput.currentPorts()
        return cache.read(for: ports) ?? ConnectAirPlayOutput.named(ports)
    }

    @objc nonisolated private func routeChanged() {
        Task { @MainActor in self.refresh() }
    }

    func refresh() {
        let ports = ConnectPreferences.sharesAirPlay ? ConnectAirPlayOutput.currentPorts() : []
        var route = ConnectAirPlayOutput.named(ports)
        if ports.count == 1, let name = route?.name {
            route?.model = models[name]
            if service?.name != name { cancelResolution() }
            if models[name] == nil { resolve(name) }
        } else {
            cancelResolution()
        }
        Self.cache.update(route, for: ports)
        if output != route { output = route }
    }

    private func resolve(_ name: String) {
        guard service == nil, name.utf8.count <= 63,
              (attempts[name] ?? .distantPast) <= Date() else { return }
        if attempts.count >= 32 { attempts.removeAll() }
        attempts[name] = Date().addingTimeInterval(60)
        let lookup = NetService(domain: "local.", type: "_airplay._tcp.", name: name)
        lookup.delegate = self
        lookup.includesPeerToPeer = true
        service = lookup
        lookup.resolve(withTimeout: 4)
    }

    private func cancelResolution() {
        service?.delegate = nil
        service?.stop()
        service = nil
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        readAdvertisement(sender)
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        readAdvertisement(sender)
    }

    nonisolated private func readAdvertisement(_ sender: NetService) {
        Task { @MainActor in
            guard sender === self.service else { return }
            if let model = Self.appleModel(in: sender.txtRecordData()) {
                if self.models.count >= 32 { self.models.removeAll() }
                self.models[sender.name] = model
            }
            self.cancelResolution()
            self.refresh()
        }
    }

    private static func appleModel(in data: Data?) -> String? {
        guard let data, data.count <= 8_192 else { return nil }
        var index = data.startIndex
        while index < data.endIndex {
            let length = Int(data[index])
            index += 1
            guard data.count - index >= length else { return nil }
            defer { index += length }
            guard let entry = String(data: data[index..<(index + length)], encoding: .utf8) else { continue }
            let fields = entry.split(separator: "=", maxSplits: 1)
            guard fields.count == 2, ["model", "am"].contains(fields[0].lowercased()) else { continue }
            switch fields[1].lowercased() {
            case "audioaccessory1,1", "audioaccessory1,2", "audioaccessory6,1": return "HomePod"
            case "audioaccessory5,1", "audioaccessorysingle5,1": return "HomePod mini"
            case "appletv5,3": return "Apple TV HD"
            case "appletv6,2", "appletv11,1", "appletv14,1": return "Apple TV 4K"
            case "appletv2,1", "appletv3,1", "appletv3,2": return "Apple TV"
            case "airport4,107", "airport10,115": return "AirPort Express"
            default: continue
            }
        }
        return nil
    }
}
