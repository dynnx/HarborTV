import SwiftUI
import UIKit

/// Snow over the rooms. It takes no focus and stands still for nobody: with Reduce Motion
/// on it isn't drawn at all.
struct FestiveOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if !systemReduceMotion, !AppSettings.shared[.reduceMotion], phase == .active {
            ZStack {
                if Festive.snowOn { Snowfall() }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Three depths of flakes from a particle emitter. The system's render process draws them, so the app does no work for
/// a frame and an old Apple TV keeps scrolling smoothly.
private struct Snowfall: UIViewRepresentable {
    func makeUIView(context: Context) -> SnowView { SnowView() }
    func updateUIView(_ view: SnowView, context: Context) {}

    final class SnowView: UIView {
        override class var layerClass: AnyClass { CAEmitterLayer.self }
        private var emitter: CAEmitterLayer { layer as! CAEmitterLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            let flake = Self.flake()
            func depth(rate: Float, speed: CGFloat, size: CGFloat, alpha: CGFloat) -> CAEmitterCell {
                let cell = CAEmitterCell()
                cell.contents = flake
                cell.birthRate = rate
                cell.lifetime = Float(1300 / speed)
                cell.velocity = speed
                cell.velocityRange = speed * 0.3
                cell.emissionLongitude = .pi
                cell.emissionRange = .pi / 10
                cell.xAcceleration = speed * 0.015
                cell.scale = size / 24
                cell.scaleRange = size / 70
                cell.color = UIColor(white: 1, alpha: alpha).cgColor
                return cell
            }
            emitter.emitterShape = .line
            emitter.emitterCells = [depth(rate: 2.4, speed: 42, size: 4, alpha: 0.40), depth(rate: 1.8, speed: 62, size: 6, alpha: 0.55),
                                    depth(rate: 1.1, speed: 88, size: 9, alpha: 0.70)]
            // As if it had been snowing for a while: a full sky from the first frame.
            emitter.beginTime = CACurrentMediaTime() - 30
        }
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            emitter.emitterPosition = CGPoint(x: bounds.midX, y: -20)
            emitter.emitterSize = CGSize(width: bounds.width + 200, height: 1)
        }

        private static func flake() -> CGImage? {
            UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
                let colors = [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0.9).cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray
                guard let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 0.55, 1]) else { return }
                let middle = CGPoint(x: 12, y: 12)
                context.cgContext.drawRadialGradient(gradient, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 12, options: [])
            }.cgImage
        }
    }
}
