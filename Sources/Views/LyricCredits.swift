import SafariServices
import SwiftUI

extension LyssnaSettings {
    func creditAlignment(for document: LyricDocument) -> HorizontalAlignment {
        switch lyricAlignment {
        case .leading: return .leading
        case .trailing: return .trailing
        case .natural:
            guard creditsFollowLyrics else { return .leading }
            let last = document.lines.last { !$0.backing }
            let duet = document.lines.contains { $0.singer == .duet && !$0.backing }
            return ((last?.singer == .duet) != (flipDuet && duet)) ? .trailing : .leading
        }
    }
}

struct LyricCredits: View {
    let document: LyricDocument
    var interfaceFont: StageFont = .metropolis
    var showsWriters = true
    var alignment: HorizontalAlignment = .leading
    var playback: Playback?
    var discordUsernames = false
    var rainbowFrame: TimeInterval?

    @State private var creditedRevision: UUID?
    @State private var showContributors = false
    @State private var unisonCredit: LyricCreditLink?
    @State private var discordIdentities = [String: DiscordCreditLookup.Identity]()

    private var attribution: LyssnaAttribution? { document.attribution }
    private var appleSync: Bool { creditedRevision != nil && creditedRevision == attribution?.revisionID }

    private var people: [LyricContributor] {
        if let credited = attribution?.contributors, !credited.isEmpty {
            return credited.sorted { ($0.share ?? 0) > ($1.share ?? 0) }
        }
        return document.contributors.map { LyricContributor(name: $0) }
    }

    private var provider: String {
        let text = document.credit?.replacingOccurrences(
            of: #"(?i)^lyrics provided by:?[[:space:]]*"#, with: "", options: .regularExpression
        ).stripped ?? ""
        if document.source == .lyssna, text.isEmpty || text == document.source.title { return "Lyssna" }
        if document.source == .apple, text.isEmpty || text == document.source.title || text == "Apple Music via Lyssna" {
            return "Apple Music (via Lyssna)"
        }
        if text == "Apple Music via Spicy Lyrics" { return "Apple Music (via Spicy Lyrics)" }
        return text.isEmpty ? document.source.title : text
    }

    private var discordIDs: [String] {
        guard discordUsernames else { return [] }
        return Set((document.creditLinks ?? []).compactMap(discordID)).sorted()
    }

