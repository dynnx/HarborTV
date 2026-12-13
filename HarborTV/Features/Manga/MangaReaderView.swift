import SwiftUI

/// The full-screen manga reader. Present it with `.fullScreenCover(item:)`.
///
/// Remote: left/right turn pages (following the reading direction), up/down scroll the long strip, Select or
/// Play/Pause toggles the HUD, Menu/Back closes the HUD and then the reader.
struct MangaReaderView: View {
    @State private var model: MangaReaderModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @FocusState private var focus: Target?

    private enum Target: Hashable { case page, hud }

    init(session: MangaReaderSession) {
        _model = State(initialValue: MangaReaderModel(session: session))
    }

    private var reduceMotion: Bool { AppSettings.shared[.reduceMotion] }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.043, green: 0.043, blue: 0.051).ignoresSafeArea()
                content(geo.size)
                pageCatcher
                if let toast = model.toast, !model.hudVisible { toastView(toast) }
                if model.hudVisible {
                    MangaReaderHUD(model: model, close: { dismiss() })
                        .focused($focus, equals: .hud)
                        .transition(.opacity)
                }
            }
            .onAppear { model.setViewport(stripWidth: min(1100, geo.size.width), height: geo.size.height) }
            .onChange(of: geo.size) { _, size in model.setViewport(stripWidth: min(1100, size.width), height: size.height) }
        }
        .ignoresSafeArea()
        .defaultFocus($focus, .page)
        .onPlayPauseCommand { toggleHUD() }
        .onExitCommand {
            if model.hudVisible { toggleHUD() } else { dismiss() }
        }
        .onDisappear { model.close() }
        .animation(.easeOut(duration: reduceMotion ? 0 : 0.2), value: model.hudVisible)
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }

    private func toggleHUD() {
        model.hudVisible.toggle()
        focus = model.hudVisible ? .hud : .page
    }

    /// An invisible button that owns focus while reading, so the remote's directions arrive as move commands.
    private var pageCatcher: some View {
        Button(action: toggleHUD) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
            .buttonStyle(MangaBareButtonStyle())
            .focused($focus, equals: .page)
            .disabled(model.hudVisible)
            .onMoveCommand { model.move($0) }
            .accessibilityLabel("Page \(model.pageLabel) of \(model.pageCount)")
    }

    @ViewBuilder
    private func content(_ size: CGSize) -> some View {
        switch model.phase {
        case .loading:
            LoadingView(caption: model.chapter?.label)
        case .failed(let message):
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 64, weight: .light)).foregroundStyle(theme.inkSubtle)
                Text("Couldn't open this chapter").font(.harborRowTitle).foregroundStyle(theme.ink)
                Text(message).font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).frame(maxWidth: 900)
                Text("Press Select for the reader menu to retry or pick another chapter.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
            }
        case .ready:
            if model.mode == .strip { MangaStripPages(model: model, size: size) } else { spread(size) }
        }
    }

    private func spread(_ size: CGSize) -> some View {
        let shown = model.visiblePages
        return ZStack {
            HStack(spacing: 0) {
                ForEach(shown, id: \.self) { index in
                    MangaReaderPage(model: model, index: index)
                        .frame(maxWidth: size.width / CGFloat(max(1, shown.count)), maxHeight: size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .id("\(model.chapter?.id ?? "")#\(shown.first ?? 0)")
            .transition(.opacity)
        }
        .animation(.easeOut(duration: reduceMotion ? 0 : 0.16), value: model.page)
    }

    private func toastView(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.harborLabel)
                .foregroundStyle(.white)
                .padding(.horizontal, 30).padding(.vertical, 14)
                .background(.black.opacity(0.78), in: Capsule())
                .padding(.bottom, 60)
        }
        .transition(.opacity)
        .allowsHitTesting(false)
    }
}

/// A button with no chrome at all: the page itself is the focused "control".
struct MangaBareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// One page image, fitted inside its frame.
struct MangaReaderPage: View {
    let model: MangaReaderModel
    let index: Int
    @Environment(\.theme) private var theme

    var body: some View {
        MangaRemoteImage(ref: model.pages.indices.contains(index) ? model.pages[index] : nil, contentMode: .fit,
                         onLoad: { model.setAspect(index, size: $0) }) { failed in
            VStack(spacing: 14) {
                if failed {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 54, weight: .light))
                    Text("Page \(index + 1) did not load").font(.harborCaption)
                } else {
                    ProgressView().scaleEffect(1.4)
                    Text("\(index + 1)").font(.harborCaption)
                }
            }
            .foregroundStyle(.white.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The long strip: every page at the strip width, stacked. Scrolling is driven by the model (`stripY`), not by focus.
private struct MangaStripPages: View {
    let model: MangaReaderModel
    let size: CGSize
    @State private var position = ScrollPosition(y: 0)

    var body: some View {
        let width = min(1100, size.width)
        ScrollView(.vertical) {
            // Not lazy on purpose: exact heights for every page keep `scrollTo(y:)` precise when resuming deep into a
            // chapter. Pages away from the reading position are empty frames, so only a handful of images exist.
            VStack(spacing: 0) {
                ForEach(0..<model.pageCount, id: \.self) { index in
                    Group {
                        if model.isNear(index) { MangaReaderPage(model: model, index: index) } else { Color.clear }
                    }
                    .frame(width: width, height: model.stripHeight(of: index))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .scrollDisabled(true)
        .task(id: model.pageCount) {
            // Wait one layout pass so the content has its full height before jumping to the resume point.
            try? await Task.sleep(for: .milliseconds(60))
            position.scrollTo(y: model.stripY)
        }
        .onChange(of: model.stripY) { _, y in
            if model.stripAnimated, !AppSettings.shared[.reduceMotion] {
                withAnimation(.easeInOut(duration: 0.32)) { position.scrollTo(y: y) }
            } else {
                position.scrollTo(y: y)
            }
        }
        .id(model.chapter?.id)
    }
}
