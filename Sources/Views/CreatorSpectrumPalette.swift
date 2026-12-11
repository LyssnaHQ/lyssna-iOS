import SwiftUI

enum CreatorSpectrumPalette: String, CaseIterable, Identifiable {
    case icy, green, gray, inferno, viridis, magma, heat, custom

    struct Stop: Codable, Identifiable {
        var id = UUID()
        var position: Double
        var rgb: Int
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .icy: "Icy Blue"
        case .green: "Green"
        case .gray: "Grayscale"
        case .inferno: "Inferno"
        case .viridis: "Viridis"
        case .magma: "Magma"
        case .heat: "Heat"
        case .custom: "Custom"
        }
    }

    static let heatStops: [Stop] = [
        Stop(position: 0, rgb: 0x000000),
        Stop(position: 0.1, rgb: 0x260066),
        Stop(position: 0.5, rgb: 0xff0000),
        Stop(position: 0.975, rgb: 0xffff00),
        Stop(position: 1, rgb: 0xffffff),
    ]
    static let maximumStops = 24

    func table(custom: [Stop]) -> [Int] {
        let stops = orderedStops(custom).sorted { $0.position < $1.position }
        guard let first = stops.first else {
            return (0...255).map { legacyColor(Double($0) / 255) }
        }
        var upper = 0
        return (0...255).map { index in
            let level = Double(index) / 255
            while upper < stops.count - 1, stops[upper].position <= level { upper += 1 }
            let high = stops[upper]
            let low = upper > 0 ? stops[upper - 1] : first
            let span = high.position - low.position
            let fraction = span > 0 ? min(1, max(0, (level - low.position) / span)) : 1
            func channel(_ shift: Int) -> Int {
                let start = Double((low.rgb >> shift) & 255)
                let end = Double((high.rgb >> shift) & 255)
                return Int((start + (end - start) * fraction).rounded())
            }
            return (channel(16) << 16) | (channel(8) << 8) | channel(0)
        }
    }

    func editableStops(custom: [Stop]) -> [Stop] {
        let stops = orderedStops(custom)
        if !stops.isEmpty { return stops }
        return [0, 64, 128, 191, 255].map {
            let level = Double($0) / 255
            return Stop(position: level, rgb: legacyColor(level))
        }
    }

    private func orderedStops(_ custom: [Stop]) -> [Stop] {
        switch self {
        case .inferno: return Self.ramp([0x000004, 0x320a5e, 0x781c6d, 0xbb3654, 0xed6825, 0xfbb41a, 0xfcffa4])
        case .viridis: return Self.ramp([0x440154, 0x443983, 0x31688e, 0x21918c, 0x35b779, 0x90d743, 0xfde725])
        case .magma: return Self.ramp([0x000004, 0x2d1161, 0x721f81, 0xb73779, 0xf1605d, 0xfeb078, 0xfcfdbf])
        case .heat: return Self.heatStops
        case .custom: return custom
        default: return []
        }
    }

    private static func ramp(_ colors: [Int]) -> [Stop] {
        colors.enumerated().map { Stop(position: Double($0.offset) / Double(colors.count - 1), rgb: $0.element) }
    }

    private func legacyColor(_ level: Double) -> Int {
        if self == .gray { return Int((level * 255).rounded()) * 0x010101 }
        let hue = self == .green ? 2 : (191 - 128 * level) * 6 / 255
        let saturation = self == .green ? 1 : (128 * level + 127) / 255
        let light = self == .green ? 200 * level / 255 : level
        let chroma = (1 - abs(2 * light - 1)) * saturation
        let secondary = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
        let rgb: (Double, Double, Double)
        switch Int(hue) {
        case 0: rgb = (chroma, secondary, 0)
        case 1: rgb = (secondary, chroma, 0)
        case 2: rgb = (0, chroma, secondary)
        case 3: rgb = (0, secondary, chroma)
        case 4: rgb = (secondary, 0, chroma)
        default: rgb = (chroma, 0, secondary)
        }
        let base = light - chroma / 2
        func byte(_ channel: Double) -> Int { Int((min(1, max(0, channel + base)) * 255).rounded()) }
        return (byte(rgb.0) << 16) | (byte(rgb.1) << 8) | byte(rgb.2)
    }
}

struct CreatorSpectrumStyle: Sendable {
    let colors: [Int]
    let gain: Float

