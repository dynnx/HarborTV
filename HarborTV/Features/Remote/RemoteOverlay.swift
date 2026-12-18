import SwiftUI
import UIKit

/// What the iPhone remote and other Harbors show over everything else on the TV, the player included: the pairing code, the title being
/// opened and short notices. It lives in a window of its own that never takes focus.
@Observable
@MainActor
final class RemoteOverlay {
    static let shared = RemoteOverlay()

    struct Pairing: Equatable { var code: String; var device: String }
    struct Opening: Equatable { var title: String; var poster: URL? }

    private(set) var pairing: Pairing?
    private(set) var opening: Opening?
    private(set) var notice: String?

    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    private init() {}

    func showPairing(code: String, device: String) { pairing = Pairing(code: code, device: device); refresh() }
    func hidePairing() { pairing = nil; refresh() }
    func showOpening(title: String, poster: URL?) { opening = Opening(title: title, poster: poster); refresh() }
    func hideOpening() { opening = nil; refresh() }

    func show(notice text: String) {
        notice = text
        refresh()
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.notice = nil
            self.refresh()
        }
    }

    private func refresh() {
        hideTask?.cancel()
        if pairing != nil || opening != nil || notice != nil {
            guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let created = RemoteOverlayWindow(windowScene: scene)
            created.windowLevel = .alert + 1
            created.isUserInteractionEnabled = false
            created.backgroundColor = .clear
            let host = UIHostingController(rootView: RemoteOverlayView().environment(\.theme, HarborTheme.preset(AppSettings.shared[.themeID])))
            host.view.backgroundColor = .clear
            created.rootViewController = host
            created.isHidden = false
            window = created
        } else if window != nil {
            // Let the fade finish before the window goes.
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.window?.isHidden = true
                self.window = nil
            }
        }
    }
}

private final class RemoteOverlayWindow: UIWindow {
    override var canBecomeKey: Bool { false }
}

private struct RemoteOverlayView: View {
    @State private var model = RemoteOverlay.shared
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            if let pairing = model.pairing, Studio.on {
                VStack(spacing: 14) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 36)).foregroundStyle(theme.ink)
                        .frame(width: 96, height: 96).background(theme.raised, in: Circle()).padding(.bottom, 10)
                    Text("Pair \(pairing.device)").font(.studioTitle(40)).foregroundStyle(theme.ink).lineLimit(1)
                    Text("Enter this code in Harbor on that device").font(.studio(Studio.bodySize)).foregroundStyle(theme.inkMuted)
                    HStack(spacing: 18) {
                        ForEach(Array(pairing.code.enumerated()), id: \.offset) { _, digit in
                            Text(String(digit)).font(.studio(80, .semibold)).monospacedDigit()
                                .foregroundStyle(theme.ink)
                                .frame(width: 112, height: 136)
                                .background(theme.raised, in: RoundedRectangle(cornerRadius: Studio.groupRadius, style: .continuous))
                        }
                    }
                    .padding(.vertical, 22)
                    Text("Not you? Ignore this and it goes away in two minutes.").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                }
                .padding(.horizontal, 80).padding(.vertical, 56)
                .frame(maxWidth: 1000)
                .studioPanel()
                .transition(.scale(scale: 0.98).combined(with: .opacity))
            } else if let pairing = model.pairing {
                VStack(spacing: 22) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 54)).foregroundStyle(theme.accent)
                    Text("Pair \(pairing.device)").font(.harborTitle).foregroundStyle(theme.ink).lineLimit(1)
                    Text("Enter this code in Harbor on that device").font(.harborBody).foregroundStyle(theme.inkMuted)
                    HStack(spacing: 22) {
                        ForEach(Array(pairing.code.enumerated()), id: \.offset) { _, digit in
                            Text(String(digit)).font(.system(size: 92, weight: .bold, design: .rounded)).monospacedDigit()
                                .foregroundStyle(theme.ink)
                                .frame(width: 112, height: 140)
                                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }
                    }
                    .padding(.top, 10)
                    Text("Not you? Ignore this and it goes away in two minutes.").font(.harborCaption).foregroundStyle(theme.inkSubtle)
                }
                .padding(.horizontal, 80).padding(.vertical, 56)
                .frame(maxWidth: 1000)
                .background(Color.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 40, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 40, style: .continuous).strokeBorder(.white.opacity(0.12)))
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
            VStack(spacing: 20) {
                if let opening = model.opening, Studio.on {
                    HStack(spacing: 24) {
                        if let poster = opening.poster {
                            RemoteImage(url: poster, maxPixel: 240) { theme.raised }
                                .frame(width: 72, height: 108).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(opening.title).font(.studio(Studio.bodySize, .semibold)).foregroundStyle(theme.ink).lineLimit(1)
                            Text("Finding a source…").font(.studio(Studio.metaSize)).foregroundStyle(theme.inkMuted)
                        }
                        ProgressView().padding(.leading, 12)
                    }
                    .padding(.leading, opening.poster == nil ? 32 : 18).padding(.trailing, 36).padding(.vertical, 18)
                    .studioPanel(radius: Studio.groupRadius)
                    .transition(.offset(y: -20).combined(with: .opacity))
                } else if let opening = model.opening {
                    HStack(spacing: 26) {
                        if let poster = opening.poster {
                            RemoteImage(url: poster, maxPixel: 240) { Color.white.opacity(0.08) }
                                .frame(width: 72, height: 108).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(opening.title).font(.harborLabel).foregroundStyle(.white).lineLimit(1)
                            Text("Finding a source…").font(.harborCaption).foregroundStyle(.white.opacity(0.65))
                        }
                        ProgressView()
                    }
                    .padding(.horizontal, 32).padding(.vertical, 20)
                    .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let notice = model.notice, Studio.on {
                    Text(notice).font(.studio(Studio.labelSize, .medium)).foregroundStyle(theme.ink).multilineTextAlignment(.center)
                        .padding(.horizontal, 34).padding(.vertical, 20)
                        .studioPanel(radius: 34)
                        .transition(.offset(y: -20).combined(with: .opacity))
                } else if let notice = model.notice {
                    Text(notice).font(.harborLabel).foregroundStyle(.white).multilineTextAlignment(.center)
                        .padding(.horizontal, 34).padding(.vertical, 18)
                        .background(.black.opacity(0.88), in: Capsule())
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(maxWidth: 1100, maxHeight: .infinity, alignment: .top)
            .padding(.top, 60)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.player(0.28), value: model.pairing)
        .animation(.player(0.28), value: model.opening)
        .animation(.player(0.28), value: model.notice)
    }
}
