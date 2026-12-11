import ImageIO
import UIKit

@MainActor
enum PlaylistPickerShortcuts {
    typealias ReadLibrary = (String, @escaping ([PlaylistLibraryEntry]) -> Void) -> Bool
    private static let covers: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 256
        return cache
    }()
    private nonisolated static let http = LyricsHTTP()

    static func install(in view: UIView, read: @escaping ReadLibrary) {
        guard view.window != nil, !PlaylistLibraryPins.current.isEmpty,
              let field = searchField(in: view), field.inputAccessoryView == nil else { return }
        let button = UIButton(configuration: .plain())
        button.setTitle("Pinned folders", for: .normal)
        button.setImage(UIImage(systemName: "pin"), for: .normal)
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak field] completion in
            let pins = PlaylistLibraryPins.current
            if pins.isEmpty {
                completion([message("No pinned folders")])
            } else if pins.isSubset(of: Set(PlaylistLibraryPins.titles.keys)) {
                completion(folderMenus(pins, field: field, read: read))
            } else {
                load(PlaylistLibraryEntry.libraryURI, read: read) { entries in
                    PlaylistLibraryPins.remember(entries)
                    completion(folderMenus(PlaylistLibraryPins.current, field: field, read: read))
                }
            }
        }])
        button.showsMenuAsPrimaryAction = true

        let toolbar = UIToolbar()
        toolbar.items = [UIBarButtonItem(customView: button), .flexibleSpace()]
        toolbar.sizeToFit()
        field.inputAccessoryView = toolbar
        if field.isFirstResponder { field.reloadInputViews() }
    }

    private static func searchField(in root: UIView) -> UITextField? {
        guard !root.isHidden, root.alpha > 0, root.isUserInteractionEnabled,
              !(root is UITableViewCell) else { return nil }
        if let search = root as? UISearchBar { return search.searchTextField }
        if let field = root as? UITextField, field.isEnabled, !field.isSecureTextEntry { return field }
        for child in root.subviews {
            if let field = searchField(in: child) { return field }
        }
        return nil
    }

    private static func folderMenus(_ pins: Set<String>, field: UITextField?, read: @escaping ReadLibrary) -> [UIMenuElement] {
        let titles = PlaylistLibraryPins.titles
        let folders = pins.compactMap { uri in titles[uri].map { (uri: uri, title: $0) } }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let menus = folders.map { folder in
            folderMenu(title: folder.title, uri: folder.uri, parents: [], field: field, read: read)
        }
        return menus.isEmpty ? [message("Open your pinned folders in Lyssna to refresh them")] : menus
    }

    private static func folderMenu(title: String, uri: String, parents: Set<String>,
                                   field: UITextField?, read: @escaping ReadLibrary) -> UIMenu {
        let visited = parents.union([uri])
        return UIMenu(title: title, image: UIImage(systemName: "folder"), children: [
            UIDeferredMenuElement.uncached { [weak field] completion in
                load(uri, read: read) { entries in
                    let eligible = entries.filter { !$0.isFolder || (visited.count < 12 && !visited.contains($0.uri)) }
                    Task { @MainActor [weak field] in
                        let artwork = await artwork(for: eligible.filter { !$0.isFolder }.compactMap(\.artwork))
                        let actions: [UIMenuElement] = eligible.map { entry in
                            if entry.isFolder {
                                return folderMenu(title: entry.title, uri: entry.uri, parents: visited, field: field, read: read)
                            }
                            let image = entry.artwork.flatMap { artwork[$0] } ?? UIImage(systemName: "magnifyingglass")
                            return UIAction(title: entry.title, image: image) { [weak field] _ in
                                guard let field, field.isFirstResponder else { return }
                                field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
                                field.insertText(entry.title)
                            }
                        }
                        completion(actions.isEmpty ? [message("No playlists available in this folder")] : actions)
                    }
                }
            }
        ])
    }

    private static func artwork(for urls: [URL]) async -> [URL: UIImage] {
        let defaults = UserDefaults.standard
        let key = PlaylistLibraryEntry.showArtworkKey
        guard defaults.object(forKey: key) == nil || defaults.bool(forKey: key) else { return [:] }

        var images = [URL: UIImage]()
        var seen = Set<URL>()
        let missing = urls.filter { url in
            guard seen.insert(url).inserted else { return false }
            if let cached = covers.object(forKey: url as NSURL) {
                images[url] = cached
                return false
            }
            return url.host == "i.scdn.co" || url.host == "mosaic.scdn.co"
        }
        guard !missing.isEmpty else { return images }
        await withTaskGroup(of: (URL, Data?)?.self) { group in
            var remaining = missing.makeIterator()
            for url in missing.prefix(6) {
                _ = remaining.next()
                group.addTask { (url, await fetchArtwork(url)) }
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(1_400))
                return nil
            }
            var received = 0
            while let result = await group.next(), let (url, data) = result {
                if let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                   let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 58
                   ] as CFDictionary) {
                    let image = UIImage(cgImage: pixels, scale: 2, orientation: .up).withRenderingMode(.alwaysOriginal)
                    covers.setObject(image, forKey: url as NSURL)
                    images[url] = image
                }
                received += 1
                if let next = remaining.next() { group.addTask { (next, await fetchArtwork(next)) } }
                if received == missing.count { break }
            }
            group.cancelAll()
        }
        return images
    }

    private nonisolated static func fetchArtwork(_ url: URL) async -> Data? {
        guard let reply = try? await http.request(url), reply.succeeded,
              reply.response.mimeType?.hasPrefix("image/") == true else { return nil }
        return reply.data
    }

    private static func load(_ uri: String, read: ReadLibrary, completion: @escaping ([PlaylistLibraryEntry]) -> Void) {
        var pending: (([PlaylistLibraryEntry]) -> Void)? = completion
        let finish: ([PlaylistLibraryEntry]) -> Void = { entries in
            let callback = pending
            pending = nil
            callback?(entries)
        }
        if read(uri, finish) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish([]) }
        } else {
            finish([])
        }
    }

    private static func message(_ title: String) -> UIAction {
        UIAction(title: title, attributes: .disabled) { _ in }
    }
}