    func colorIndex(decibels: Float) -> Int {
        guard decibels.isFinite, decibels > -90 else { return 0 }
        return Int((min(1, max(0, (decibels + gain + 80) / 80)) * 255).rounded())
    }
}

struct CreatorSpectrumPreferences: DynamicProperty {
    @AppStorage("Lyssna.creator.spectrum.palette") var palette = CreatorSpectrumPalette.icy
    @AppStorage("Lyssna.creator.spectrum.gain") var gain = 0.0
    @AppStorage("Lyssna.creator.spectrum.stops") private var stored = Data()

    var custom: [CreatorSpectrumPalette.Stop] {
        get {
            guard let stops = try? JSONDecoder().decode([CreatorSpectrumPalette.Stop].self, from: stored),
                  (2...CreatorSpectrumPalette.maximumStops).contains(stops.count),
                  Set(stops.map(\.id)).count == stops.count,
                  stops.allSatisfy({ (0...1).contains($0.position) && (0...0xffffff).contains($0.rgb) }) else {
                return CreatorSpectrumPalette.heatStops
            }
            return stops
        }
        nonmutating set { if let data = try? JSONEncoder().encode(newValue) { stored = data } }
    }

    var style: CreatorSpectrumStyle {
        CreatorSpectrumStyle(colors: palette.table(custom: custom), gain: gain.isFinite ? Float(min(24, max(-24, gain))) : 0)
    }
}

struct CreatorSpectrumSettings: View {
    @Environment(\.dismiss) private var dismiss
    private var preferences = CreatorSpectrumPreferences()

    var body: some View {
        let colors = preferences.style.colors
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    Picker("Palette", selection: preferences.$palette) {
                        ForEach(CreatorSpectrumPalette.allCases) { Text($0.title).tag($0) }
                    }
                    LinearGradient(colors: stride(from: 0, through: 255, by: 5).map { index in
                        LyssnaColor.rgb(colors[index])
                    }, startPoint: .leading, endPoint: .trailing)
                    .frame(height: 24)
                    .clipShape(.rect(cornerRadius: 6))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Gain", value: "\(preferences.gain.formatted(.number.precision(.fractionLength(1)))) dB")
                        Slider(value: preferences.$gain, in: -24...24, step: 0.5) { Text("Spectrogram gain") }
                    }
                    if preferences.palette != .custom {
                        Button("Customize this palette") {
                            preferences.custom = preferences.palette.editableStops(custom: preferences.custom)
                            preferences.palette = .custom
                        }
                    }
                }
                if preferences.palette == .custom { customStops }
            }
            .navigationTitle("Spectrogram Colors")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private var customStops: some View {
        let stops = preferences.custom
        return LyssnaSection {
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ColorPicker("Color \(index + 1)", selection: Binding(get: {
                            LyssnaColor.rgb(stop.rgb)
                        }, set: { color in
                            if let rgb = LyssnaColor.rgb(of: color) { update(stop.id) { $0.rgb = rgb } }
                        }), supportsOpacity: false)
                        Button("Remove color \(index + 1)", systemImage: "trash", role: .destructive) {
                            preferences.custom.removeAll { $0.id == stop.id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(stops.count <= 2)
                    }
                    LabeledContent("Position", value: stop.position.formatted(.percent.precision(.fractionLength(1))))
                    Slider(value: Binding(get: { stop.position }, set: { position in
                        update(stop.id) { $0.position = position }
                    }), in: 0...1, step: 0.005) { Text("Position of color \(index + 1)") }
                }
            }
            Button("Add color", systemImage: "plus") {
                let positions = [0] + stops.map(\.position).sorted() + [1]
                guard let gap = zip(positions, positions.dropFirst()).max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return }
                let position = (gap.0 + gap.1) / 2
                let rgb = preferences.style.colors[Int((255 * position).rounded())]
                preferences.custom.append(.init(position: position, rgb: rgb))
            }
            .disabled(stops.count >= CreatorSpectrumPalette.maximumStops)
            Button("Reset custom colors") { preferences.custom = CreatorSpectrumPalette.heatStops }
        } header: {
            Text("Color stops")
        } footer: {
            Text("Lower positions color quieter frequencies. Higher positions color louder ones.")
        }
    }

    private func update(_ id: UUID, edit: (inout CreatorSpectrumPalette.Stop) -> Void) {
        var stops = preferences.custom
        guard let index = stops.firstIndex(where: { $0.id == id }) else { return }
        edit(&stops[index])
        preferences.custom = stops
    }
}
