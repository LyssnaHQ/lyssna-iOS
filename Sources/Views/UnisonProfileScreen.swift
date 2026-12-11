import SwiftUI

struct UnisonProfileScreen: View {
    let identity: String
    let credit: LyricCreditLink
    var playback: Playback?
    @Environment(\.dismiss) private var dismiss
    @State private var profile: UnisonPublicProfile?
    @State private var submissions = [UnisonPublicProfile.Submission]()
    @State private var loading = true
    @State private var selection: UnisonPublicProfile.Submission?
    @State private var playFailure: Int?

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    HStack(spacing: 14) {
                        CreditAvatar(url: CreditPortrait.url(profile?.avatarUrl) ?? credit.avatarURL, size: 58)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(profile?.displayName ?? credit.name).font(.title2.weight(.bold))
                            if let handle = profile?.handle { Text("@\(handle)").foregroundStyle(.secondary) }
                        }
                    }
                    if let profile {
                        if profile.community != true, let tier = profile.tier { LabeledContent("Tier", value: tier) }
                        if profile.ranked == true { stat("Rank", value: profile.rank) }
                        stat("Level", value: profile.level)
                        stat("Songs synced", value: profile.submissionCount)
                        stat("Upvotes", value: profile.totalUpvotes)
                        stat("Badges", value: profile.badgeCount)
                        if let progress = profile.progress { ProgressView("Progress to next level", value: progress) }
                    }
                    Link("View profile on Unison", destination: profile?.profileURL ?? credit.url)
                }
                if loading || !submissions.isEmpty {
                    LyssnaSection("Recent syncs") {
                        if loading { ProgressView() }
                        ForEach(submissions, id: \.id) { submission in
                            submissionRow(submission)
                        }
                    }
                }
                if let badges = profile?.featured, !badges.isEmpty {
                    LyssnaSection("Featured badges") {
                        ForEach(Array(badges.prefix(5).enumerated()), id: \.offset) { _, badge in
                            Label(badge.name, systemImage: "medal")
                        }
                    }
                }
            }
            .lyssnaPage("Unison curator", close: { dismiss() })
        }
        .task(id: identity) {
            async let details = try? UnisonPublicProfile.read(identity)
            async let recent = try? UnisonPublicProfile.recentSubmissions(identity)
            profile = await details
            submissions = await recent ?? []
            loading = false
        }
        .task(id: selection?.id) {
            guard let selection, let playback else { return }
            playFailure = nil
            let uri = await UnisonSpotifyMatch.find(selection, playback: playback, service: .shared)
            guard !Task.isCancelled else { return }
            if let uri, playback.playTrack?(uri) == true {
                dismiss()
            } else {
                playFailure = selection.id
                self.selection = nil
            }
        }
    }

    @ViewBuilder private func stat(_ label: String, value: Int?) -> some View {
        if let value, value >= 0 { LabeledContent(label, value: value.formatted()) }
    }

    private func submissionRow(_ item: UnisonPublicProfile.Submission) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: item.artwork) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(LyssnaSurface.field)
                }
            }
            .frame(width: 45, height: 45)
            .clipShape(.rect(cornerRadius: 5))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                let song = LyricsHTTP.url(host: UnisonPublicProfile.host, path: "/song/\(item.videoId)")
                Link(destination: song) {
                    Text(item.song).font(.subheadline.weight(.semibold))
                }
                let details = [item.artist, item.album, item.timing].compactMap { $0?.stripped }.filter { !$0.isEmpty }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                if playFailure == item.id || playback?.searchRecordings == nil || playback?.playTrack == nil {
                    let search = [item.song, item.artist].compactMap { $0 }.joined(separator: " ")
                    Link(destination: LyricsHTTP.url(host: "open.spotify.com", path: "/search/\(search.replacingOccurrences(of: "/", with: " "))")) {
                        Label("Find in Spotify", systemImage: "magnifyingglass")
                            .font(.caption)
                    }
                }
            }
            Spacer(minLength: 0)
            if playback?.searchRecordings != nil, playback?.playTrack != nil {
                if selection?.id == item.id { ProgressView().frame(width: 44, height: 44) }
                else {
                    Button {
                        selection = item
                    } label: {
                        Image(systemName: "play.fill").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Play \(item.song) in Spotify")
                }
            }
        }
    }
}
