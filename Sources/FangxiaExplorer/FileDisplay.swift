import AppKit
import ExplorerCore
import ImageIO

extension FileEntry {
    // Only captions are shortened. Commands and the rename editor always use the real name.
    func displayName(showExtensions: Bool) -> String {
        isBrowsableDirectory ? name : url.fileCaption(showExtensions: showExtensions)
    }
}

extension URL {
    func fileCaption(showExtensions: Bool) -> String {
        let name = lastPathComponent
        guard !showExtensions, !pathExtension.isEmpty else { return name }
        let stem = (name as NSString).deletingPathExtension
        return stem.isEmpty || stem == "." || stem == ".." ? name : stem
    }
}

/// Clip the arriving pane without moving the split divider or revealing the sidebar through it.
final class FilePaneViewport: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); dirtyRect.fill()
    }
}

/// The empty-state message sits above the pane but should not intercept a file drop.
final class ExplorerEmptyFolderLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

enum FileDisplayMode: String, CaseIterable {
    case details, list, mediumIcons, largeIcons

    var title: String {
        switch self {
        case .details: return "详细信息"
        case .list: return "列表"
        case .mediumIcons: return "中图标"
        case .largeIcons: return "大图标"
        }
    }
    var symbol: String {
        switch self {
        case .details: return "tablecells"
        case .list: return "list.bullet"
        case .mediumIcons: return "square.grid.3x3"
        case .largeIcons: return "square.grid.2x2"
        }
    }
    var showsPreviews: Bool { self == .mediumIcons || self == .largeIcons }

    // Only folders for which the user explicitly changes the layout get an entry.
    private static let settingsKey = "folderDisplayModes.v1"
    static func saved(for directory: URL) -> Self {
        let settings = explorerDefaults.dictionary(forKey: settingsKey) as? [String: String]
        return settings?[directory.standardizedFileURL.path].flatMap(Self.init(rawValue:)) ?? .details
    }
    func save(for directory: URL) {
        var settings = explorerDefaults.dictionary(forKey: Self.settingsKey) as? [String: String] ?? [:]
        settings[directory.standardizedFileURL.path] = self == .details ? nil : rawValue
        explorerDefaults.set(settings, forKey: Self.settingsKey)
    }
}

final class LayoutChoiceButton: ExplorerHoverButton {
    let mode: FileDisplayMode
    init(_ mode: FileDisplayMode, target: AnyObject, action: Selector) {
        self.mode = mode
        super.init(frame: .zero)
        title = mode.title; self.target = target; self.action = action
        isBordered = false; setButtonType(.toggle); focusRingType = .exterior
        image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
        setAccessibilityLabel(mode.title); toolTip = mode.title
        widthAnchor.constraint(equalToConstant: 88).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        if selected {
            ExplorerStyle.selectedControl.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        } else { drawInteractionBackground() }
        let color = !isEnabled ? ExplorerStyle.disabledText : selected ? ExplorerStyle.selectedControlText : ExplorerStyle.text
        let glyph = image?.withSymbolConfiguration(.init(paletteColors: [isEnabled && selected ? ExplorerStyle.iconAccent : color]))
        drawImage(glyph, in: NSRect(x: 8, y: 5, width: 17, height: 16))
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: selected ? .medium : .regular), .foregroundColor: color])
        text.draw(at: NSPoint(x: 32, y: (bounds.height - text.size().height) / 2))
    }
}

