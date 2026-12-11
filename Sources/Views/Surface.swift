import SwiftUI

private struct LyssnaInterfaceFontKey: EnvironmentKey {
    static let defaultValue = StageFont.metropolis
}

private struct LyssnaPageBackKey: EnvironmentKey {
    static let defaultValue = true
}

private struct LyssnaReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var lyssnaMotionDisabled: Bool {
        get { self[LyssnaReduceMotionKey.self] }
        set { self[LyssnaReduceMotionKey.self] = newValue }
    }

    var lyssnaReduceMotion: Bool { accessibilityReduceMotion || lyssnaMotionDisabled }
    var lyssnaInterfaceFont: StageFont {
        get { self[LyssnaInterfaceFontKey.self] }
        set { self[LyssnaInterfaceFontKey.self] = newValue }
    }

    var lyssnaPageBack: Bool {
        get { self[LyssnaPageBackKey.self] }
        set { self[LyssnaPageBackKey.self] = newValue }
    }
}

enum LyssnaSurface {
    static let field = Color(white: 0.16)
    static let hover = Color(white: 0.20)
    static let muted = Color(white: 0.69)
    static let rule = Color.white.opacity(0.10)
    static let corner: CGFloat = 8
}

struct LyssnaList<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        List { content() }
            .listStyle(.plain)
            .listSectionSpacing(12)
            .scrollContentBackground(.hidden)
            .background(LyssnaColor.panel)
            .environment(\.defaultMinListRowHeight, 46)
            .font(font.styled(.subheadline, size: 15))
            .foregroundStyle(.white.opacity(0.94))
            .tint(LyssnaColor.accent)
            .toggleStyle(LyssnaToggleStyle())
            .disclosureGroupStyle(LyssnaDisclosureStyle())
    }
}

struct LyssnaSection<Content: View, Header: View, Footer: View>: View {
    let content: Content
    let header: Header
    let footer: Footer
    @Environment(\.lyssnaInterfaceFont) private var font

    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header, @ViewBuilder footer: () -> Footer) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    var body: some View {
        Section {
            content
                .listRowBackground(LyssnaColor.panel)
                .listRowSeparatorTint(LyssnaSurface.rule)
                .listRowInsets(.init(top: 8, leading: 20, bottom: 8, trailing: 20))
        } header: {
            header
                .font(font.styled(.headline, size: 17, weight: .bold))
                .foregroundStyle(.white)
                .textCase(nil)
                .listRowInsets(.init(top: 12, leading: 20, bottom: 6, trailing: 20))
                .listRowBackground(LyssnaColor.panel)
        } footer: {
            footer
                .font(font.styled(.footnote, size: 13))
                .foregroundStyle(LyssnaSurface.muted)
                .textCase(nil)
                .listRowInsets(.init(top: 6, leading: 20, bottom: 12, trailing: 20))
                .listRowBackground(LyssnaColor.panel)
        }
    }
}

extension LyssnaSection where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

extension LyssnaSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension LyssnaSection where Header == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(content: content, header: { EmptyView() }, footer: footer)
    }
}

extension LyssnaSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

struct LyssnaHeader<Trailing: View>: View {
    let title: String
    var leadingLabel: String?
    var leadingIcon = "chevron.left"
    var goBack: (() -> Void)?
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        HStack(spacing: 8) {
            if let leadingLabel, let goBack {
                LyricControl(icon: leadingIcon, label: leadingLabel, action: goBack)
                    .padding(.leading, -8)
            }
            Text(title)
                .font(font.styled(.title2, size: 22, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .layoutPriority(1)
            Spacer(minLength: 0)
            trailing().font(font.styled(.subheadline, size: 15, weight: .semibold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .frame(minHeight: 56)
        .foregroundStyle(.white)
        .background(LyssnaColor.ink.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(LyssnaSurface.rule).frame(height: 1) }
    }
}

private struct LyssnaPage<Trailing: View>: ViewModifier {
    let title: String
    let back: Bool
    let close: (() -> Void)?
    let trailing: () -> Trailing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.lyssnaPageBack) private var showsBack

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LyssnaColor.panel.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) {
                let canGoBack = back && showsBack
                LyssnaHeader(title: title, leadingLabel: close != nil ? "Close" : (canGoBack ? "Back" : nil),
                             leadingIcon: close != nil ? "xmark" : "chevron.left",
                             goBack: close ?? { dismiss() }, trailing: trailing)
            }
            .navigationTitle(title)
            .toolbar(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .tint(LyssnaColor.accent)
    }
}

extension View {
    func lyssnaPage<Trailing: View>(_ title: String, back: Bool = true, close: (() -> Void)? = nil,
                                   @ViewBuilder trailing: @escaping () -> Trailing) -> some View {
        modifier(LyssnaPage(title: title, back: back, close: close, trailing: trailing))
    }

    func lyssnaPage(_ title: String, back: Bool = true, close: (() -> Void)? = nil) -> some View {
        lyssnaPage(title, back: back, close: close) { EmptyView() }
    }
}

struct LyssnaButtonStyle: ButtonStyle {
    var primary = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.lyssnaInterfaceFont) private var font

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font.styled(.subheadline, size: 15, weight: .semibold))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .frame(minHeight: 36)
            .foregroundStyle(primary ? Color.black : Color.white)
            .background(fill(pressed: configuration.isPressed),
                        in: .rect(cornerRadius: LyssnaSurface.corner))
            .opacity(enabled ? 1 : 0.42)
    }

    private func fill(pressed: Bool) -> Color {
        if destructive { return LyssnaColor.rgb(pressed ? 0x8f2e32 : 0xa9373c) }
        if primary { return Color(white: pressed ? 0.87 : 1) }
        return pressed ? LyssnaSurface.hover : LyssnaSurface.field
    }
}