    private func discordID(_ credit: LyricCreditLink) -> String? {
        guard credit.url.host?.lowercased() == "spicylyrics.org" else { return nil }
        let id = credit.discordID ?? credit.url.lastPathComponent
        return DiscordCreditLookup.validID(id) ? id : nil
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 5) {
            if showsWriters && !document.writers.isEmpty {
                LyricWriters(names: document.writers, interfaceFont: interfaceFont, alignment: alignment, rainbowFrame: rainbowFrame)
            }
            providerLine.modifier(LyricRainbow(frame: rainbowFrame))
            if !people.isEmpty || appleSync { communityLine }
            ForEach((document.creditLinks ?? []).sorted { $0.role == "Maker" && $1.role != "Maker" }) { credit in
                externalCredit(credit)
            }
        }
        .font(interfaceFont.styled(.footnote, size: 13, weight: .medium))
        .foregroundStyle(.white.opacity(0.59))
        .tint(.white.opacity(0.86))
        .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
        .task(id: attribution?.revisionID) {
            guard document.timing == .word, !document.estimated, let attribution, let revision = attribution.revisionID else { return }
            if await LyssnaService.shared.creditsAppleSync(attribution), !Task.isCancelled { creditedRevision = revision }
        }
        .task(id: discordIDs) { [ids = discordIDs] in
            discordIdentities = [:]
            for id in ids {
                let identity = await DiscordCreditLookup.shared.lookup(id)
                guard !Task.isCancelled else { return }
                discordIdentities[id] = identity
            }
        }
        .sheet(isPresented: $showContributors) {
            ContributorSheet(people: people, attribution: attribution, appleSync: appleSync, interfaceFont: interfaceFont)
                .preferredColorScheme(.dark)
        }
        .sheet(item: $unisonCredit) { credit in
            if let identity = UnisonPublicProfile.identity(from: credit.url) {
                UnisonProfileScreen(identity: identity, credit: credit, playback: playback).preferredColorScheme(.dark)
            }
        }
    }

    private var providerLine: some View {
        let suffix = document.estimated ? " (+ \(document.timingTitle.lowercased()))"
            : document.splitProviderWords == true ? " (+ extra splits)" : ""
        if document.source == .lrcred {
            var link = AttributedString(provider)
            link.link = URL(string: "https://lrc.red/")
            link.underlineStyle = .single
            var line = AttributedString("Lyrics provided by: ")
            line += link
            line += AttributedString(suffix)
            return Text(line)
        }
        return Text("Lyrics provided by: \(provider)\(suffix)")
    }

    private var communityLine: some View {
        let names = people.prefix(appleSync ? 4 : 5).enumerated().filter { item in
            let person = item.element
            return item.offset == 0 || max(person.share ?? 0, person.textShare ?? 0, person.timingShare ?? 0) >= 30
        }.prefix(2).map(\.element.displayName)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                Text("Contributors:").modifier(LyricRainbow(frame: rainbowFrame))
                avatarStack
                creditedNames(names)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: alignment, spacing: 3) {
                HStack(spacing: 5) {
                    Text("Contributors:").modifier(LyricRainbow(frame: rainbowFrame))
                    avatarStack
                }
                creditedNames(names)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var avatarStack: some View {
        Button { showContributors = true } label: {
            let visible = Array(people.prefix(appleSync ? 4 : 5))
            HStack(spacing: -9) {
                ForEach(Array(visible.enumerated()), id: \.offset) { index, person in
                    CreditAvatar(url: person.avatarURL, size: 21).zIndex(Double(visible.count - index))
                }
                if appleSync { CreditAvatar(apple: true, size: 21) }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View all contributors")
    }

    private func creditedNames(_ names: [String]) -> some View {
        Button { showContributors = true } label: {
            Text((names + (appleSync ? ["Apple Music (sync)"] : [])).joined(separator: ", "))
                .underline(pattern: .solid, color: .white.opacity(0.58))
                .foregroundStyle(.white.opacity(0.88))
                .modifier(LyricRainbow(frame: rainbowFrame))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Show contributor credits")
    }

    private func externalCredit(_ credit: LyricCreditLink) -> some View {
        let label = (credit.role == "Maker" || credit.role == "Uploader")
            ? (credit.role == "Maker" ? "Made by" : "Uploaded by") : credit.role
        return HStack(spacing: 5) {
            if let label { Text(label).modifier(LyricRainbow(frame: rainbowFrame)) }
            if UnisonPublicProfile.identity(from: credit.url) != nil {
                Button { unisonCredit = credit } label: { externalCreditLabel(credit) }.buttonStyle(.plain)
            } else {
                Link(destination: credit.url) { externalCreditLabel(credit) }.buttonStyle(.plain)
            }
        }
    }

    private func externalCreditLabel(_ credit: LyricCreditLink) -> some View {
        let id = discordID(credit)
        let identity = discordUsernames ? id.flatMap { discordIdentities[$0] } : nil
        let display = id == "622852916092469278" ? "Arashii" : credit.name
        let name = discordUsernames && id != nil && id != "622852916092469278"
            ? (identity?.username ?? credit.discordUsername ?? display) : display
        let avatar = credit.avatarURL ?? identity?.avatar
        return HStack(spacing: 5) {
            if let avatar { CreditAvatar(url: avatar, size: 18) }
            Text(name)
                .underline(pattern: .solid, color: .white.opacity(0.58))
                .foregroundStyle(.white.opacity(0.88))
                .modifier(LyricRainbow(frame: rainbowFrame))
        }
    }
}

struct LyricWriters: View {
    let names: [String]
    var interfaceFont: StageFont
    var alignment: HorizontalAlignment = .leading
    var rainbowFrame: TimeInterval?

    var body: some View {
        let label = Text("Written by ").foregroundStyle(.white.opacity(0.59))
        let writers = Text(names.joined(separator: ", ")).foregroundStyle(.white.opacity(0.83))
        Text("\(label)\(writers)")
            .font(interfaceFont.styled(.footnote, size: 13, weight: .medium))
            .multilineTextAlignment(alignment == .trailing ? .trailing : .leading)
            .modifier(LyricRainbow(frame: rainbowFrame))
    }
}

struct CreditAvatar: View {
    var url: URL?
    var apple = false
    let size: CGFloat

    var body: some View {
        Color(white: 0.19)
            .overlay {
                if apple, let image = Self.appleImage {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let url {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                        else { placeholder }
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.28), lineWidth: 1) }
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: "person.fill")
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(.white.opacity(0.82))
    }

    private static let appleImage = LyssnaResources.url("AppleMusicCredit", extension: "png")
        .flatMap { UIImage(contentsOfFile: $0.path) }
}

private struct ContributorSheet: View {
    let people: [LyricContributor]
    let attribution: LyssnaAttribution?
    let appleSync: Bool
    let interfaceFont: StageFont
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 0
    @State private var page: CreditPage?

    private var fittedHeight: CGFloat {
        min(420, max(172, contentHeight + 55))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                        HStack(spacing: 12) {
                            CreditAvatar(url: person.avatarURL, size: 40)
                            VStack(alignment: .leading, spacing: 3) {
                                if attribution != nil, let url = person.profile {
                                    Button { page = CreditPage(url: url) } label: { Text(person.displayName).underline() }
                                        .buttonStyle(.plain)
                                } else {
                                    Text(person.displayName)
                                }
                                let parts = [percentage(person.timingShare, for: "Timing"), percentage(person.textShare, for: "Text")]
                                    .compactMap { $0 }
                                if !parts.isEmpty {
                                    Text(parts.joined(separator: " · "))
                                        .font(interfaceFont.styled(.caption, size: 12))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if appleSync {
                        HStack(spacing: 12) {
                            CreditAvatar(apple: true, size: 40)
                            Text("Apple Music (sync)")
                        }
                    }
                    if let url = attribution?.songPage {
                        Button { page = CreditPage(url: url) } label: {
                            Text("View song on Lyssna").underline()
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                    }
                }
                .font(interfaceFont.styled(.body, size: 16, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
                .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { contentHeight = $0 }
            }
            .background(LyssnaColor.panel)
            .lyssnaPage("Contributors", close: { dismiss() })
        }
        .tint(.white)
        .presentationDetents([.height(fittedHeight), .large])
        .sheet(item: $page) { page in
            CreditPageBrowser(url: page.url)
                .ignoresSafeArea()
        }
    }

    private func percentage(_ value: Double?, for label: String) -> String? {
        guard let value, (0...100).contains(value) else { return nil }
        return "\(label) \((value / 100).formatted(.percent.precision(.fractionLength(0...1))))"
    }
}

private struct CreditPage: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct CreditPageBrowser: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: url)
        browser.dismissButtonStyle = .close
        return browser
    }

    func updateUIViewController(_ browser: SFSafariViewController, context: Context) {}
}