final class FileTileView: NSView {
    let icon = NSImageView()
    let name = ExplorerFilenameField(wrappingLabelWithString: "")
    var mode = FileDisplayMode.mediumIcons { didSet { refreshAppearance() } }
    var selected = false { didSet { refreshAppearance() } }
    var dropTarget = false { didSet { needsDisplay = true } }
    private(set) var hovering = false
    private var fullName = ""
    private var caption: (width: CGFloat, text: String)?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        name.font = .systemFont(ofSize: 12); name.textColor = ExplorerStyle.text
        addSubview(icon); addSubview(name)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(entry: FileEntry, mode: FileDisplayMode, showExtensions: Bool) {
        icon.layer?.removeAnimation(forKey: ExplorerMotion.feedbackKey)
        ExplorerMotion.clearLight(self)
        endHover()
        self.mode = mode
        let title = entry.name
        fullName = entry.displayName(showExtensions: showExtensions)
        caption = nil; name.stringValue = fullName; name.toolTip = title; toolTip = title
        name.setAccessibilityLabel(title)
        let list = mode == .list
        name.maximumNumberOfLines = list ? 1 : 2
        name.cell?.usesSingleLineMode = list
        // The icon caption already contains an explicit line break and an ellipsis.
        name.lineBreakMode = list ? .byTruncatingMiddle : .byClipping
        name.cell?.truncatesLastVisibleLine = false
        name.alignment = list ? .left : .center
        setAccessibilityLabel(title)
        needsLayout = true
    }
    override func layout() {
        super.layout()
        if mode == .list {
            icon.frame = NSRect(x: 6, y: (bounds.height - 18) / 2, width: 18, height: 18)
            name.frame = NSRect(x: 29, y: (bounds.height - 18) / 2, width: max(0, bounds.width - 34), height: 18)
        } else {
            let side: CGFloat = mode == .largeIcons ? 72 : 40
            icon.frame = NSRect(x: floor((bounds.width - side) / 2), y: 6, width: side, height: side)
            name.frame = NSRect(x: 3, y: 10 + side, width: max(0, bounds.width - 6), height: 33)
            if !name.isEditable, name.bounds.width > 12 {
                let width = floor(name.bounds.width - 10)
                if caption?.width != width { caption = (width, iconCaption(width: width)) }
                if let caption, name.stringValue != caption.text { name.stringValue = caption.text }
            }
        }
    }
    // Only shorten the caption. The editor and accessibility label use the complete name.
    private func iconCaption(width: CGFloat) -> String {
        let attributes: [NSAttributedString.Key: Any] = [.font: name.font!]
        func fits(_ s: String) -> Bool { (s as NSString).size(withAttributes: attributes).width <= width }
        guard !fits(fullName) else { return fullName }
        var first = "", last = ""
        for character in fullName {
            guard fits(first + String(character)) else { break }
            first.append(character)
        }
        let rest = String(fullName.dropFirst(first.count))
        if let space = first.lastIndex(of: " "), space > first.startIndex {
            let tail = String(first[first.index(after: space)...]) + rest
            if fits(tail) { return String(first[...space]) + "\n" + tail }
        }
        if fits(rest) { return first + "\n" + rest }
        for character in rest.reversed() {
            guard fits("…" + String(character) + last) else { break }
            last.insert(character, at: last.startIndex)
        }
        return first + "\n…" + last
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return name.isEditable ? hit : self
    }
    override func mouseEntered(with event: NSEvent) {
        guard !hovering, !dropTarget, !name.isEditable, NSEvent.pressedMouseButtons == 0,
              let grid = enclosingScrollView?.documentView as? ExplorerFileGrid, grid.isSelectable else { return }
        grid.hoveredTile = self
        if !selected {
            ExplorerMotion.respond(icon, .hover)
        }
        hovering = true; needsDisplay = true
    }
    func endHover() { if hovering { hovering = false; needsDisplay = true } }
    override func mouseExited(with event: NSEvent) { endHover() }
    override func viewDidHide() { super.viewDidHide(); endHover() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); endHover(); refreshAppearance() }
    func refreshAppearance() {
        name.onBlue = selected && mode == .list && window?.isKeyWindow == true
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard selected || hovering || dropTarget else { return }
        let fill: NSColor
        if dropTarget { fill = ExplorerStyle.iconAccent.withAlphaComponent(0.22) }
        else if !selected { fill = ExplorerStyle.hover }
        else if window?.isKeyWindow != true { fill = ExplorerStyle.inactiveSelection }
        else { fill = mode == .list ? ExplorerStyle.accent : ExplorerStyle.selectedControl }
        fill.setFill()
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        shape.fill()
        if dropTarget {
            shape.lineWidth = 2
            ExplorerStyle.iconAccent.setStroke(); shape.stroke()
        } else if selected && mode.showsPreviews {
            (window?.isKeyWindow == true ? ExplorerStyle.iconAccent : .secondaryLabelColor).withAlphaComponent(0.65).setStroke()
            shape.stroke()
        }
    }
}

