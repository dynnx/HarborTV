import SwiftUI

/// What the room is doing, drawn over the video: who paused or jumped, how many are watching, what
/// the shared timeline is waiting for, and the newest chat line. Display only: it never takes focus.
///
///     PlayerView(request: request).overlay { TogetherPlayerOverlay() }
///
/// It is empty outside a room. While it is on screen the store stops mirroring activity into the
/// player's own notice line.
struct TogetherPlayerOverlay: View {
    @State private var store = TogetherStore.shared

    /// The line that stays up while it is true (as opposed to activity, which passes).
    private var standing: (text: String, symbol: String)? {
        guard store.isInRoom else { return nil }
        switch store.connection {
        case .connecting: return ("Reconnecting to the room…", "wifi.exclamationmark")
        case .error: return ("Lost the room", "wifi.slash")
        case .disconnected: return nil
        case .joined: break
        }
        guard store.isSyncingPlayer, let notice = store.syncNotice else { return nil }
        return (notice.text, "clock")
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 14) {
            if store.isInRoom {
                if let activity = store.activity {
                    pill(activity, symbol: "person.2.fill", count: store.participants.count)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else if let standing {
                    pill(standing.text, symbol: standing.symbol, count: store.participants.count)
                        .transition(.opacity)
                }
                if store.chatInPlayer, let message = store.latestMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(message.name).fontWeight(Studio.on ? .semibold : .bold)
                            .foregroundStyle(store.color(ofSender: message.from, name: message.name))
                        Text(message.text).foregroundStyle(.white).lineLimit(3)
                    }
                    .font(.harborLabel)
                    .padding(.horizontal, 26).padding(.vertical, 16)
                    .background(Studio.on ? Studio.onArt : .black.opacity(0.7), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .frame(maxWidth: 820, alignment: .trailing)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if !store.reactions.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(store.reactions) { reaction in
                            Text(reaction.emoji).font(.system(size: 46))
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Studio.on ? Studio.onArt : .black.opacity(0.55), in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, Metrics.gutter)
        .padding(.top, 70)
        .allowsHitTesting(false)
        .animation(curve, value: store.activity)
        .animation(curve, value: store.latestMessage)
        .animation(curve, value: store.reactions)
        .animation(curve, value: store.syncNotice)
        .animation(curve, value: store.connection)
        .onAppear { store.overlayAppeared() }
        .onDisappear { store.overlayDisappeared() }
    }

    private var curve: Animation? { Studio.on ? .studio() : .easeOut(duration: 0.22) }

    private func pill(_ text: String, symbol: String, count: Int) -> some View {
        HStack(spacing: 16) {
            Text(text).foregroundStyle(.white).lineLimit(1)
            if count > 0 {
                HStack(spacing: 8) {
                    Image(systemName: symbol)
                    Text("\(count)").monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.7))
            }
        }
        .font(.harborLabel)
        .padding(.horizontal, 30).padding(.vertical, 16)
        .background(Studio.on ? Studio.onArt : .black.opacity(0.7), in: Capsule())
    }
}
