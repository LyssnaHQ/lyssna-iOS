import SwiftUI
import UIKit

@MainActor enum CreatorKeyClock {
    private struct Press {
        let key: String
        let unmodified: String
        let released: Bool
        let uptime: TimeInterval
    }

    private static var presses = [Press]()
    private static var owner: UUID?

    static func setFocused(_ focused: Bool, owner id: UUID) {
        if focused {
            if owner != id { presses.removeAll() }
            owner = id
        } else if owner == id {
            presses.removeAll()
            owner = nil
        }
    }

    static func receive(_ event: UIPressesEvent) {
        guard owner != nil else { return }
        presses = event.allPresses.compactMap { press in
            guard press.phase == .began || press.phase == .ended, let key = press.key else { return nil }
            let unmodified = key.charactersIgnoringModifiers.lowercased()
            guard CreatorShortcut.keys.contains(unmodified) else { return nil }
            return Press(key: key.characters.lowercased(), unmodified: unmodified,
                         released: press.phase == .ended, uptime: press.timestamp)
        }
    }

    static func take(_ press: KeyPress, owner id: UUID) -> (key: String, uptime: TimeInterval)? {
        guard owner == id else { return nil }
        let characters = press.characters.lowercased()
        let now = ProcessInfo.processInfo.systemUptime
        guard let index = presses.firstIndex(where: {
            $0.released == (press.phase == .up) && ($0.key == characters || $0.unmodified == characters) &&
                (0...1).contains(now - $0.uptime)
        }) else { return nil }
        let stamp = presses.remove(at: index)
        return (stamp.unmodified, stamp.uptime)
    }
}

enum CreatorShortcut: String, CaseIterable, Identifiable {
    case start, next, end, clear
    case previous, following, lineUp, lineDown, jumpBack, jumpForward, replay
    case slower, faster, normalSpeed

    var id: Self { self }

    var defaultKey: String {
        switch self {
        case .start: "f"
        case .next: "g"
        case .end: "h"
        case .clear: "c"
        case .previous: "a"
        case .following: "d"
        case .lineUp: "w"
        case .lineDown: "s"
        case .jumpBack: "r"
        case .jumpForward: "y"
        case .replay: "t"
        case .slower: "["
        case .faster: "]"
        case .normalSpeed: "'"
        }
    }

    var title: String {
        switch self {
        case .start: "Start word"
        case .next: "End word and start next"
        case .end: "End word"
        case .clear: "Clear word timing"
        case .previous: "Previous word"
        case .following: "Next word"
        case .lineUp: "Previous line"
        case .lineDown: "Next line"
        case .jumpBack: "Seek to previous word"
        case .jumpForward: "Seek to next word"
        case .replay: "Replay line"
        case .slower: "Slower local audio"
        case .faster: "Faster local audio"
        case .normalSpeed: "Normal speed"
        }
    }

    static let keys = Array("abcdefghijklmnopqrstuvwxyz1234567890[]'.,-/").map(String.init)

    static func bindings(_ data: Data) -> [Self: String] {
        let defaults = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.defaultKey) })
        guard let saved = try? JSONDecoder().decode([String: String].self, from: data) else { return defaults }
        let bindings = Dictionary(uniqueKeysWithValues: allCases.map { ($0, saved[$0.rawValue] ?? $0.defaultKey) })
        let values = Set(bindings.values)
        return values.count == allCases.count && values.isSubset(of: keys) ? bindings : defaults
    }

    var marksTiming: Bool { self == .start || self == .next || self == .end }

    static func action(for press: KeyPress, key: String?, bindings: [Self: String]) -> Self? {
        guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch press.key {
        case .leftArrow: return .previous
        case .rightArrow: return .following
        case .upArrow: return .lineUp
        case .downArrow: return .lineDown
        case .delete, .deleteForward: return .clear
        default: return bindings.first { $0.value == (key ?? press.characters.lowercased()) }?.key
        }
    }
}

struct CreatorShortcutSettings: View {
    @Binding var stored: Data
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let bindings = CreatorShortcut.bindings(stored)
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    ForEach(CreatorShortcut.allCases) { action in
                        Picker(action.title, selection: Binding(get: { bindings[action, default: action.defaultKey] }, set: { key in
                            var updated = bindings
                            if let previous = bindings.first(where: { $0.value == key })?.key {
                                updated[previous] = updated[action]
                            }
                            updated[action] = key
                            stored = (try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: updated.map {
                                ($0.key.rawValue, $0.value)
                            }))) ?? Data()
                        })) {
                            ForEach(CreatorShortcut.keys, id: \.self) { Text($0.uppercased()).tag($0) }
                        }
                    }
                } header: {
                    Text("Bindings")
                } footer: {
                    Text("Arrow keys move the selection. Space plays or pauses. Delete clears word timing. Control–hyphen inserts an em dash while typing.")
                }
                LyssnaSection {
                    Button("Restore defaults") { stored = Data() }
                }
            }
            .navigationTitle("Creator Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct CreatorEmDashShortcut: ViewModifier {
    @State private var anchor = AnchorView()

    func body(content: Content) -> some View {
        content.background {
            Anchor(view: anchor)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            Button("Insert an em dash", action: anchor.insertEmDash)
                .keyboardShortcut("-", modifiers: .control)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private struct Anchor: UIViewRepresentable {
        let view: AnchorView

        func makeUIView(context: Context) -> AnchorView { view }
        func updateUIView(_ view: AnchorView, context: Context) {}
    }

    private final class AnchorView: UIView {
        func insertEmDash() {
            guard window?.isKeyWindow == true, let editor = hostingView(),
                  let field = focusedTextInput(in: editor), field.markedTextRange == nil else { return }
            field.insertText("—")
        }

        private func hostingView() -> UIView? {
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController { return controller.viewIfLoaded }
                responder = current.next
            }
            return nil
        }

        private func focusedTextInput(in view: UIView) -> (any UITextInput)? {
            if view.isFirstResponder {
                if let field = view as? UITextField, field.isEnabled, !field.isSecureTextEntry,
                   allowsText(field.keyboardType) { return field }
                if let editor = view as? UITextView, editor.isEditable, allowsText(editor.keyboardType) { return editor }
                return nil
            }
            for child in view.subviews {
                if let field = focusedTextInput(in: child) { return field }
            }
            return nil
        }

        private func allowsText(_ keyboard: UIKeyboardType) -> Bool {
            ![.numbersAndPunctuation, .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad].contains(keyboard)
        }
    }
}
