import SwiftUI

/// Subling's line over the picture: the words, their readings and meanings, and the translation. Display only; the
/// player's surface keeps the remote and `PlayerControls` moves the highlight.
struct SublingLayer: View {
    let controls: PlayerControls

    private var subling: SublingPlayback { controls.subling }
    private var session: PlayerSession { controls.session }

    /// Clear of the controls while they are up, and of the word card beside it.
    private var bottom: CGFloat {
        switch controls.mode {
        case .transport, .menu: return 300
        case .words: return 110
        default: return 64
        }
    }

    /// How much of the right side a panel or the word card covers.
    private var covered: CGFloat {
        switch controls.mode {
        case .wordCard: return SublingCardView.width
        case .panel(.episodes): return 820
        case .panel: return 700
        default: return 0
        }
    }

    var body: some View {
        let size = 50 * min(1.6, max(0.7, session.subtitleStyle.fontSize / 32))
        VStack(spacing: 14) {
            if let line = subling.line {
                SublingLineView(subling: subling, line: line, size: size)
                    // Still being said: its words may change.
                    .opacity(subling.made.isOn && subling.made.shown?.draft == true ? 0.72 : 1)
                if let translation = subling.translation, !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: size * 0.62, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
            } else if controls.mode == .transport, let problem = subling.problem {
                Label(problem, systemImage: "character.book.closed").font(.harborLabel).foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(.horizontal, 34).padding(.vertical, 20)
        .background {
            if subling.line != nil || (controls.mode == .transport && subling.problem != nil) {
                RoundedRectangle(cornerRadius: Studio.on ? Studio.cardRadius : 22, style: .continuous).fill(.black.opacity(0.74))
            }
        }
        .frame(maxWidth: min(1560, 1920 - covered - 120))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.trailing, covered)
        .padding(.bottom, bottom)
        .overlay(alignment: .bottom) {
            if controls.mode == .words {
                let hint = Text("Left and Right: next word    ·    Click: meaning    ·    Up: hear it    ·    Down: keep watching")
                if Studio.on {
                    hint.font(.studio(Studio.metaSize, .medium)).foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 24).padding(.vertical, 9)
                        .background(Studio.onArt, in: Capsule())
                        .padding(.bottom, 44)
                } else {
                    hint.font(.harborCaption).foregroundStyle(.white.opacity(0.8))
                        .shadow(color: .black, radius: 6)
                        .padding(.bottom, 50)
                }
            }
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.2), value: controls.mode)
        .onChange(of: subling.inputs, initial: true) { subling.refresh() }
        .onChange(of: session.state.subtitleText) { subling.textChanged() }
        .onChange(of: subling.made.shown) { subling.textChanged() }
        .onChange(of: session.state.secondarySubtitleText) { subling.secondaryTextChanged() }
        .onChange(of: session.state.paused) { _, paused in
            // Started again from the card, the iPhone or the system: the viewer is done reading.
            if !paused { controls.leaveWords(resume: false) }
        }
        .onChange(of: AppSettings.shared[.sublingMeanings]) { subling.describeWords() }
        .onChange(of: AppSettings.shared[.sublingReadings]) { subling.describeWords() }
        .onDisappear { subling.suspend() }
        #if DEBUG
        .task {
            // `HARBOR_PANEL=<seconds>`: opens Subling's panel after that long, without a remote.
            guard let wait = ProcessInfo.processInfo.environment["HARBOR_PANEL"].flatMap(Double.init) else { return }
            try? await Task.sleep(for: .seconds(wait))
            controls.open(.subling)
        }
        .task {
            // `HARBOR_SEEK=<seconds>:<position>,…`: jumps there after that long, one after the other.
            for step in (ProcessInfo.processInfo.environment["HARBOR_SEEK"] ?? "").split(separator: ",") {
                let parts = step.split(separator: ":").compactMap { Double($0) }
                guard parts.count == 2, (try? await Task.sleep(for: .seconds(parts[0]))) != nil else { return }
                print("[Made] seek to \(parts[1])")
                session.seek(to: parts[1])
            }
        }
        #endif
    }
}

private struct SublingLineView: View {
    let subling: SublingPlayback
    let line: SublingPlayback.Line
    let size: CGFloat

