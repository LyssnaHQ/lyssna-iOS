import Foundation

enum LyricSyncPreference: String, Identifiable, CaseIterable, Codable {
    case off, community, apple

    var id: Self { self }

    var title: String {
        switch self {
        case .off: return "Use source order"
        case .community: return "Prefer community sync"
        case .apple: return "Prefer Apple Music word sync"
        }
    }
}

struct LyricSyncVersions: Equatable {
    let songURI: String
    let community: LyricDocument
    let apple: LyricDocument

    func alternate(to source: LyricSource) -> LyricDocument? {
        switch source {
        case .lyssna: return apple
        case .apple: return community
        default: return nil
        }
    }
}