struct LyssnaToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .center, spacing: 12) {
                configuration.label
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Capsule()
                    .fill(configuration.isOn ? LyssnaColor.accent : Color(white: 0.43))
                    .frame(width: 40, height: 24)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 18, height: 18).padding(3)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: configuration.isOn)
                    .opacity(enabled ? 1 : 0.5)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
    }
}

struct LyssnaSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(LyssnaSurface.muted))
                .foregroundStyle(.white)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark").padding(5) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 40)
        .foregroundStyle(LyssnaSurface.muted)
        .background(LyssnaSurface.field, in: .rect(cornerRadius: LyssnaSurface.corner))
    }
}

struct LyssnaRange: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var typedStep: Double? = nil
    var inputScale = 1.0
    var unit = ""
    var resetValue: Double? = nil
    let format: (Double) -> String
    @Environment(\.isEnabled) private var enabled
    @ScaledMetric(relativeTo: .subheadline) private var numericFieldWidth = 80.0
    @FocusState private var editingValue: Bool
    @State private var draft: String?

    private var span: Double { range.upperBound - range.lowerBound }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text(title).accessibilityHidden(true)
                Spacer(minLength: 3)
                if let resetValue {
                    Button("Reset") {
                        draft = nil
                        editingValue = false
                        value = resetValue
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                    .disabled(abs(value - resetValue) < 0.000_000_001)
                    .accessibilityLabel("Reset \(title)")
                }
                numericField
            }
            bar
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var numericField: some View {
        HStack(spacing: 3) {
            TextField("\(title) value", text: Binding(
                get: { draft ?? (editingValue ? numericValue : format(value)) },
                set: { draft = $0 }
            ))
            .multilineTextAlignment(.trailing)
            .keyboardType(.numbersAndPunctuation)
            .submitLabel(.done)
            .focused($editingValue)
            .onSubmit { editingValue = false }
            .onChange(of: editingValue) { _, active in
                if !active { commitDraft() }
            }
            .onKeyPress(.escape) {
                draft = nil
                editingValue = false
                return .handled
            }
            .frame(width: min(130, numericFieldWidth))
            if editingValue, !unit.isEmpty {
                Text(unit).foregroundStyle(LyssnaSurface.muted).accessibilityHidden(true)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(LyssnaSurface.field, in: .rect(cornerRadius: 5))
    }

    private var numericValue: String {
        (value * inputScale).formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
    }

    private func commitDraft() {
        guard let draft else { return }
        self.draft = nil
        let separator = Locale.current.decimalSeparator ?? "."
        let text = draft.stripped.replacingOccurrences(of: separator, with: ".")
            .replacingOccurrences(of: "−", with: "-")
        let ascii = text.map { character in character.wholeNumberValue.map(String.init) ?? String(character) }.joined()
        guard ascii.wholeMatch(of: #/[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)/#) != nil,
              let number = Double(ascii), number.isFinite else { return }
        apply(number / inputScale - range.lowerBound, step: typedStep ?? step)
    }

    private var bar: some View {
        StageSeekBar(value: value - range.lowerBound, duration: span, enabled: enabled, label: title,
                     valueDescription: format(value), adjustment: step ?? span / 20, color: LyssnaColor.accent,
                     scrub: update, commit: update, cancel: {})
    }

    private func update(_ position: Double) {
        draft = nil
        editingValue = false
        apply(position, step: step)
    }

    private func apply(_ position: Double, step: Double?) {
        let bounded = min(span, max(0, position))
        let next = step.map { (bounded / $0).rounded() * $0 } ?? bounded
        value = min(range.upperBound, max(range.lowerBound, range.lowerBound + next))
    }
}

struct LyssnaTabRow: View {
    let title: String
    let icon: String
    var selected = false
    var arrow = false
    var badges: [SettingsBadgeID] = []
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 20)
                .foregroundStyle(selected ? LyssnaColor.accent : LyssnaSurface.muted)
                .accessibilityHidden(true)
            Text(title).font(font.styled(.subheadline, size: 15, weight: .semibold))
            Spacer(minLength: 0)
            if !badges.isEmpty { SettingsBadge(ids: badges) }
            if arrow {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LyssnaSurface.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .foregroundStyle(selected ? .white : .white.opacity(0.85))
        .background(selected ? LyssnaSurface.hover : .clear, in: .rect(cornerRadius: LyssnaSurface.corner))
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct LyssnaMessage<Actions: View>: View {
    let title: String
    let icon: String
    var detail: String?
    var rainbowFrame: TimeInterval?
    @ViewBuilder let actions: () -> Actions
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 26, weight: .regular))
                .foregroundStyle(LyssnaSurface.muted).accessibilityHidden(true)
            Text(title).font(font.styled(.title2, size: 22, weight: .bold))
                .accessibilityAddTraits(.isHeader)
                .modifier(LyricRainbow(frame: rainbowFrame))
            if let detail {
                Text(detail)
                    .font(font.styled(.subheadline, size: 15))
                    .foregroundStyle(LyssnaSurface.muted)
                    .modifier(LyricRainbow(frame: rainbowFrame))
            }
            actions().buttonStyle(LyssnaButtonStyle())
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension LyssnaMessage where Actions == EmptyView {
    init(_ title: String, icon: String, detail: String? = nil, rainbowFrame: TimeInterval? = nil) {
        self.init(title: title, icon: icon, detail: detail, rainbowFrame: rainbowFrame, actions: { EmptyView() })
    }
}

struct LyssnaActionPanel<Content: View>: View {
    let title: String
    let height: CGFloat
    var back: (() -> Void)?
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                if let back { LyricControl(icon: "chevron.left", label: "Back", action: back) }
                Text(title)
                    .font(font.styled(.headline, size: 17, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, back == nil ? 13 : 0)
                Spacer(minLength: 0)
                LyricControl(icon: "xmark", label: "Dismiss menu", action: close)
            }
            Divider().overlay(LyssnaSurface.rule)
            ScrollView {
                VStack(spacing: 0) { content() }.padding(5)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height)
        }
        .foregroundStyle(.white)
        .background(LyssnaSurface.field, in: .rect(cornerRadius: LyssnaSurface.corner))
        .overlay { RoundedRectangle(cornerRadius: LyssnaSurface.corner).strokeBorder(LyssnaSurface.rule) }
        .shadow(color: .black.opacity(0.45), radius: 12, y: 5)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
    }
}

