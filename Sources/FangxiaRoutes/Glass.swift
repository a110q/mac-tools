import AppKit
import FangxiaAppearance
import QuartzCore

/// 系统材质优先；旧系统及辅助功能设置都有可读的回退。
enum GlassTheme {
    static var reducedTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || increasedContrast || CommandLine.arguments.contains("--ui-qa-opaque")
    }
    static var classicMaterial: Bool { CommandLine.arguments.contains("--ui-qa-classic-material") }
    static var increasedContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    // 系统次要色在透明底面上偏淡；说明文字保留层级，同时接近主文字的可读性。
    static var supportingTextColor: NSColor {
        NSColor(name: nil) { appearance in
            var color = NSColor.labelColor
            appearance.performAsCurrentDrawingAppearance {
                color = (NSColor.labelColor.usingColorSpace(.deviceRGB) ?? .labelColor).withAlphaComponent(0.82)
            }
            return color
        }
    }
    static func style(_ button: NSButton, primary: Bool = false) {
        if #available(macOS 26.0, *), !classicMaterial, !reducedTransparency { button.bezelStyle = .glass }
        else { button.bezelStyle = .rounded }
        if primary {
            button.isBordered = false
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 104).isActive = true
        }
        (button as? MotionButton)?.primaryAction = primary
        Hover.attach(button, primary: primary)
    }
}

/// 轻微蓝青色只给玻璃提供层次，不放在文字上，也不持续移动。
final class WindowSurface: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let backdrop = NSVisualEffectView(frame: bounds)
        backdrop.material = .underWindowBackground; backdrop.blendingMode = .behindWindow; backdrop.state = .active
        backdrop.autoresizingMask = [.width, .height]; addSubview(backdrop)
        let wash = WindowWash(frame: bounds); wash.autoresizingMask = [.width, .height]; addSubview(wash)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motionChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }
    @objc private func motionChanged() {
        if Motion.reduced, let layer { Motion.stopSpatialEffects(in: layer) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class WindowWash: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }
    @objc private func accessibilityChanged() { needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if GlassTheme.reducedTransparency {
            NSColor.windowBackgroundColor.setFill(); bounds.fill(); return
        }
        let colors = LiquidPalette(dark: dark)
        NSGradient(colors: [colors.surface, colors.frostCenter])?.draw(in: bounds, angle: 135)
        NSGradient(colors: [LiquidPalette.accent.withAlphaComponent(dark ? 0.22 : 0.14), .clear])?.draw(in: bounds, angle: 25)
        let corner = NSRect(x: bounds.maxX - bounds.width * 0.55, y: 0, width: bounds.width * 0.55, height: bounds.height * 0.7)
        NSGradient(colors: [.systemTeal.withAlphaComponent(dark ? 0.10 : 0.07), .clear])?.draw(in: corner, relativeCenterPosition: NSPoint(x: 1, y: -1))
    }
}

/// 一个材质对应一层工作区域，内容始终在玻璃的 contentView 内。
final class GlassPlate: NSView {
    enum Kind { case content, footer, editor }
    let body = NSView()
    let kind: Kind
    let radius: CGFloat
    private var effect: NSView?
    init(kind: Kind, radius: CGFloat = 20) {
        self.kind = kind; self.radius = radius
        super.init(frame: .zero); wantsLayer = true
        rebuild()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(rebuild), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }
    @objc private func rebuild() {
        body.removeFromSuperview(); effect?.removeFromSuperview()
        let host: NSView
        if #available(macOS 26.0, *), !GlassTheme.reducedTransparency, !GlassTheme.classicMaterial, kind == .footer {
            let glass = NSGlassEffectView(); glass.style = .regular; glass.cornerRadius = radius
            glass.contentView = body
            host = glass
        } else if !GlassTheme.reducedTransparency {
            let frost = NSVisualEffectView(); frost.material = .contentBackground
            frost.blendingMode = .withinWindow; frost.state = .active
            frost.wantsLayer = true; frost.layer?.cornerRadius = radius; frost.layer?.masksToBounds = true
            frost.addSubview(body); host = frost
        } else {
            let opaque = NSView(); opaque.wantsLayer = true; opaque.addSubview(body); host = opaque
        }
        effect = host; host.translatesAutoresizingMaskIntoConstraints = false; body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor), host.trailingAnchor.constraint(equalTo: trailingAnchor), host.topAnchor.constraint(equalTo: topAnchor), host.bottomAnchor.constraint(equalTo: bottomAnchor),
            body.leadingAnchor.constraint(equalTo: host.leadingAnchor), body.trailingAnchor.constraint(equalTo: host.trailingAnchor), body.topAnchor.constraint(equalTo: host.topAnchor), body.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        needsDisplay = true
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = radius
            if GlassTheme.reducedTransparency {
                effect?.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
                effect?.layer?.cornerRadius = radius
            }
            // 主内容以较稳的底色承托IP和状态，玻璃只在导航/操作层显现。
            body.wantsLayer = true
            body.layer?.cornerRadius = radius
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let frost = LiquidPalette(dark: dark).frostCenter
            body.layer?.backgroundColor = kind == .footer ? NSColor.clear.cgColor : frost.withAlphaComponent(GlassTheme.reducedTransparency ? 1 : 0.70).cgColor
            layer?.borderColor = GlassTheme.increasedContrast ? NSColor.labelColor.cgColor : NSColor.white.withAlphaComponent(dark ? 0.18 : 0.72).cgColor
            layer?.borderWidth = 1
        }
    }
}
