import SwiftUI

/// The reader's overlay: where you are, and the switches for layout, direction and chapters.
struct MangaReaderHUD: View {
    @Bindable var model: MangaReaderModel
    let close: () -> Void
    @Environment(\.theme) private var theme
    @FocusState private var focused: Control?

    private enum Control: Hashable { case mode, retry }

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer()
            panel
        }
        .background(
            LinearGradient(stops: [
                .init(color: .black.opacity(0.75), location: 0), .init(color: .clear, location: 0.3),
                .init(color: .clear, location: 0.5), .init(color: .black.opacity(0.9), location: 1),
            ], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        )
        .defaultFocus($focused, isFailed ? .retry : .mode)
        .onAppear { focused = isFailed ? .retry : .mode }
    }

    private var isFailed: Bool { if case .failed = model.phase { return true } else { return false } }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.manga.title).font(.harborRowTitle).foregroundStyle(.white).lineLimit(1)
            Text(model.chapter?.label ?? "").font(.harborLabel).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, 60)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 26) {
            if model.pageCount > 0 {
                HStack(spacing: 24) {
                    Text("Page \(model.pageLabel) of \(model.pageCount)")
                        .font(.harborLabel).monospacedDigit().foregroundStyle(.white)
                    GeometryReader { geo in
                        let fraction = CGFloat(model.page + 1) / CGFloat(max(1, model.pageCount))
                        ZStack(alignment: model.rtl && model.mode != .strip ? .trailing : .leading) {
                            Capsule().fill(.white.opacity(0.2))
                            Capsule().fill(theme.accent).frame(width: max(8, geo.size.width * min(1, fraction)))
                        }
                    }
                    .frame(height: 8)
                    Text("Chapter \(model.chapterIndex + 1) of \(model.chapters.count)")
                        .font(.harborCaption).monospacedDigit().foregroundStyle(.white.opacity(0.65))
                }
            }
            ScrollView(.horizontal) {
                HStack(spacing: 20) {
                    if isFailed {
                        Button { model.retry(); model.hudVisible = false } label: { Label("Try again", systemImage: "arrow.clockwise") }
                            .buttonStyle(HarborButtonStyle(.primary, compact: true))
                            .focused($focused, equals: .retry)
                    }
                    Button { model.mode = next(after: model.mode) } label: { Label(model.mode.title, systemImage: model.mode.symbol) }
                        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                        .focused($focused, equals: .mode)
                    if model.mode != .strip {
                        Button { model.rtl.toggle() } label: {
                            Label(model.rtl ? "Right to left" : "Left to right", systemImage: model.rtl ? "arrow.left" : "arrow.right")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    }
                    if model.mode == .double {
                        Button { model.singleCover.toggle() } label: {
                            Label(model.singleCover ? "Cover alone" : "Cover paired", systemImage: "rectangle.portrait.lefthalf.inset.filled")
                        }
                        .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    }
                    Button { model.autoNext.toggle() } label: {
                        Label(model.autoNext ? "Auto next chapter" : "Ask before next chapter", systemImage: "forward.end")
                    }
                    .buttonStyle(HarborButtonStyle(.secondary, compact: true))
                    Button { model.openPreviousChapter() } label: { Label("Previous chapter", systemImage: "chevron.left") }
                        .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                        .disabled(!model.hasPreviousChapter)
                    Button { model.openNextChapter() } label: { Label("Next chapter", systemImage: "chevron.right") }
                        .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                        .disabled(!model.hasNextChapter)
                    Button(action: close) { Label("Close reader", systemImage: "xmark") }
                        .buttonStyle(HarborButtonStyle(.ghost, compact: true))
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
            .padding(.horizontal, -Metrics.gutter)
            .padding(.vertical, -24)
            Text(hint).font(.harborTiny).foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.bottom, 54)
        .focusSection()
    }

    private var hint: String {
        switch model.mode {
        case .strip: return "Up and down scroll · Left and right jump a page · Play/Pause or Back hides this menu"
        default: return "\(model.rtl ? "Left" : "Right") turns to the next page · Play/Pause or Back hides this menu"
        }
    }

    private func next(after mode: MangaReaderMode) -> MangaReaderMode {
        let all = MangaReaderMode.allCases
        return all[((all.firstIndex(of: mode) ?? 0) + 1) % all.count]
    }
}