struct LyssnaActionRow: View {
    let title: String
    let icon: String
    var selected = false
    var showsSubmenu = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.lyssnaInterfaceFont) private var font

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(selected ? LyssnaColor.accent : LyssnaSurface.muted)
                    .frame(width: 19)
                    .accessibilityHidden(true)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                if selected || showsSubmenu {
                    Image(systemName: selected ? "checkmark" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? LyssnaColor.accent : LyssnaSurface.muted)
                        .accessibilityHidden(true)
                }
            }
            .font(font.styled(.subheadline, size: 15, weight: .medium))
            .foregroundStyle(.white.opacity(enabled ? 0.94 : 0.44))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 9)
            .frame(minHeight: 43)
            .background(selected ? LyssnaSurface.hover : .clear, in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct LyssnaPanelBackdrop: View {
    var close: () -> Void

    var body: some View {
        Color.black.opacity(0.22)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityHidden(true)
    }
}

struct LyssnaEntryMenu: View {
    let atBottom: Bool
    let close: () -> Void
    let open: (Bool) -> Void

    var body: some View {
        ZStack(alignment: atBottom ? .bottomTrailing : .topTrailing) {
            LyssnaPanelBackdrop(close: close)
            LyssnaActionPanel(title: "Lyssna", height: 98, close: close) {
                LyssnaActionRow(title: "Lyrics", icon: "mic") { open(false) }
                LyssnaActionRow(title: "Settings", icon: "slider.horizontal.3") { open(true) }
            }
            .frame(width: 238)
            .padding(.trailing, 17)
            .padding(atBottom ? .bottom : .top, 52)
        }
    }
}

struct LyssnaDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    configuration.label
                    Spacer(minLength: 0)
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LyssnaSurface.muted)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.white)
                .frame(minHeight: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 6) { configuration.content }
                    .buttonStyle(.borderless)
                    .padding(.leading, 10)
                    .padding(.bottom, 6)
            }
        }
    }
}
