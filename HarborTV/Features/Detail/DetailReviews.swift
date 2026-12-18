import SwiftUI

/// Reviews of a title, fetched when the viewer opens them. A spoiler stays covered until it is selected.
struct DetailReviewsSheet: View {
    let title: String
    let source: String
    let load: () async throws -> [TitleReview]

    @State private var reviews: [TitleReview]?
    @State private var failure: String?
    @State private var reading: TitleReview?
    @State private var attempt = 0
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DetailSheetPanel(width: 1360) {
            VStack(alignment: .leading, spacing: 24) {
                DetailSheetHeader(title: title, about: "Reviews on \(source)")
                content.frame(maxWidth: .infinity, minHeight: 300, maxHeight: 640)
                Button("Close") { dismiss() }.buttonStyle(HarborButtonStyle(.secondary))
            }
        }
        .task(id: attempt) {
            failure = nil
            do { reviews = try await load() } catch { if !Task.isCancelled { failure = TitleReviews.Unavailable().errorDescription } }
        }
        .fullScreenCover(item: $reading) { review in
            DetailTextSheet(title: review.author, subtitle: review.facts, text: review.text)
                .environment(\.theme, theme)
                .presentationBackground(.clear)
        }
    }

    @ViewBuilder private var content: some View {
        if let reviews, !reviews.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(reviews) { review in
                        if Studio.on {
                            Button { reading = review } label: { StudioReviewRow(review: review) }.buttonStyle(ListRowButtonStyle())
                        } else {
                            Button { reading = review } label: { row(review) }.buttonStyle(DetailParagraphStyle())
                        }
                    }
                }
                .padding(.horizontal, Studio.on ? 14 : 0)
                .padding(.vertical, 8)
            }
        } else if reviews != nil {
            StatusView(symbol: "text.quote", title: "No reviews yet", message: "Nobody on \(source) has written about this one.")
        } else if let failure {
            StatusView(symbol: "wifi.exclamationmark", title: "No reviews right now", message: failure, actionTitle: "Try again") { attempt += 1 }
        } else {
            LoadingView(caption: "Getting reviews")
        }
    }

    private func row(_ review: TitleReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Text(review.author).font(.harborLabel).lineLimit(1)
                Text(review.facts).font(.harborCaption).foregroundStyle(theme.inkSubtle).lineLimit(1)
            }
            if review.isSpoiler {
                Label("This one has spoilers. Select to read it.", systemImage: "eye.slash").font(.harborBody)
            } else {
                Text(review.text.replacingOccurrences(of: "\n", with: " ")).font(.harborBody).lineSpacing(4).lineLimit(3).multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StudioReviewRow: View {
    let review: TitleReview
    @Environment(\.rowIsFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(review.author).font(.studio(Studio.labelSize, .semibold))
                Text(review.facts).font(.studio(20)).foregroundStyle(quiet)
            }
            .lineLimit(1)
            Group {
                if review.isSpoiler {
                    Label("This one has spoilers. Select to read it.", systemImage: "eye.slash")
                } else {
                    Text(review.text.replacingOccurrences(of: "\n", with: " ")).lineSpacing(4).lineLimit(3).multilineTextAlignment(.leading)
                }
            }
            .font(.studio(Studio.labelSize)).foregroundStyle(quiet)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private var quiet: Color { focused ? theme.canvas.opacity(0.75) : theme.inkMuted }
}
