import AppKit
import ExplorerCore
import QuartzCore
import UniformTypeIdentifiers

enum ExplorerStyle {
    static let accent = NSColor.selectedContentBackgroundColor
    static let iconAccent = NSColor.controlAccentColor
    static let text = NSColor.labelColor
    static let secondaryText = NSColor.secondaryLabelColor
    static let disabledText = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(srgbRed: dark ? 0.54 : 0.60, green: dark ? 0.54 : 0.60, blue: dark ? 0.56 : 0.62, alpha: 1)
    }
    static let border = NSColor.separatorColor
    static let hover = NSColor.labelColor.withAlphaComponent(0.06)
    static let pressed = NSColor.labelColor.withAlphaComponent(0.12)
    static let selectedControl = NSColor.controlAccentColor.withAlphaComponent(0.14)
    static let selectedControlText = NSColor.labelColor
    static let inactiveSelection = NSColor.unemphasizedSelectedContentBackgroundColor
    static let folderIcon = NSWorkspace.shared.icon(for: UTType.folder)

    static func symbolColor(_ symbol: String) -> NSColor {
        switch symbol {
        case "folder", "folder.badge.plus", "house", "desktopcomputer", "doc.text",
             "doc.on.doc", "info.circle", "link", "square.grid.2x2", "plus.square.on.square": return .systemBlue
        case "eye", "square.grid.2x2.fill": return .systemIndigo
        case "scissors", "doc.on.clipboard", "pencil", "photo": return .systemOrange
        case "checkmark.square", "arrow.up.forward.square", "arrow.down.circle": return .systemMint
        case "archivebox", "arrow.up.bin", "film": return .systemIndigo
        case "music.note": return .systemPink
        case "trash", "exclamationmark.circle": return .systemRed
        default: return secondaryText
        }
    }
}

/// The two segments represent item counts, not the size of folder contents.
final class SelectionBreakdown: NSView {
    private let files: Int, folders: Int
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 294, height: 32) }

    init(files: Int, folders: Int) {
        self.files = files; self.folders = folders
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.image)
        toolTip = "\(folders) 个文件夹，\(files) 个文件"
        setAccessibilityLabel(toolTip)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private var bar: NSRect { NSRect(x: 0, y: 23, width: bounds.width, height: 8) }
    func highlightCounts() { ExplorerMotion.light(self, color: .white, in: bar, strength: 0.46) }

    override func draw(_ dirtyRect: NSRect) {
        guard files + folders > 0 else { return }
        let split = bounds.width * CGFloat(folders) / CGFloat(files + folders)
        let left = NSColor.systemBlue, right = NSColor.systemGreen
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: ExplorerStyle.text]
        for (count, label, symbol, color, x) in [(folders, "个文件夹", "folder.fill", left, CGFloat(0)),
                                                  (files, "个文件", "doc.fill", right, bounds.midX)] {
            let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular).applying(.init(paletteColors: [color])))
            if let icon {
                let frame = NSRect(origin: NSPoint(x: x, y: (16 - icon.size.height) / 2), size: icon.size)
                icon.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let title = "\(count) \(label)" as NSString
            let room = max(0, bounds.midX - 24)
            let legend = title.size(withAttributes: attributes).width <= room ? title : "\(count)" as NSString
            legend.draw(in: NSRect(x: x + 21, y: 0, width: room, height: 18), withAttributes: attributes)
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bar, xRadius: 4, yRadius: 4).addClip()
        left.setFill(); bar.fill()
        right.setFill(); NSRect(x: split, y: bar.minY, width: bar.width - split, height: bar.height).fill()
        if files > 0 && folders > 0 {
            NSColor.windowBackgroundColor.setFill()
            NSRect(x: split - 1, y: bar.minY, width: 2, height: bar.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Both the mouse and F2 use this field's native editor.
final class ExplorerFilenameField: NSTextField {
    var onBlue = false { didSet { updateInk() } }
    override var isEditable: Bool { didSet { updateInk() } }
    private func updateInk() { textColor = onBlue && !isEditable ? .white : ExplorerStyle.text }

    func containsName(at pointInWindow: NSPoint) -> Bool {
        guard !isEditable, let cell else { return false }
        let drawing = cell.drawingRect(forBounds: bounds)
        let width = min(drawing.width, ceil(attributedStringValue.size().width) + 4)
        let x = alignment == .center ? drawing.midX - width / 2 : drawing.minX
        let height = min(drawing.height, ceil(cell.cellSize(forBounds: bounds).height))
        let y = isFlipped ? drawing.minY : drawing.maxY - height
        return NSRect(x: x, y: y, width: width, height: height).contains(convert(pointInWindow, from: nil))
    }
}

/// File labels leave selection, opening and dragging with the row until editing starts.
final class ExplorerNameCell: NSTableCellView {
    var representedURL: URL?
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { (textField as? ExplorerFilenameField)?.onBlue = backgroundStyle == .emphasized }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("name")
        let icon = NSImageView()
        let label = ExplorerFilenameField(labelWithString: "")
        label.font = .systemFont(ofSize: 13)
        label.textColor = ExplorerStyle.text
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(icon); addSubview(label); textField = label; imageView = icon
        icon.translatesAutoresizingMaskIntoConstraints = false; label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17), icon.heightAnchor.constraint(equalToConstant: 17),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func hitTest(_ point: NSPoint) -> NSView? {
        textField?.isEditable == true ? super.hitTest(point) : nil
    }
}

final class ExplorerValueField: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    // AppKit derives a static text field's AXValue from its displayed string on layout.
    override func accessibilityValue() -> String? { toolTip ?? stringValue }
}

