import UIKit

@MainActor
enum PlaylistPickerShortcuts {
    typealias ReadLibrary = (String, @escaping ([PlaylistLibraryEntry]) -> Void) -> Bool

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
            UIMenu(title: folder.title, image: UIImage(systemName: "folder"), children: [
                UIDeferredMenuElement.uncached { [weak field] completion in
                    load(folder.uri, read: read) { entries in
                        let actions = entries.filter { !$0.isFolder }.map { entry in
                            UIAction(title: entry.title, image: UIImage(systemName: "magnifyingglass")) { [weak field] _ in
                                guard let field, field.isFirstResponder else { return }
                                field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
                                field.insertText(entry.title)
                            }
                        }
                        completion(actions.isEmpty ? [message("No playlists available in this folder")] : actions)
                    }
                }
            ])
        }
        return menus.isEmpty ? [message("Open your pinned folders in Lyssna to refresh them")] : menus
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
