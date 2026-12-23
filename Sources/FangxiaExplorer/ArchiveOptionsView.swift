import AppKit
import ExplorerCore

final class ArchiveOptionsView: NSView, NSTextFieldDelegate {
    let nameField = NSTextField()
    let formatPopup = ExplorerPopUpButton()
    let passwordField = NSSecureTextField()
    let confirmationField = NSSecureTextField()
    let volumePopup = ExplorerPopUpButton()
    let customSize = NSTextField(string: "100")
    let advanced = ExplorerButton(checkboxWithTitle: "设置密码或分卷", target: nil, action: nil)
    private let unit = NSTextField(labelWithString: "MB")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let nameError = NSTextField(labelWithString: "")
    private let passwordError = NSTextField(labelWithString: "")
    private let volumeError = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private let confirm = ExplorerButton(title: "压缩", target: nil, action: nil)
    private var advancedRows: [NSView] = []
    private var usesOptions: Bool { format != .tarGzip && advanced.state == .on }
    var onValidation: ((Bool) -> Void)?
    var format: ArchiveFormat { ArchiveFormat.allCases[formatPopup.indexOfSelectedItem] }
    var password: String { usesOptions ? passwordField.stringValue : "" }
    var name: String {
        let value = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = "." + format.fileExtension
        return value.lowercased().hasSuffix(suffix) ? String(value.dropLast(suffix.count)) : value
    }
    var volumeBytes: Int64? {
        guard usesOptions else { return nil }
        switch volumePopup.indexOfSelectedItem {
        case 1: return 100 * 1024 * 1024
        case 2: return 500 * 1024 * 1024
        case 3: return 1024 * 1024 * 1024
        case 4:
            guard let value = Int64(customSize.stringValue), (1...102400).contains(value) else { return nil }
            return value * 1024 * 1024
        default: return nil
        }
    }
    init(name: String, destination: URL? = nil, count: Int = 1) {
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 260))
        let title = NSTextField(labelWithString: "压缩 \(count) 个项目")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let location = NSTextField(labelWithString: destination?.path ?? "")
        location.font = .systemFont(ofSize: 12); location.lineBreakMode = .byTruncatingMiddle
        location.isSelectable = true; location.toolTip = destination?.path
        location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.stringValue = name
        nameField.placeholderString = "压缩包名称"
        formatPopup.addItems(withTitles: ["ZIP · Mac / Windows", "7z · 适合较大文件", "tar.gz"])
        volumePopup.addItems(withTitles: ["不分卷", "每卷 100 MB", "每卷 500 MB", "每卷 1 GB", "自定义 MB"])
        passwordField.placeholderString = "留空表示不设置密码"
        confirmationField.placeholderString = "再次输入密码"
        for (field, label) in [(nameField, "压缩包名称"), (passwordField, "压缩密码"), (confirmationField, "确认压缩密码"), (customSize, "每卷大小 MB")] {
            field.delegate = self; field.font = .systemFont(ofSize: 12); field.setAccessibilityLabel(label)
        }
        formatPopup.setAccessibilityLabel("压缩格式"); volumePopup.setAccessibilityLabel("分卷大小")
        for popup in [formatPopup, volumePopup] { popup.target = self; popup.action = #selector(changed) }
        let sizeRow = NSStackView(views: [volumePopup, customSize, unit]); sizeRow.spacing = 8
        customSize.widthAnchor.constraint(equalToConstant: 70).isActive = true
        advanced.target = self; advanced.action = #selector(changed)
        advanced.font = .systemFont(ofSize: 12)
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 400
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false; addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                                     stack.widthAnchor.constraint(equalToConstant: 400),
                                     stack.topAnchor.constraint(equalTo: topAnchor, constant: 20)])
        func row(_ name: String, _ value: NSView) -> NSView {
            let label = NSTextField(labelWithString: name)
            label.textColor = .secondaryLabelColor; label.font = .systemFont(ofSize: 12); label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 60).isActive = true
            let pair = NSStackView(views: [label, value]); pair.spacing = 12; pair.alignment = .centerY
            pair.widthAnchor.constraint(equalToConstant: 400).isActive = true
            return pair
        }
        for error in [nameError, passwordError, volumeError] {
            error.font = .systemFont(ofSize: 11); error.textColor = .systemRed
        }
        advancedRows = [row("密码", passwordField), row("确认密码", confirmationField), passwordError, row("分卷", sizeRow), volumeError]
        stack.addArrangedSubview(title)
        for view in [row("名称", nameField), nameError, row("格式", formatPopup), row("保存到", location), advanced] + advancedRows + [hint] {
            stack.addArrangedSubview(view)
        }
        let cancel = ExplorerButton(title: "取消", target: self, action: #selector(closeSheet(_:)))
        cancel.keyEquivalent = "\u{1b}"; confirm.keyEquivalent = "\r"
        confirm.target = self; confirm.action = #selector(closeSheet(_:))
        let buttons = NSStackView(views: [NSView(), cancel, confirm]); buttons.spacing = 8
        buttons.widthAnchor.constraint(equalToConstant: 400).isActive = true
        for button in [cancel, confirm] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true }
        stack.addArrangedSubview(buttons)
        changed()
    }
    required init?(coder: NSCoder) { fatalError() }
    func present(on parent: NSWindow, completion: @escaping () -> Void) {
        let panel = NSPanel(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "压缩"; panel.titleVisibility = .hidden
        panel.contentView = self; panel.initialFirstResponder = nameField
        parent.beginSheet(panel) { response in
            if response == .alertFirstButtonReturn { completion() }
        }
        ExplorerMotion.reveal(stack, distance: 11)
    }
    @objc private func closeSheet(_ sender: NSButton) {
        guard let window, let parent = window.sheetParent else { return }
        changed()
        guard sender !== confirm || confirm.isEnabled else { return }
        parent.endSheet(window, returnCode: sender === confirm ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }
    func controlTextDidBeginEditing(_ notification: Notification) {
        if let field = notification.object as? NSTextField { ExplorerMotion.focus(field) }
    }
    func controlTextDidChange(_ notification: Notification) { changed() }
    @objc func changed() {
        let show = usesOptions
        let toggled = passwordField.isEnabled != show
        let customWasHidden = customSize.isHidden
        advanced.isHidden = format == .tarGzip
        for row in advancedRows where row !== passwordError && row !== volumeError { row.isHidden = !show }
        passwordField.isEnabled = show; confirmationField.isEnabled = show; volumePopup.isEnabled = show
        let custom = show && volumePopup.indexOfSelectedItem == 4
        customSize.isEnabled = custom; customSize.isHidden = !custom; unit.isHidden = !custom
        var nameIssue: String?, passwordIssue: String?, volumeIssue: String?
        if name.isEmpty || name == "." || name == ".." { nameIssue = "请输入有效的压缩包名称。" }
        else if name.contains("/") || name.contains(":") || name.contains("\\") || name.rangeOfCharacter(from: .newlines) != nil {
            nameIssue = "名称不能包含 /、\\、: 或换行。"
        }
        if show && password != confirmationField.stringValue { passwordIssue = "两次密码不一致。" }
        else if format == .zip && (!password.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }) || password.utf8.count > 99) {
            passwordIssue = "ZIP 密码限 99 个英文字符；中文密码请选择 7z。"
        } else if password.utf8.count > 4096 || password.contains("\0") || password.rangeOfCharacter(from: .newlines) != nil {
            passwordIssue = "密码过长或含换行，请重新输入。"
        }
        if custom && volumeBytes == nil { volumeIssue = "每卷大小请输入 1–102400 MB 的整数。" }
        var newErrors: [NSTextField] = []
        for (label, issue) in [(nameError, nameIssue), (passwordError, passwordIssue), (volumeError, volumeIssue)] {
            if let issue, issue != label.stringValue { newErrors.append(label) }
            label.stringValue = issue ?? ""; label.isHidden = issue == nil
        }
        hint.stringValue = format == .tarGzip ? "tar.gz 不支持密码和分卷。原文件保留，同名自动编号。" :
            (volumeBytes == nil ? "原文件保留，同名压缩包自动编号。" : "分卷保存在新文件夹中，原文件保留。")
        confirm.isEnabled = nameIssue == nil && passwordIssue == nil && volumeIssue == nil
        onValidation?(confirm.isEnabled)
        let size = NSSize(width: 440, height: ceil(stack.fittingSize.height) + 40)
        if let window, window.contentView === self {
            if bounds.size != size { window.setContentSize(size) }
            if toggled {
                for row in advancedRows where !row.isHidden && !(row is NSTextField) { ExplorerMotion.reveal(row) }
                ExplorerMotion.reveal(hint, distance: show ? 8 : -8)
            } else if custom && customWasHidden { ExplorerMotion.reveal(customSize) }
            for error in newErrors { ExplorerMotion.reveal(error, distance: 4) }
        } else { setFrameSize(size) }
    }
}