/// Metadata and file names share a vertical center, including when a row is selected.
final class ExplorerValueCell: NSTableCellView {
    private var fullValue = ""
    private var compactValue: String?
    func configure(_ value: String, compact: String?) {
        fullValue = value; compactValue = compact
        textField?.toolTip = value
        updateValue()
    }
    private func updateValue() {
        let text = bounds.width < 116 ? compactValue ?? fullValue : fullValue
        if textField?.stringValue != text { textField?.stringValue = text }
    }
    override func layout() { updateValue(); super.layout() }
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { textField?.textColor = backgroundStyle == .emphasized ? .white : ExplorerStyle.secondaryText }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        let label = ExplorerValueField(labelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.textColor = ExplorerStyle.secondaryText
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label); textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class SidebarCell: NSTableCellView {
    let eject = VolumeEjectButton()
    private let progress = NSProgressIndicator()
    private var iconWidth: NSLayoutConstraint!
    private var labelLeading: NSLayoutConstraint!
    private var labelTrailing: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sidebar")
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingMiddle
        let icon = NSImageView()
        addSubview(icon); addSubview(label); addSubview(eject); addSubview(progress)
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        textField = label; imageView = icon
        eject.image = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "推出")
        eject.isBordered = false
        for view in [icon, label, eject, progress] { view.translatesAutoresizingMaskIntoConstraints = false }
        iconWidth = icon.widthAnchor.constraint(equalToConstant: 19)
        labelLeading = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8)
        labelTrailing = label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidth, icon.heightAnchor.constraint(equalToConstant: 19), labelLeading, labelTrailing,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            eject.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2), eject.centerYAnchor.constraint(equalTo: centerYAnchor),
            progress.centerXAnchor.constraint(equalTo: eject.centerXAnchor), progress.centerYAnchor.constraint(equalTo: eject.centerYAnchor),
            progress.widthAnchor.constraint(equalToConstant: 14), progress.heightAnchor.constraint(equalToConstant: 14),
            eject.widthAnchor.constraint(equalToConstant: 25), eject.heightAnchor.constraint(equalToConstant: 24)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func configure(group: Bool, canEject: Bool, ejecting: Bool) {
        imageView?.layer?.removeAnimation(forKey: ExplorerMotion.feedbackKey)
        iconWidth.constant = group ? 0 : 19
        labelLeading.constant = group ? 0 : 9
        labelTrailing.constant = canEject ? -30 : -4
        eject.isHidden = !canEject || ejecting
        if ejecting {
            progress.setAccessibilityLabel("正在推出 " + (textField?.stringValue ?? ""))
            progress.startAnimation(nil)
        } else { progress.stopAnimation(nil) }
        textField?.font = .systemFont(ofSize: group ? 11 : 13, weight: group ? .semibold : .regular)
        textField?.textColor = group ? ExplorerStyle.secondaryText : ExplorerStyle.text
    }
}