    var body: some View {
        let underlines = AppSettings.shared[.sublingUnderlines]
        let anyReading = line.words.contains { subling.shownReading($0) != nil }
        let anyMeaning = line.words.contains { subling.shownMeaning($0) != nil }
        SublingFlow(lineSpacing: size * 0.18) {
            ForEach(line.words) { word in
                let focused = subling.focus == word.id
                VStack(spacing: 2) {
                    if anyReading {
                        Text(subling.shownReading(word) ?? " ").font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                    }
                    HStack(spacing: 0) {
                        if !word.before.isEmpty { Text(word.before) }
                        Text(word.text)
                            .foregroundStyle(focused ? Color.black : .white)
                            .padding(.horizontal, 5)
                            .background(focused ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(alignment: .bottom) {
                                if underlines, !focused, let color = underline(word) {
                                    Capsule().fill(color).frame(height: 4).padding(.horizontal, 5).offset(y: 3)
                                }
                            }
                        if !word.after.isEmpty { Text(word.after) }
                    }
                    .font(.system(size: size, weight: .semibold))
                    if anyMeaning {
                        Text(subling.shownMeaning(word) ?? " ").font(.system(size: size * 0.4, weight: .medium))
                            .foregroundStyle(Studio.on ? .white.opacity(0.72) : Color(red: 1, green: 0.84, blue: 0.5)).lineLimit(1).padding(.top, 4)
                    }
                }
                .foregroundStyle(.white)
                .fixedSize()
                .overlay(alignment: .top) {
                    if focused, let peek = subling.peek, !peek.isEmpty, subling.card == nil {
                        Text(peek)
                            .font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .background(Color.white, in: Capsule())
                            .fixedSize()
                            .offset(y: -(size * 0.72 + 40))
                    }
                }
                .zIndex(focused ? 1 : 0)
                .layoutValue(key: SublingFlow.StartsLine.self, value: word.startsLine)
                .layoutValue(key: SublingFlow.Gap.self, value: word.spaced ? size * 0.16 : 0)
            }
        }
        .environment(\.layoutDirection, SublingLanguage.rightToLeft.contains(line.lang) ? .rightToLeft : .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }

    /// Subling's own colours: blue for new words, amber for the ones being learned.
    private func underline(_ word: SublingPlayback.Word) -> Color? {
        guard word.isWord else { return nil }
        switch SublingStatus(rawValue: word.status) {
        case .new: return Color(red: 0x4e / 255, green: 0xa1 / 255, blue: 1)
        case .learning: return Color(red: 1, green: 0xb0 / 255, blue: 0x2e / 255)
        default: return nil
        }
    }
}

/// Lays words out in centred rows, wrapping where the width runs out or the subtitle has a line break.
private struct SublingFlow: Layout {
    struct StartsLine: LayoutValueKey { static let defaultValue = false }
    struct Gap: LayoutValueKey { static let defaultValue: CGFloat = 0 }
    let lineSpacing: CGFloat

    private struct Row { var range: Range<Int>; var width: CGFloat; var height: CGFloat }

    private func rows(_ sizes: [CGSize], _ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var start = 0
        var x: CGFloat = 0
        var gap: CGFloat = 0
        var height: CGFloat = 0
        for index in sizes.indices {
            if index > start, subviews[index][StartsLine.self] || x + gap + sizes[index].width > width {
                rows.append(Row(range: start..<index, width: x, height: height))
                start = index; x = 0; gap = 0; height = 0
            }
            x += gap + sizes[index].width
            height = max(height, sizes[index].height)
            gap = subviews[index][Gap.self]
        }
        if start < sizes.count { rows.append(Row(range: start..<sizes.count, width: x, height: height)) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = rows(sizes, subviews, width: proposal.width ?? .infinity)
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        // A hair of slack: the width asked for above comes back rounded.
        for row in rows(sizes, subviews, width: bounds.width + 1) {
            var x = bounds.midX - row.width / 2
            for index in row.range {
                subviews[index].place(at: CGPoint(x: x, y: y + row.height - sizes[index].height), proposal: .unspecified)
                x += sizes[index].width + subviews[index][Gap.self]
            }
            y += row.height + lineSpacing
        }
    }
}
