import AppKit
import FangxiaAppearance

/// Draw the materials in one plane, beneath the original AppKit controls. A material
/// can change or disappear without replacing an editor, a tab or a drag destination.
final class ExplorerGlassCanvas: NSView {
    enum Finish { case liquid, frosted, solid }

    static var systemFinish: Finish {
        let workspace = NSWorkspace.shared
        if workspace.accessibilityDisplayShouldReduceTransparency || workspace.accessibilityDisplayShouldIncreaseContrast { return .solid }
        if #available(macOS 26, *) { return .liquid }
        return .frosted
    }

    private final class Surface {
        let targets: () -> [NSView]
        let inset: NSSize
        let radius: CGFloat
        let material: NSVisualEffectView.Material
        var plate = NSView()
        weak var materialView: NSView?

        init(_ targets: @escaping () -> [NSView], inset: NSSize, radius: CGFloat, material: NSVisualEffectView.Material) {
            self.targets = targets
            self.inset = inset
            self.radius = radius
            self.material = material
        }
    }

    private final class DecorationPlane: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func accessibilityChildren() -> [Any]? { [] }
    }

    private final class ToolbarWash: NSView {
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let palette = LiquidPalette(dark: dark)
            NSGradient(colors: [palette.frostCenter.withAlphaComponent(0.76),
                                palette.frostEdge.withAlphaComponent(0.65),
                                LiquidPalette.accent.withAlphaComponent(dark ? 0.17 : 0.11)])?
                .draw(in: bounds, angle: -18)
        }
    }

    final class SolidPlate: NSView {
        let radius: CGFloat
        init(radius: CGFloat) {
            self.radius = radius
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
        override func draw(_ dirtyRect: NSRect) {
            let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            NSColor.windowBackgroundColor.setFill()
            shape.fill()
            if radius > 0 { NSColor.separatorColor.setStroke(); shape.stroke() }
        }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }
    }

    private let backdrop = NSVisualEffectView()
    private let plane = DecorationPlane()
    private let surfacesView = NSView()
    private var surfaces: [Surface] = []
    private weak var tabSurface: Surface?
    private(set) var finish = ExplorerGlassCanvas.systemFinish

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        plane.frame = bounds
        plane.autoresizingMask = [.width, .height]
        addSubview(plane)
        backdrop.material = .headerView
        backdrop.blendingMode = .behindWindow
        backdrop.state = .followsWindowActiveState
        backdrop.frame = plane.bounds
        backdrop.autoresizingMask = [.width, .height]
        backdrop.isHidden = finish == .solid
        plane.addSubview(backdrop)
        let wash = ToolbarWash(frame: backdrop.bounds)
        wash.autoresizingMask = [.width, .height]
        backdrop.addSubview(wash)
        surfacesView.frame = plane.bounds
        surfacesView.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            let container = NSGlassEffectContainerView(frame: plane.bounds)
            container.autoresizingMask = [.width, .height]
            container.spacing = 2
            container.contentView = surfacesView
            plane.addSubview(container)
        } else {
            plane.addSubview(surfacesView)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    func addSurface(radius: CGFloat, insetX: CGFloat = 0, insetY: CGFloat = 0, followsTab: Bool = false,
                    material: NSVisualEffectView.Material = .headerView, targets: @escaping () -> [NSView]) {
        let surface = Surface(targets, inset: NSSize(width: insetX, height: insetY), radius: radius, material: material)
        surfaces.append(surface)
        if followsTab { tabSurface = surface }
        install(surface)
    }

    func moveTabPlate(from old: NSRect, to new: NSRect) {
        guard let plate = tabSurface?.plate, !plate.isHidden else { return }
        ExplorerMotion.glide(plate, from: old, to: new)
    }

    @objc private func displayOptionsChanged() {
        applyFinish(Self.systemFinish)
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            for surface in surfaces {
                (surface.materialView as? NSGlassEffectView)?.effectIsInteractive = shouldRespondToPresses(surface)
            }
        }
        #endif
    }

    private func shouldRespondToPresses(_ surface: Surface) -> Bool {
        surface.material != .sidebar && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func applyFinish(_ next: Finish) {
        guard next != finish else { return }
        finish = next
        backdrop.isHidden = next == .solid
        for surface in surfaces { install(surface) }
        syncSurfaces()
        needsDisplay = true
    }

    private func install(_ surface: Surface) {
        surface.plate.removeFromSuperview()
        let plate: NSView
        if #available(macOS 26, *), finish == .liquid, surface.material != .sidebar {
            let glass = NSGlassEffectView()
            glass.style = .regular
            if surface === tabSurface { glass.tintColor = LiquidPalette.accent.withAlphaComponent(0.18) }
            glass.cornerRadius = surface.radius
            #if compiler(>=6.4)
            if #available(macOS 27, *) { glass.effectIsInteractive = shouldRespondToPresses(surface) }
            #endif
            glass.contentView = NSView()
            plate = glass
        } else if finish == .solid {
            // NSBox can add a backdrop for semantic colours, even with an opaque fill.
            plate = SolidPlate(radius: surface.radius)
        } else {
            let frost = NSVisualEffectView()
            frost.material = surface.material
            frost.blendingMode = surface.material == .sidebar ? .behindWindow : .withinWindow
            frost.state = .followsWindowActiveState
            frost.wantsLayer = true
            frost.layer?.cornerRadius = surface.radius
            frost.layer?.masksToBounds = true
            plate = frost
        }
        plate.setAccessibilityElement(false)
        surface.materialView = plate
        if surface === tabSurface {
            // AppKit owns the glass layer's transform. Translate its non-interactive parent instead.
            let carrier = NSView()
            carrier.wantsLayer = true
            carrier.setAccessibilityElement(false)
            plate.autoresizingMask = [.width, .height]
            carrier.addSubview(plate)
            surface.plate = carrier
        } else {
            surface.plate = plate
        }
        surface.plate.isHidden = true
        // A shared glass container composites its material in the container's coordinates,
        // independently of each carrier's presentation transform. Keep the moving tab separate.
        (surface === tabSurface ? plane : surfacesView).addSubview(surface.plate)
    }

    // Anchors include live stack children and the selected tab, which AppKit detaches
    // and reattaches. Read their final frames without adding constraints to hidden tabs.
    func syncSurfaces() {
        guard window != nil else { return }
        for surface in surfaces {
            var rect = NSRect.null
            for target in surface.targets() where target.window === window && !target.isHiddenOrHasHiddenAncestor {
                guard let parent = surface.plate.superview else { continue }
                rect = rect.union(parent.convert(target.bounds, from: target))
            }
            if !rect.isNull { rect = rect.insetBy(dx: surface.inset.width, dy: surface.inset.height) }
            let hidden = rect.isNull || rect.isEmpty
            if surface.plate.isHidden != hidden { surface.plate.isHidden = hidden }
            if !hidden && surface.plate.frame != rect {
                if surface === tabSurface { surface.plate.layer?.removeAnimation(forKey: ExplorerMotion.glassKey) }
                surface.plate.frame = rect
            }
        }
    }

    override func viewWillDraw() {
        syncSurfaces()
        super.viewWillDraw()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if finish == .solid {
            NSColor.controlBackgroundColor.setFill()
            dirtyRect.fill()
        }
    }
}