class ExplorerInteractiveRow: NSTableRowView {
    private var hovering = false { didSet { if oldValue != hovering { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        guard !hovering, NSEvent.pressedMouseButtons == 0, !inLiveResize,
              let table = enclosingScrollView?.documentView as? NSTableView, table.isEnabled else { return }
        hovering = true
        guard !isSelected, let cell = view(atColumn: 0) as? NSTableCellView,
              cell.textField?.isEditable != true, let icon = cell.imageView, icon.frame.width > 0 else { return }
        ExplorerMotion.respond(icon, .hover)
    }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovering = false; ExplorerMotion.clearLight(self) }
    }
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard hovering, !isSelected, !isTargetForDropOperation else { return }
        ExplorerStyle.iconAccent.withAlphaComponent(0.085).setFill()
        let isSidebar = self is ExplorerSidebarRow
        let rect = isSidebar ? bounds.insetBy(dx: 5, dy: 1) : bounds
        NSBezierPath(roundedRect: rect, xRadius: isSidebar ? 6 : 0, yRadius: isSidebar ? 6 : 0).fill()
    }
}

final class ExplorerColumnHeader: NSTableHeaderView {
    private var hoveredColumn = -1
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let index = column(at: convert(event.locationInWindow, from: nil))
        guard index != hoveredColumn, tableView?.isEnabled == true else { return }
        hoveredColumn = index
        if index >= 0 { ExplorerMotion.light(self, in: headerRect(ofColumn: index), strength: 0.14) }
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredColumn = -1; ExplorerMotion.clearLight(self)
    }
}

final class ExplorerRowView: ExplorerInteractiveRow {
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized && selectionHighlightStyle != .none ? .emphasized : .normal
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        (isEmphasized ? ExplorerStyle.accent : ExplorerStyle.inactiveSelection).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 0.5), xRadius: 6, yRadius: 6).fill()
    }
}

final class ExplorerSidebarRow: ExplorerInteractiveRow {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        ExplorerStyle.selectedControl.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
}

final class ExplorerSplitView: NSSplitView {
    override var dividerColor: NSColor { ExplorerStyle.border }
    var defaultWidth: NSLayoutConstraint?
    override func mouseDown(with event: NSEvent) {
        let previous = subviews.first?.frame.width
        defaultWidth?.isActive = false
        super.mouseDown(with: event)
        if previous != subviews.first?.frame.width { defaultWidth = nil }
        else { defaultWidth?.isActive = true }
    }
    override func layout() {
        let width: CGFloat = bounds.width < 900 && bounds.width > 0 ? 180 : 210
        if let defaultWidth, defaultWidth.constant != width { defaultWidth.constant = width }
        super.layout()
    }
}

/// AppKit still decides whether a press commits, including a drag out of a button.
final class ExplorerButtonFeedback: NSObject {
    private weak var button: NSButton?
    private var area: NSTrackingArea?
    var onHoverChanged: (() -> Void)?
    private(set) var isHovered = false { didSet { if oldValue != isHovered { onHoverChanged?() } } }
    private var trackingPress = false
    private var color: NSColor {
        if let ribbon = button as? RibbonButton { return ExplorerStyle.symbolColor(ribbon.symbolName) }
        return button?.hasDestructiveAction == true ? .systemRed : .controlAccentColor
    }

    init(_ button: NSButton) {
        self.button = button
        super.init()
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited,
            .enabledDuringMouseDrag, .inVisibleRect], owner: self)
        button.addTrackingArea(tracking); area = tracking
    }
    deinit {
        if let area { button?.removeTrackingArea(area) }
    }

    func highlightIfHit(_ event: NSEvent) {
        guard let button, button.window === event.window,
              button.visibleRect.contains(button.convert(event.locationInWindow, from: nil)) else { return }
        activate()
    }

    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) {
        guard let button, button.isEnabled, !isHovered else { return }
        if trackingPress { ExplorerMotion.hold(button) }
        else if NSEvent.pressedMouseButtons == 0 {
            ExplorerMotion.respond(button, .hover)
            ExplorerMotion.light(button, color: color, strength: 0.17)
        } else { return }
        isHovered = true; button.needsDisplay = true
    }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { clear() }

    func clear() {
        guard let button else { return }
        isHovered = false; button.needsDisplay = true
        button.layer?.removeAnimation(forKey: ExplorerMotion.holdKey)
        button.layer?.removeAnimation(forKey: ExplorerMotion.feedbackKey)
        ExplorerMotion.clearLight(button)
    }

    func track(_ action: () -> Void) {
        guard let button, button.isEnabled else { action(); return }
        trackingPress = true
        ExplorerMotion.clearLight(button)
        ExplorerMotion.hold(button)
        defer {
            trackingPress = false
            button.layer?.removeAnimation(forKey: ExplorerMotion.holdKey)
        }
        action()
    }

    func activate() {
        guard let button, button.isEnabled else { return }
        button.layer?.removeAnimation(forKey: ExplorerMotion.holdKey)
        ExplorerMotion.respond(button, .press)
        ExplorerMotion.light(button, color: color, strength: 0.28)
    }
}

