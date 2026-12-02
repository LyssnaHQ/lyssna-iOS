import Foundation

enum LyssnaResources {
    static func url(_ name: String, extension type: String, directory: String? = nil) -> URL? {
        let folder = directory.map { "LyssnaResources/\($0)" } ?? "LyssnaResources"
        return Bundle.main.url(forResource: name, withExtension: type, subdirectory: folder)
    }
}
