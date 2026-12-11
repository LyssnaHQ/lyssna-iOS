import SwiftUI

struct ReviewDiffScreen: View {
    let title: String
    let diff: ReviewDiff
    var quoteDestinations = [ReviewQuoteDestination]()
    var quote: ((ReviewDiff.Row, ReviewQuoteDestination) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var showUnchanged = false

    var body: some View {
        NavigationStack {
            LyssnaList {
                LyssnaSection {
                    if diff.changes.isEmpty {
                        Text("No changes to these lyrics")
                    } else {
                        Text(diff.changes.map(\.rawValue).joined(separator: " · "))
                            .foregroundStyle(.secondary)
                    }
                    if diff.offsetChanged {
                        Text("Lyric offset \(timestamp(diff.earlierOffset)) → \(timestamp(diff.submittedOffset))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Include unchanged lines", isOn: $showUnchanged)
                } header: {
                    Text(title)
                } footer: {
                    if diff.truncated { Text("Showing up to 2,000 lines from each revision.") }
                }
                LyssnaSection("Line changes") {
                    ForEach(diff.rows.filter { showUnchanged || !$0.changes.isEmpty }) { row in
                        detail(row)
                    }
                }
            }
            .lyssnaPage("Compare revisions", close: { dismiss() })
        }
    }

    private func detail(_ row: ReviewDiff.Row) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            switch row.kind {
            case .added:
                Label(row.after?.text ?? "", systemImage: "plus.circle")
                    .foregroundStyle(LyssnaColor.mint)
                    .accessibilityLabel("Added: \(row.after?.text ?? "")")
            case .removed:
                Label(row.before?.text ?? "", systemImage: "minus.circle")
                    .foregroundStyle(.red)
                    .accessibilityLabel("Removed: \(row.before?.text ?? "")")
            case .same:
                Text(row.after?.text ?? "")
            }
            if row.changes.contains(.timing), let start = row.before?.start, let end = row.after?.start {
                Text("Start \(timestamp(start)) to \(timestamp(end))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if row.changes.contains(.sections) || row.changes.contains(.singers) || row.changes.contains(.backing) {
                if let before = row.before { ReviewVocalLabels(line: before) }
                if let after = row.after { ReviewVocalLabels(line: after) }
            }
            if !row.changes.isEmpty {
                Text(row.changes.map(\.rawValue).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let quote, !quoteDestinations.isEmpty {
                Menu("Quote line", systemImage: "quote.bubble") {
                    ForEach(quoteDestinations) { destination in
                        Button(destination.rawValue) { quote(row, destination) }
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .textSelection(.enabled)
    }

    private func timestamp(_ position: TimeInterval) -> String {
        position.formatted(.number.precision(.fractionLength(3))) + " s"
    }
}