class ExplorerButton: NSButton {
    private(set) lazy var feedback = ExplorerButtonFeedback(self)
    var isHovered: Bool { feedback.isHovered }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { _ = feedback } else { feedback.clear() }
    }
    override func viewDidHide() { super.viewDidHide(); feedback.clear() }
    override var isEnabled: Bool {
        didSet { if oldValue && !isEnabled { feedback.clear() } }
    }
    override func mouseDown(with event: NSEvent) {
        feedback.track { super.mouseDown(with: event) }
    }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        feedback.activate()
        return super.sendAction(action, to: target)
    }
}

final class ExplorerPopUpButton: NSPopUpButton {
    private lazy var feedback = ExplorerButtonFeedback(self)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { _ = feedback } else { feedback.clear() }
    }
    override func viewDidHide() { super.viewDidHide(); feedback.clear() }
    override var isEnabled: Bool {
        didSet { if oldValue && !isEnabled { feedback.clear() } }
    }
    override func mouseDown(with event: NSEvent) {
        feedback.track { super.mouseDown(with: event) }
    }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        feedback.activate()
        return super.sendAction(action, to: target)
    }
}

class ExplorerHoverButton: ExplorerButton {
    override var isFlipped: Bool { true }
    func drawInteractionBackground() {
        if isEnabled && (isHovered || isHighlighted) {
            (isHighlighted ? ExplorerStyle.pressed : ExplorerStyle.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
    }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }
    override func drawFocusRingMask() { focusRingMaskBounds.fill() }

    func drawImage(_ image: NSImage?, in rect: NSRect) {
        guard let image, image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let fitted = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

final class RibbonButton: ExplorerHoverButton {
    var symbolName = ""
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if !symbolName.isEmpty { updateLabel() }
    }
    override var isEnabled: Bool {
        didSet { if oldValue != isEnabled { updateLabel() } }
    }
    func updateLabel() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byTruncatingTail
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: isEnabled ? ExplorerStyle.text : ExplorerStyle.disabledText,
            .paragraphStyle: paragraph
        ])
        let ink = isEnabled ? ExplorerStyle.symbolColor(symbolName) : ExplorerStyle.disabledText
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [ink])))
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isHovered || isHighlighted) {
            ExplorerStyle.symbolColor(symbolName).withAlphaComponent(isHighlighted ? 0.20 : 0.11).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let iconRect = NSRect(x: 7, y: (bounds.height - 16) / 2, width: 16, height: 16)
        drawImage(image, in: iconRect)
        attributedTitle.draw(at: NSPoint(x: 29, y: floor((bounds.height - attributedTitle.size().height) / 2)))
    }
}

final class RibbonUnderline: NSView {
    private var horizontal: NSLayoutConstraint?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        ExplorerStyle.iconAccent.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
    }
    func follow(_ tab: RibbonTabButton) {
        let old = frame
        horizontal?.isActive = false
        horizontal = centerXAnchor.constraint(equalTo: tab.centerXAnchor)
        horizontal?.isActive = true
        guard window != nil else { return }
        superview?.layoutSubtreeIfNeeded()
        ExplorerMotion.glide(self, from: old, to: frame)
    }
}

final class RibbonTabButton: ExplorerHoverButton {
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        drawInteractionBackground()
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center
        let title = NSAttributedString(string: self.title, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: state == .on ? ExplorerStyle.iconAccent : ExplorerStyle.text,
            .paragraphStyle: paragraph
        ])
        title.draw(in: NSRect(x: 0, y: (bounds.height - 17) / 2, width: bounds.width - 10, height: 17))
        let arrow = NSImage(systemSymbolName: state == .on ? "chevron.up" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [ExplorerStyle.secondaryText])))
        drawImage(arrow, in: NSRect(x: bounds.maxX - 16, y: bounds.midY - 5, width: 9, height: 10))
    }
}

