import SwiftUI
import Observation
import CoreImage.CIFilterBuiltins

/// Tracks the title under focus so a room can show its backdrop and facts above the rows (the ten-foot "ambient" header).
/// Cards report focus through `onFocus`; the change is debounced so fast scrolling does not thrash artwork.
@Observable
final class FocusedTitle {
    private(set) var item: MediaItem?
    @ObservationIgnored private var pending: Task<Void, Never>?

    func set(_ item: MediaItem) {
        guard item.id != self.item?.id else { return }
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.35)) { self?.item = item } }
        }
    }

    func setImmediately(_ item: MediaItem?) {
        pending?.cancel()
        self.item = item
    }
}

/// A full-bleed backdrop that fades into the canvas at the left and bottom, for the top of a room or a detail page.
struct HeroBackdrop: View {
    let url: URL?
    var height: CGFloat = Metrics.heroHeight
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioHeroArt(url: url, height: height)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        ZStack {
            RemoteImage(url: url, maxPixel: 1920) { theme.canvas }
                .id(url)
                .transition(.opacity)
            LinearGradient(stops: [
                .init(color: theme.canvas, location: 0),
                .init(color: theme.canvas.opacity(0.82), location: 0.3),
                .init(color: theme.canvas.opacity(0.0), location: 0.75),
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [
                .init(color: .clear, location: 0.45),
                .init(color: theme.canvas.opacity(0.7), location: 0.8),
                .init(color: theme.canvas, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        // Over a theme's picture the fade has to end in nothing, or the canvas would stop in a hard line.
        .modifier(FadeIntoPicture(active: theme.artID != nil))
        .padding(.horizontal, -Metrics.roomInset)
        .animation(.easeInOut(duration: 0.4), value: url)
    }
}

private struct FadeIntoPicture: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active {
            content.mask(LinearGradient(stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        } else {
            content
        }
    }
}

/// Logo (or title), facts line and synopsis for a title. Sits over a `HeroBackdrop`.
struct HeroInfo: View {
    let item: MediaItem
    var eyebrow: String? = nil
    var overviewLines = 3
    var maxWidth: CGFloat = 820
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioHeroText(item: item, eyebrow: eyebrow, overviewLines: overviewLines, maxWidth: maxWidth)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let eyebrow {
                Text(eyebrow.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
            }
            if let logo = item.logo {
                RemoteImage(url: logo, maxPixel: 900, contentMode: .fit) {
                    Text(item.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                }
                .frame(maxWidth: 560, maxHeight: 170, alignment: .bottomLeading)
            } else {
                Text(item.title).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
            }
            FactsLine(item: item)
            if let overview = item.overview, !overview.isEmpty, overviewLines > 0 {
                Text(overview).font(.harborBody).foregroundStyle(theme.inkMuted).lineLimit(overviewLines).lineSpacing(4)
            }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
    }
}

/// "★ 8.4 · 2024 · 2h 12m · PG-13 · Drama, Thriller"
struct FactsLine: View {
    let item: MediaItem
    var extra: [String] = []
    @Environment(\.theme) private var theme

    private var facts: [String] {
        var parts: [String] = []
        if let year = item.yearText { parts.append(year) }
        if let minutes = item.runtimeMinutes, minutes > 0 { parts.append(Self.runtime(minutes)) }
        if let cert = item.certification, !cert.isEmpty { parts.append(cert) }
        if !item.genres.isEmpty { parts.append(item.genres.prefix(3).joined(separator: ", ")) }
        return parts + extra
    }

    var body: some View {
        HStack(spacing: 14) {
            if let rating = item.rating, rating > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").foregroundStyle(Studio.on ? theme.ink : Color(red: 0.96, green: 0.77, blue: 0.19))
                    Text(String(format: "%.1f", rating)).foregroundStyle(theme.ink)
                }
            }
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 || (item.rating ?? 0) > 0 { Circle().fill(theme.inkSubtle).frame(width: 5, height: 5) }
                Text(fact).foregroundStyle(theme.inkMuted)
            }
        }
        .font(.harborLabel)
        .lineLimit(1)
    }

    static func runtime(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// The header of a browse room: the focused title's backdrop and facts. Rows below report focus into `focused`.
struct AmbientHeader: View {
    let focused: FocusedTitle
    var fallback: MediaItem? = nil
    var eyebrow: String? = nil
    var height: CGFloat = 520

    var body: some View {
        let item = focused.item ?? fallback
        ZStack(alignment: .bottomLeading) {
            HeroBackdrop(url: item?.backdrop ?? item?.poster, height: height)
            if let item {
                HeroInfo(item: item, eyebrow: eyebrow, overviewLines: 3)
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.bottom, 36)
                    .id(item.id)
                    .transition(.opacity)
            }
        }
        .frame(height: height)
    }
}

// MARK: - States

/// Centered icon + message for empty, error and sign-in-needed states, with an optional action.
struct StatusView: View {
    let symbol: String
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        if Studio.on {
            StudioEmpty(symbol: symbol, title: title, message: message, actionTitle: actionTitle, action: action)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        VStack(spacing: 20) {
            Image(systemName: symbol).font(.system(size: 72, weight: .light)).foregroundStyle(theme.inkSubtle)
            Text(title).font(.harborRowTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center)
            if let message {
                Text(message).font(.harborBody).foregroundStyle(theme.inkMuted).multilineTextAlignment(.center).frame(maxWidth: 900)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(HarborButtonStyle(.primary)).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(60)
    }
}

/// A centered spinner with an optional caption.
struct LoadingView: View {
    var caption: String? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 22) {
            ProgressView().scaleEffect(1.6)
            if let caption { Text(caption).font(.harborLabel).foregroundStyle(theme.inkMuted) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(60)
    }
}

/// The state of something fetched.
enum Loadable<Value> {
    case idle, loading, loaded(Value), failed(String)

    var value: Value? { if case .loaded(let v) = self { return v } else { return nil } }
    var isLoading: Bool { if case .loading = self { return true } else { return false } }
    var error: String? { if case .failed(let e) = self { return e } else { return nil } }
}

/// A small labelled fact ("Director  Denis Villeneuve").
struct LabeledFact: View {
    let label: String
    let value: String
    @Environment(\.theme) private var theme
    var body: some View {
        if Studio.on {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                Text(value).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink).lineLimit(2)
            }
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased()).font(.harborTiny).tracking(1.5).foregroundStyle(theme.inkSubtle)
            Text(value).font(.harborLabel).foregroundStyle(theme.ink).lineLimit(2)
        }
    }
}

/// A QR code, for links the viewer opens on a phone (device sign-in, addon configuration pages).
struct QRCodeView: View {
    let string: String
    var size: CGFloat = 320

    var body: some View {
        Group {
            if let image = Self.make(string) {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
            } else {
                Color.white
            }
        }
        .frame(width: size, height: size)
        .padding(18)
        .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    static func make(_ string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// A page title block used at the top of rooms without a hero.
struct RoomTitle: View {
    let title: String
    var subtitle: String? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        if Studio.on {
            StudioPageHeader(title: title, subtitle: subtitle)
        } else {
            classic
        }
    }

    @ViewBuilder
    private var classic: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.harborTitle).foregroundStyle(theme.ink)
            if let subtitle { Text(subtitle).font(.harborBody).foregroundStyle(theme.inkMuted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.gutter)
    }
}
