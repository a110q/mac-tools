import AppKit
import ImageIO
import SwiftUI

struct LauncherBackdrop: View {
    @ObservedObject var appearance: LauncherAppearance
    let visible: Bool
    @Environment(\.appearsActive) private var active
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    private static let night = artwork("LauncherAurora")
    private static let day = artwork("LauncherAuroraLight")

    private static func artwork(_ name: String) -> CGImage? {
        var url = Bundle.main.url(forResource: name, withExtension: "jpg")
        #if DEBUG
        if url == nil { url = URL(fileURLWithPath: "Resources/\(name).jpg") }
        #endif
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    var body: some View {
        ZStack {
            if scheme == .dark { Color(white: 0.065) } else { Color(nsColor: .windowBackgroundColor) }
            if !opaque && contrast == .standard {
                switch appearance.theme {
                case .glass:
                    DesktopMaterial()
                    GlassWash().opacity(0.62)
                case .night: Color(white: scheme == .dark ? 0.055 : 0.975)
                case .aurora:
                    if let image = scheme == .dark ? Self.night : Self.day {
                        if visible && !still {
                            AuroraDrift(image: image, running: active).id(scheme)
                        } else { photo(image) }
                        if scheme == .dark { Color.black.opacity(0.12) }
                    }
                case .wallpaper:
                    if let image = appearance.image {
                        photo(image)
                        if scheme == .dark { Color.black.opacity(0.59) } else { Color.white.opacity(0.75) }
                    }
                }
            }
        }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }

    private func photo(_ image: CGImage) -> some View {
        GeometryReader { geo in
            Image(decorative: image, scale: 2).resizable().scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

private struct DesktopMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .underWindowBackground
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// Move one pre-rendered image in the compositor, independent of the SwiftUI grid.
struct AuroraDrift: NSViewRepresentable {
    let image: CGImage
    let running: Bool
    func makeNSView(context: Context) -> Surface { Surface(image: image) }
    func updateNSView(_ view: Surface, context: Context) { view.setRunning(running) }
    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.artwork.removeAnimation(forKey: "aurora")
    }

    final class Surface: NSView {
        let artwork = CALayer()

        init(image: CGImage) {
            super.init(frame: .zero)
            wantsLayer = true
            artwork.contents = image
            artwork.contentsGravity = .resizeAspectFill
            artwork.masksToBounds = true
            layer?.addSublayer(artwork)
            let drift = CABasicAnimation(keyPath: "transform")
            drift.fromValue = CATransform3DIdentity
            drift.toValue = CATransform3DScale(CATransform3DMakeTranslation(-18, 14, 0), 1.11, 1.11, 1)
            drift.duration = 14
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 24, preferred: 15)
            artwork.add(drift, forKey: "aurora")
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            artwork.frame = bounds
            CATransaction.commit()
        }

        func setRunning(_ running: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
            guard running != (artwork.speed != 0) else { return }
            let local = artwork.convertTime(now, from: nil)
            if running {
                artwork.speed = 1
                artwork.timeOffset = 0
                artwork.beginTime = 0
                artwork.beginTime = artwork.convertTime(now, from: nil) - local
            } else {
                artwork.speed = 0
                artwork.timeOffset = local
            }
        }
    }
}

struct LauncherGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var frosted = true

    func body(content: Content) -> some View {
        content.background { GlassSurface(shape: shape, frosted: frosted) }
    }
}