final class NavigationButton: ExplorerHoverButton {
    var tint: NSColor = .labelColor
    var active = false { didSet { if active != oldValue { needsDisplay = true; setAccessibilityValue(active) } } }

    func configure(_ symbol: String, label: String, help: String, target: AnyObject, action: Selector) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        isBordered = false; self.target = target; self.action = action; toolTip = help
        setAccessibilityLabel(label)
        widthAnchor.constraint(equalToConstant: 34).isActive = true
        heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if active {
            ExplorerStyle.selectedControl.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13).fill()
        }
        drawInteractionBackground()
        let ink = !isEnabled ? ExplorerStyle.disabledText : active ? ExplorerStyle.iconAccent : tint
        let configured = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [ink])))
        drawImage(configured, in: NSRect(x: (bounds.width - 18) / 2, y: (bounds.height - 17) / 2, width: 18, height: 17))
    }
}

final class ExplorerSearchField: NSSearchField {
    override class var cellClass: AnyClass? {
        get { ExplorerSearchCell.self }
        set { }
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { ExplorerMotion.focus(self) }
        return accepted
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isEnabled, let cell = cell as? NSSearchFieldCell {
            let clear = cell.cancelButtonRect(forBounds: bounds)
            let search = cell.searchButtonRect(forBounds: bounds)
            if !stringValue.isEmpty && clear.contains(point) { ExplorerMotion.light(self, in: clear) }
            else if search.contains(point) { ExplorerMotion.light(self, in: search) }
        }
        super.mouseDown(with: event)
    }
}

// The glass draws the bezel. Keep AppKit's original text, selection, magnifier and
// clear-button geometry, including its vertical inset for Chinese placeholders.
final class ExplorerSearchCell: NSSearchFieldCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }
}

class ExplorerMenuButton: ExplorerHoverButton {
    var makeMenu: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else { super.mouseDown(with: event) }
    }
}

private final class PathButton: ExplorerMenuButton {
    var url: URL?
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isHovered || isHighlighted) {
            ExplorerStyle.selectedControl.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirtyRect)
    }
}