final class FileGridItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("fileTile")
    var representedURL: URL?
    var tile: FileTileView { view as! FileTileView }
    override func loadView() { view = FileTileView(); imageView = tile.icon; textField = tile.name }
    override var isSelected: Bool { didSet { tile.selected = isSelected } }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { tile.dropTarget = highlightState == .asDropTarget }
    }
    func showCut(_ cut: Bool) {
        tile.icon.alphaValue = cut ? 0.4 : 1
    }
}

final class ExplorerFileGrid: NSCollectionView {
    weak var explorer: ExplorerWindowController?
    weak var hoveredTile: FileTileView? {
        willSet { if newValue !== hoveredTile { hoveredTile?.endHover() } }
    }
    override func scrollWheel(with event: NSEvent) { hoveredTile = nil; super.scrollWheel(with: event) }
    func configureLayout(_ mode: FileDisplayMode) {
        let list = mode == .list
        let minWidth: CGFloat = list ? 216 : mode == .largeIcons ? 128 : 100
        let height: CGFloat = list ? 25 : mode == .largeIcons ? 118 : 86
        collectionViewLayout = NSCollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let count = max(1, Int((width - 16 + 4) / (minWidth + 4)))
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1 / CGFloat(count)), heightDimension: .absolute(height)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)), subitem: item, count: count)
            group.interItemSpacing = .fixed(4)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
            section.interGroupSpacing = list ? 1 : 4
            return section
        }
        register(FileGridItem.self, forItemWithIdentifier: FileGridItem.reuseID)
        setAccessibilityLabel("文件区域，\(mode.title)")
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        explorer?.beginNameClick(event, in: self)
        if event.clickCount == 2, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            explorer?.openFileItem(at: path.item, in: self); return
        }
        let previous = selectionIndexPaths
        super.mouseDown(with: event)
        if event.clickCount == 1 && selectionIndexPaths != previous { explorer?.selectionFeedback() }
        explorer?.finishTrackedClickIfReleased(event, in: self)
    }
    override func mouseUp(with event: NSEvent) {
        // Collection view can defer committing a click until release when dragging is enabled.
        let previous = selectionIndexPaths
        super.mouseUp(with: event)
        if event.clickCount == 1 && selectionIndexPaths != previous { explorer?.selectionFeedback() }
        explorer?.finishNameClick(at: event.locationInWindow, in: self)
    }
    override func mouseDragged(with event: NSEvent) {
        explorer?.cancelClickRename()
        super.mouseDragged(with: event)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        explorer?.clearFileDrop()
    }
    override func keyDown(with event: NSEvent) {
        if explorer?.handleKey(event) == true { return }
        let previous = selectionIndexPaths
        super.keyDown(with: event)
        if !event.isARepeat && selectionIndexPaths != previous { explorer?.selectionFeedback() }
    }
    @objc func copy(_ sender: Any?) { explorer?.copySelected() }
    @objc func cut(_ sender: Any?) { explorer?.cutSelected() }
    @objc func paste(_ sender: Any?) { explorer?.pasteFiles() }
    override func menu(for event: NSEvent) -> NSMenu? {
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if let path {
            if !selectionIndexPaths.contains(path) { selectionIndexPaths = [path] }
        } else { selectionIndexPaths = [] }
        explorer?.gridSelectionChanged()
        return explorer?.contextMenu(clickedRow: path?.item)
    }
}

enum FilePreview {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp"]
    static func thumbnail(at url: URL) -> NSImage? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]), values.isRegularFile == true else { return nil }
        if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus == .notDownloaded { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 160, kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
