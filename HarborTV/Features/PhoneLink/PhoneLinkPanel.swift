import SwiftUI

/// The card that gets a phone connected: QR code, the plain address, the pairing code and what is happening right now.
/// It keeps the phone link server running while it is on screen.
///
///     PhoneLinkPanel(title: "Install addons from your phone", message: "Scan the code with your phone's camera.")
struct PhoneLinkPanel: View {
    var title: String = "Set up from your phone"
    var message: String = "Scan this with your phone's camera. Your phone must be on the same Wi-Fi as this Apple TV."
    @Environment(\.theme) private var theme
    private var server: PhoneLinkServer { .shared }

    var body: some View {
        HStack(alignment: .center, spacing: 56) {
            code
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.harborRowTitle).foregroundStyle(theme.ink)
                    Text(message).font(.harborBody).foregroundStyle(theme.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let url = server.url {
                    Text(url)
                        .font(.system(size: 21, weight: .medium, design: .monospaced))
                        .foregroundStyle(theme.inkMuted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(theme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    pairing
                }
                PhoneLinkStatusLine()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(44)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(theme.edgeSoft, lineWidth: 1))
        .onAppear { server.retain() }
        .onDisappear { server.release() }
    }

    @ViewBuilder private var code: some View {
        if let url = server.url {
            QRCodeView(string: url, size: 300)
                .accessibilityLabel("QR code that opens Harbor's phone page")
        } else {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.elevated)
                .frame(width: 336, height: 336)
                .overlay {
                    if case .failed = server.phase {
                        Image(systemName: "wifi.exclamationmark").font(.system(size: 64, weight: .light)).foregroundStyle(theme.inkSubtle)
                    } else {
                        ProgressView()
                    }
                }
        }
    }

    private var pairing: some View {
        HStack(spacing: 20) {
            Text("Code").font(.harborLabel).foregroundStyle(theme.inkMuted)
            HStack(spacing: 10) {
                ForEach(Array(server.pairingCode.enumerated()), id: \.offset) { _, digit in
                    Text(String(digit))
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(theme.ink)
                        .frame(width: 58, height: 72)
                        .background(theme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .contentTransition(.numericText())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pairing code \(server.pairingCode.map(String.init).joined(separator: " "))")
    }
}

/// The live line under the QR code: waiting, connected, or the result of the last thing the phone did.
struct PhoneLinkStatusLine: View {
    @Environment(\.theme) private var theme
    private var server: PhoneLinkServer { .shared }

    private var tint: Color {
        switch server.phase {
        case .failed: return theme.danger
        case .listening:
            if server.phoneConnected, let result = server.lastResult { return result.ok ? theme.accent : theme.danger }
            return server.phoneConnected ? theme.accent : theme.inkSubtle
        default: return theme.inkSubtle
        }
    }

    private var symbol: String {
        switch server.phase {
        case .failed: return "exclamationmark.triangle.fill"
        case .listening:
            if server.phoneConnected, let result = server.lastResult { return result.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill" }
            return server.phoneConnected ? "iphone" : "dot.radiowaves.left.and.right"
        default: return "circle.dotted"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.statusText).foregroundStyle(theme.ink).lineLimit(3)
                if let prompt = server.pendingText?.prompt {
                    Text("Waiting for: \(prompt)").font(.harborCaption).foregroundStyle(theme.inkMuted).lineLimit(1)
                }
            }
        }
        .font(.harborLabel)
        .animation(.easeOut(duration: 0.2), value: server.statusText)
    }
}