private final class PathSpacer: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// An address has two real modes: clickable ancestors and an editable POSIX path.
final class BreadcrumbAddressView: NSView {
    let editor = NSTextField()
    var onNavigate: ((URL) -> Void)?
    var onMenu: ((URL) -> NSMenu?)?
    private let row = NSStackView()
    private var currentURL = URL(fileURLWithPath: "/")
    private var lastWidth: CGFloat = -1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor
        row.spacing = 1
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        editor.translatesAutoresizingMaskIntoConstraints = false
        editor.isBordered = false
        editor.focusRingType = .none
        editor.font = .systemFont(ofSize: 12)
        editor.isHidden = true
        editor.setAccessibilityLabel("文件夹地址")
        addSubview(editor)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            editor.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            editor.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            editor.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override var intrinsicContentSize: NSSize { NSSize(width: 280, height: 32) }
    override func mouseDown(with event: NSEvent) { beginEditing() }
    override func layout() {
        super.layout()
        if abs(lastWidth - bounds.width) > 0.5 {
            lastWidth = bounds.width
            rebuild()
        }
    }
    func showPath(_ url: URL) {
        let wasEditing = !editor.isHidden
        layer?.removeAnimation(forKey: ExplorerMotion.focusKey)
        let needsRebuild = currentURL != url.standardizedFileURL || row.arrangedSubviews.isEmpty
        currentURL = url.standardizedFileURL
        editor.stringValue = currentURL.path
        editor.isHidden = true
        row.isHidden = false
        layer?.borderWidth = 0
        toolTip = currentURL.path + " · 点击空白处输入路径"
        if needsRebuild { rebuild() }
        if wasEditing { ExplorerMotion.reveal(row, distance: 4) }
    }
    @objc func beginEditing() {
        row.isHidden = true
        editor.isHidden = false
        layer?.borderColor = NSColor.keyboardFocusIndicatorColor.cgColor
        layer?.borderWidth = 2
        editor.stringValue = currentURL.path
        window?.makeFirstResponder(editor)
        ExplorerMotion.focus(self)
        (editor.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: (editor.stringValue as NSString).length))
    }
    private func rebuild() {
        row.arrangedSubviews.forEach { row.removeArrangedSubview($0); $0.removeFromSuperview() }
        var urls: [URL] = [currentURL]
        while let first = urls.first, first.path != "/" { urls.insert(first.deletingLastPathComponent(), at: 0) }
        func label(_ url: URL) -> String { url.path == "/" ? "这台 Mac" : url.path == "/Applications" ? "应用程序" : url.lastPathComponent }
        func itemWidth(_ url: URL) -> CGFloat {
            min(210, (label(url) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width + 20)
        }
        var firstVisible = 0
        let available = max(100, bounds.width - 52)
        while firstVisible < urls.count - 1 &&
            urls[firstVisible...].reduce(CGFloat(firstVisible == 0 ? 0 : 30), { $0 + itemWidth($1) + 12 }) > available {
            firstVisible += 1
        }
        if firstVisible > 0 {
            let more = ExplorerPopUpButton(frame: .zero, pullsDown: true)
            more.isBordered = false
            more.addItem(withTitle: "…")
            more.setAccessibilityLabel("上级文件夹")
            for url in urls[..<firstVisible] {
                let item = NSMenuItem(title: label(url), action: #selector(ancestorSelected(_:)), keyEquivalent: "")
                item.representedObject = url
                item.target = self
                more.menu?.addItem(item)
            }
            more.widthAnchor.constraint(equalToConstant: 30).isActive = true
            row.addArrangedSubview(more)
        }
        for index in firstVisible..<urls.count {
            let button = PathButton(title: label(urls[index]), target: self, action: #selector(pathSelected(_:)))
            button.url = urls[index]
            button.makeMenu = { [weak self, url = urls[index]] in self?.onMenu?(url) }
            button.isBordered = false
            button.font = .systemFont(ofSize: 12, weight: index == urls.count - 1 ? .medium : .regular)
            button.contentTintColor = ExplorerStyle.text
            button.lineBreakMode = .byTruncatingMiddle
            button.toolTip = urls[index].path
            button.setAccessibilityLabel("打开文件夹：" + label(urls[index]))
            button.widthAnchor.constraint(lessThanOrEqualToConstant: 210).isActive = true
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(button)
            if index < urls.count - 1 {
                let arrow = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .regular))!)
                arrow.contentTintColor = ExplorerStyle.secondaryText
                arrow.widthAnchor.constraint(equalToConstant: 9).isActive = true
                arrow.heightAnchor.constraint(equalToConstant: 12).isActive = true
                row.addArrangedSubview(arrow)
            }
        }
        let spacer = PathSpacer()
        spacer.onClick = { [weak self] in self?.beginEditing() }
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 10).isActive = true
        row.addArrangedSubview(spacer)
        let edit = ExplorerButton(image: NSImage(systemSymbolName: "text.cursor", accessibilityDescription: "输入路径")!, target: self, action: #selector(beginEditing))
        edit.isBordered = false
        edit.toolTip = "输入路径（Alt+D / Ctrl+L / ⌘L）"
        edit.widthAnchor.constraint(equalToConstant: 22).isActive = true
        row.addArrangedSubview(edit)
    }
    @objc private func pathSelected(_ sender: PathButton) { if let url = sender.url { onNavigate?(url) } }
    @objc private func ancestorSelected(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { onNavigate?(url) } }
}

final class VolumeEjectButton: ExplorerButton {
    var volume: MountedVolume?
}

final class ExplorerOutline: NSOutlineView {
    var menuForRow: ((Int) -> NSMenu?)?
    func emphasize(row: Int) {
        guard row >= 0, let target = rowView(atRow: row, makeIfNecessary: false) else { return }
        ExplorerMotion.light(target, in: target.bounds.insetBy(dx: 4, dy: 0))
        if let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
           let icon = cell.imageView, icon.frame.width > 0 { ExplorerMotion.respond(icon, .select) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        if isEnabled, row >= 0, frameOfOutlineCell(atRow: row).contains(point),
           let item = item(atRow: row), isExpandable(item) {
            window?.makeFirstResponder(self)
            emphasize(row: row)
            ExplorerMotion.perform {
                if isItemExpanded(item) { animator().collapseItem(item) }
                else { animator().expandItem(item) }
            }
            return
        }
        super.mouseDown(with: event)
    }
    override func layout() {
        if let width = enclosingScrollView?.contentView.bounds.width, let column = outlineTableColumn,
           width > 0, abs(column.width + intercellSpacing.width - width) > 0.5 {
            sizeLastColumnToFit()
        }
        super.layout()
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        return menuForRow?(row)
    }
}
