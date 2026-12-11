import Foundation

enum LyricSectionDisplay: String, Codable, CaseIterable, Identifiable {
    case off, colors, on

    var id: Self { self }
    var title: String {
        switch self {
        case .off: return "Off"
        case .colors: return "Singer colors"
        case .on: return "Headers and singer colors"
        }
    }
}

enum StageYearPosition: String, Codable, CaseIterable, Identifiable {
    case off, left, right

    var id: Self { self }
    var title: String {
        switch self {
        case .off: return "Off"
        case .left: return "Before artist"
        case .right: return "After artist"
        }
    }
}

enum CinemaControlVisibility: String, Codable, CaseIterable, Identifiable {
    case none, controls, time, both

    var id: Self { self }
    var keepsControls: Bool { self == .controls || self == .both }
    var keepsTime: Bool { self == .time || self == .both }
    var title: String {
        switch self {
        case .none: return "None"
        case .controls: return "Playback controls"
        case .time: return "Time and seek bar"
        case .both: return "Both"
        }
    }
}

enum StageVolumePosition: String, Codable, CaseIterable, Identifiable {
    case off, left, right, below
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum AppleArtworkPlacement: String, Codable, CaseIterable, Identifiable {
    case off, canvas, cover

    var id: Self { self }
    var title: String {
        switch self {
        case .off: return "Off"
        case .canvas: return "Canvas lane"
        case .cover: return "Replace album cover"
        }
    }
}

enum LyricCacheAction: String, Codable, CaseIterable, Identifiable {
    case song, reload, all

    var id: Self { self }
    var title: String {
        switch self {
        case .song: return "Clear current song cache"
        case .reload: return "Reload lyrics"
        case .all: return "Clear all lyric caches"
        }
    }
}

enum LyricQuickPicker: String, Codable, CaseIterable, Identifiable {
    case animator, wordFilter = "word-filter", font = "lyric-font"

    var id: Self { self }
    var title: String {
        switch self {
        case .animator: return "Animator presets"
        case .wordFilter: return "Word filter"
        case .font: return "Lyrics font"
        }
    }
    var icon: String {
        switch self {
        case .animator: return "slider.horizontal.3"
        case .wordFilter: return "textformat"
        case .font: return "textformat.size"
        }
    }
}
