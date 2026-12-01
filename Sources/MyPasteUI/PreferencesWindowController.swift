import AppKit
import MyPasteCore
import ServiceManagement

private final class PreferencesWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }
}

private final class PreferencesRootView: NSView {
    override var isFlipped: Bool { true }
}

private enum HotkeyKind {
    case capture
    case pin
    case fullScreen
}

@MainActor
public final class PreferencesWindowController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let onHotkeysChanged: () -> [String]

    private var window: PreferencesWindow?
    /// internal：回归测试需要模拟录制完成
    private(set) var captureRecorder: ShortcutRecorderButton?
    private var pinRecorder: ShortcutRecorderButton?
    private var fullScreenRecorder: ShortcutRecorderButton?
    private var hotkeyWarningLabel: NSTextField?
    private var soundSwitch: NSSwitch?
    private var magnifierSwitch: NSSwitch?
    private var autoSaveSwitch: NSSwitch?
    private var launchSwitch: NSSwitch?
    private var folderLabel: NSTextField?
    private var historyPopup: NSPopUpButton?
    private var historyDiskPopup: NSPopUpButton?
    private var saveFormatPopup: NSPopUpButton?
    private var jpegQualityPopup: NSPopUpButton?
    private var delayPopup: NSPopUpButton?
    private var permissionLabel: NSTextField?
    private var permissionButton: NSButton?
    // 使用说明的说明行与快捷键表：快捷键被改动后要同步刷新
    private var usageIntroLabel: NSTextField?
    private var usageShortcutsLabel: NSTextField?
    private var appActiveObserver: NSObjectProtocol?

    public init(settings: AppSettings = .shared, onHotkeysChanged: @escaping () -> [String]) {
        self.settings = settings
        self.onHotkeysChanged = onHotkeysChanged
        super.init()
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissionState() }
        }
    }

    deinit {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

    public func showWindow() {
        ensureWindow()
        syncState()
        NSApp.activate()
        if window?.isVisible != true {
            window?.center()
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func makeSnapshotContentView() -> NSView? {
        ensureWindow()
        syncState()
        guard let window, let root = window.contentView else { return nil }
        let dark = NSAppearance(named: .darkAqua)
        window.appearance = dark
        root.appearance = dark
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 1).cgColor
        root.layoutSubtreeIfNeeded()
        return root
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let window = PreferencesWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 630),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "MyPaste 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        let root = PreferencesRootView()
        window.contentView = root

        // 内容装进滚动视图：说明章节较长，窗口不必无限加高
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 文档视图必须翻转：内容自上而下排布，翻转后滚动条初始位置才是顶部
        let document = PreferencesRootView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document
        root.addSubview(scrollView)

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)

        // Hotkeys
        let capture = ShortcutRecorderButton(shortcut: settings.captureShortcut)
        let pin = ShortcutRecorderButton(shortcut: settings.pinShortcut)
        let fullScreen = ShortcutRecorderButton(shortcut: settings.fullScreenShortcut)
        captureRecorder = capture
        pinRecorder = pin
        fullScreenRecorder = fullScreen
        capture.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .capture) }
        pin.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .pin) }
        fullScreen.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .fullScreen) }

        let warning = NSTextField(labelWithString: "")
        warning.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        warning.textColor = .systemOrange
        warning.lineBreakMode = .byWordWrapping
        warning.maximumNumberOfLines = 2
        warning.preferredMaxLayoutWidth = 500
        warning.translatesAutoresizingMaskIntoConstraints = false
        hotkeyWarningLabel = warning

        let resetHotkeys = NSButton(title: "恢复默认快捷键", target: self, action: #selector(resetHotkeys))
        resetHotkeys.bezelStyle = .rounded
        resetHotkeys.controlSize = .small

        let hotkeySection = makeSection(
            title: "快捷键",
            rows: [
                makeRow(title: "截图", control: capture),
                makeRow(title: "贴图剪贴板", control: pin),
                makeRow(title: "全屏截图到剪贴板", control: fullScreen),
                warning,
                resetHotkeys,
            ]
        )

        // Screenshot settings
        let sound = makeSwitch(action: #selector(soundToggled(_:)), state: settings.playSound)
        let magnifier = makeSwitch(action: #selector(magnifierToggled(_:)), state: settings.showMagnifier)
        let autoSave = makeSwitch(action: #selector(autoSaveToggled(_:)), state: settings.autoSave)
        soundSwitch = sound
        magnifierSwitch = magnifier
        autoSaveSwitch = autoSave

        let folder = NSTextField(labelWithString: displayPath(settings.saveDirectory))
        folder.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        folder.textColor = .secondaryLabelColor
        folder.lineBreakMode = .byTruncatingMiddle
        folder.maximumNumberOfLines = 1
        folder.translatesAutoresizingMaskIntoConstraints = false
        folder.widthAnchor.constraint(equalToConstant: 250).isActive = true
        folderLabel = folder
        let chooseFolder = NSButton(title: "选择…", target: self, action: #selector(chooseFolder))
        chooseFolder.bezelStyle = .rounded
        chooseFolder.controlSize = .small
        let folderStack = NSStackView(views: [folder, chooseFolder])
        folderStack.orientation = .horizontal
        folderStack.alignment = .centerY
        folderStack.spacing = 8

        let historyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for limit in [20, 50, 100, 200] {
            historyPopup.addItem(withTitle: "\(limit) 张")
            historyPopup.lastItem?.tag = limit
        }
        historyPopup.target = self
        historyPopup.action = #selector(historyLimitChanged(_:))
        historyPopup.controlSize = .regular
        self.historyPopup = historyPopup

        let historyDiskPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for limit in [200, 500, 1024, 2048] {
            historyDiskPopup.addItem(withTitle: "\(limit) MB")
            historyDiskPopup.lastItem?.tag = limit
        }
        historyDiskPopup.target = self
        historyDiskPopup.action = #selector(historyDiskLimitChanged(_:))
        historyDiskPopup.controlSize = .regular
        self.historyDiskPopup = historyDiskPopup

        let saveFormatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for format in SaveFormat.allCases {
            saveFormatPopup.addItem(withTitle: format.displayName)
            saveFormatPopup.lastItem?.representedObject = format.rawValue
        }
        saveFormatPopup.target = self
        saveFormatPopup.action = #selector(saveFormatChanged(_:))
        saveFormatPopup.controlSize = .regular
        self.saveFormatPopup = saveFormatPopup

        // 档位含默认 0.92，避免 syncState 找不到对应项
        let jpegQualityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for quality in [100, 92, 85, 75, 60] {
            jpegQualityPopup.addItem(withTitle: quality == 92 ? "92%（默认）" : "\(quality)%")
            jpegQualityPopup.lastItem?.tag = quality
        }
        jpegQualityPopup.target = self
        jpegQualityPopup.action = #selector(jpegQualityChanged(_:))
        jpegQualityPopup.controlSize = .regular
        self.jpegQualityPopup = jpegQualityPopup

        let delayPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (title, seconds) in [("立即", 0), ("3 秒", 3), ("5 秒", 5)] {
            delayPopup.addItem(withTitle: title)
            delayPopup.lastItem?.tag = seconds
        }
        delayPopup.target = self
        delayPopup.action = #selector(captureDelayChanged(_:))
        delayPopup.controlSize = .regular
        delayPopup.toolTip = "倒计时期间可先打开菜单或提示，按 Esc 取消"
        self.delayPopup = delayPopup

        let screenshotSection = makeSection(
            title: "截图与保存",
            rows: [
                makeRow(title: "复制后播放声音", control: sound),
                makeRow(title: "显示放大镜与像素取色", control: magnifier),
                makeRow(title: "截图倒计时", control: delayPopup),
                makeRow(title: "复制后自动保存到文件夹", control: autoSave),
                makeRow(title: "默认保存格式", control: saveFormatPopup),
                makeRow(title: "JPEG 质量", control: jpegQualityPopup),
                makeRow(title: "保存位置", control: folderStack),
                makeRow(title: "保留历史记录", control: historyPopup),
                makeRow(title: "历史磁盘上限", control: historyDiskPopup),
            ]
        )

        // System settings
        let launch = makeSwitch(action: #selector(launchAtLoginToggled(_:)), state: false)
        launchSwitch = launch
        let permissionLabel = NSTextField(labelWithString: "")
        permissionLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        self.permissionLabel = permissionLabel
        let openPermission = NSButton(title: "打开系统设置", target: self, action: #selector(openPermissionSettings))
        openPermission.bezelStyle = .rounded
        openPermission.controlSize = .small
        permissionButton = openPermission
        let permissionStack = NSStackView(views: [permissionLabel, openPermission])
        permissionStack.orientation = .horizontal
        permissionStack.alignment = .centerY
        permissionStack.spacing = 10

        let systemSection = makeSection(
            title: "系统",
            rows: [
                makeRow(title: "开机自动启动", control: launch),
                makeRow(title: "屏幕录制权限", control: permissionStack),
            ]
        )

        content.addArrangedSubview(hotkeySection)
        content.addArrangedSubview(screenshotSection)
        content.addArrangedSubview(systemSection)
        content.addArrangedSubview(makeUsageGuideSection())

        let footer = NSTextField(labelWithString: "MyPaste 常驻菜单栏；屏幕录制权限变更后需要重新启动应用。")
        footer.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footer.textColor = .tertiaryLabelColor
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        let done = NSButton(title: "完成", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(done)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),

            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 26),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -26),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 22),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -52),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 26),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            done.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            done.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            done.widthAnchor.constraint(equalToConstant: 90),
        ])

        self.window = window
    }

    /// 「使用说明」章节：功能说明 + 截图编辑器 / 贴图窗口快捷键 + 隐藏与删除的区别
    private func makeUsageGuideSection() -> NSView {
        let intro = NSTextField(wrappingLabelWithString: "")
        intro.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        intro.textColor = .labelColor
        intro.translatesAutoresizingMaskIntoConstraints = false
        intro.preferredMaxLayoutWidth = 520
        usageIntroLabel = intro

        let shortcuts = NSTextField(wrappingLabelWithString: "")
        shortcuts.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        shortcuts.textColor = .secondaryLabelColor
        shortcuts.translatesAutoresizingMaskIntoConstraints = false
        shortcuts.preferredMaxLayoutWidth = 520
        usageShortcutsLabel = shortcuts

        let notes = NSTextField(wrappingLabelWithString: Self.usageNotes)
        notes.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        notes.textColor = .secondaryLabelColor
        notes.translatesAutoresizingMaskIntoConstraints = false
        notes.preferredMaxLayoutWidth = 520

        return makeSection(
            title: "使用说明",
            rows: [intro, shortcuts, notes]
        )
    }

    /// 使用说明里的说明行当前文本（回归测试用）
    var usageIntroText: String { usageIntroLabel?.stringValue ?? "" }

    /// 使用说明的文案：**从真实设置与命令表生成**，避免用户改过快捷键后说明失效
    private func makeUsageIntroText() -> String {
        let capture = settings.captureShortcut.displayString
        let pin = settings.pinShortcut.displayString
        return """
        MyPaste 常驻菜单栏，按 \(capture) 截图、\(pin) 贴图。截图、标注、贴图与历史记录全部在本机处理，\
        不联网、不上传、无需账号。截图编辑器里的功能按钮都配有组合键，按钮悬停可看到对应组合。
        """
    }

    /// 截图编辑器快捷键：直接读 SelectionCanvasView 的命令表
    private static var usageShortcuts: String {
        var rows: [[String]] = []
        var current: [String] = []
        let entries = SelectionCanvasView.commandShortcuts.map { entry -> String in
            let label = SelectionCanvasView.shortcutLabel(key: entry.key, modifiers: entry.modifiers)
            return "\(label) \(Self.commandName(entry.command))"
        }
        for entry in entries {
            current.append(entry)
            if current.count == 4 {
                rows.append(current)
                current = []
            }
        }
        if !current.isEmpty { rows.append(current) }

        var text = "截图编辑器（覆盖层内）\n"
        for row in rows {
            text += "  " + row.map { $0.padding(toLength: 12, withPad: " ", startingAt: 0) }.joined() + "\n"
        }
        text += "  Enter 复制并完成（文字输入中提交文字）    Esc 取消\n"
        text += "  Delete 删除选中文字（无选中文字时撤销上一步）\n"
        text += "\n贴图窗口\n"
        text += "  ⌘C 复制    ⌘S 保存    Delete 删除贴图    ⌘W 删除贴图    Esc 隐藏贴图"
        return text
    }

    private static func commandName(_ command: SelectionCanvasView.EditorCommand) -> String {
        switch command {
        case let .tool(tool): return tool.title
        case .copy: return "复制"
        case .save: return "保存"
        case .pin: return "贴图"
        case .copyColor: return "复制颜色"
        case .toggleFill: return "填充形状"
        case .fontSize: return "字号"
        case .undo: return "撤销"
        case .redo: return "重做"
        }
    }

    private static let usageNotes = """
    贴图右键菜单里的「隐藏贴图」只是把贴图收起来，之后可从菜单栏「显示全部贴图」恢复；\
    「删除贴图」会彻底移除这张贴图，不可恢复。贴图原图独立保存在本机，重启应用后仍会恢复；\
    删除或清理历史记录不会影响仍打开的贴图。取色器模式下单击屏幕即可复制颜色，Esc 退出。\
    单击已提交的矩形、椭圆、箭头、画笔、马赛克、模糊或序号标注后，可改颜色、粗细、填充、位置和大小；\
    文本支持多行（Enter 换行，⌘Enter 确认）。无选区时按 ⌘P 会提示先选择区域。\
    已有标注时不能再改选区（⌘A 或点击选区外都会提示），要换区域请按 Esc 重新截图；尚无标注时可重新拖选。\
    可在设置或菜单栏中开启 3 秒或 5 秒截图倒计时，方便先打开菜单或提示；倒计时期间按 Esc 取消。
    """

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    private func makeSection(title: String, rows: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(titleLabel)
        let rule = NSView()
        rule.wantsLayer = true
        rule.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        rule.translatesAutoresizingMaskIntoConstraints = false
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        rule.widthAnchor.constraint(equalToConstant: 500).isActive = true
        stack.addArrangedSubview(rule)
        stack.setCustomSpacing(8, after: titleLabel)
        stack.setCustomSpacing(8, after: rule)
        for row in rows {
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func makeRow(title: String, control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func makeSwitch(action: Selector, state: Bool) -> NSSwitch {
        let control = NSSwitch(frame: NSRect(x: 0, y: 0, width: 36, height: 20))
        control.state = state ? .on : .off
        control.target = self
        control.action = action
        control.translatesAutoresizingMaskIntoConstraints = false
        return control
    }

    private func syncState() {
        // 使用说明要跟着设置走：录制新快捷键或恢复默认后立刻刷新
        usageIntroLabel?.stringValue = makeUsageIntroText()
        usageShortcutsLabel?.stringValue = Self.usageShortcuts
        captureRecorder?.shortcut = settings.captureShortcut
        pinRecorder?.shortcut = settings.pinShortcut
        fullScreenRecorder?.shortcut = settings.fullScreenShortcut
        soundSwitch?.state = settings.playSound ? .on : .off
        magnifierSwitch?.state = settings.showMagnifier ? .on : .off
        autoSaveSwitch?.state = settings.autoSave ? .on : .off
        folderLabel?.stringValue = displayPath(settings.saveDirectory)
        if let popup = historyPopup {
            if let index = popup.itemArray.firstIndex(where: { $0.tag == settings.historyLimit }) {
                popup.selectItem(at: index)
            } else {
                popup.selectItem(at: 1)
            }
        }
        if let popup = historyDiskPopup {
            if let index = popup.itemArray.firstIndex(where: { $0.tag == settings.historyDiskLimitMB }) {
                popup.selectItem(at: index)
            } else {
                popup.selectItem(at: 1)
            }
        }
        if let popup = saveFormatPopup {
            let raw = settings.saveFormat.rawValue
            if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == raw }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = delayPopup {
            let seconds = settings.captureDelaySeconds
            if let index = popup.itemArray.firstIndex(where: { $0.tag == seconds }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = jpegQualityPopup {
            let tag = Int((settings.jpegQuality * 100).rounded())
            if let index = popup.itemArray.firstIndex(where: { $0.tag == tag }) {
                popup.selectItem(at: index)
            } else {
                // 非档位值只可能来自旧数据 / 代码写入；统一到默认档，
                // 否则 UI 显示的档位与实际编码质量不一致
                popup.selectItem(at: 1)
                settings.jpegQuality = 0.92
            }
        }
        refreshJPEGQualityState()
        refreshPermissionState()
        refreshLaunchAtLoginState()
    }

    private func refreshPermissionState() {
        let granted = ScreenPermission.isGranted
        permissionLabel?.stringValue = granted ? "已开启" : "未开启"
        permissionLabel?.textColor = granted ? .systemGreen : .systemOrange
        permissionButton?.title = granted ? "系统设置" : "去开启"
    }

    private func refreshLaunchAtLoginState() {
        let status = SMAppService.mainApp.status
        launchSwitch?.state = status == .enabled ? .on : .off
    }

    private func setShortcut(_ shortcut: Shortcut, kind: HotkeyKind) {
        let conflict: Bool
        switch kind {
        case .capture:
            conflict = shortcut == settings.pinShortcut || shortcut == settings.fullScreenShortcut
        case .pin:
            conflict = shortcut == settings.captureShortcut || shortcut == settings.fullScreenShortcut
        case .fullScreen:
            conflict = shortcut == settings.captureShortcut || shortcut == settings.pinShortcut
        }
        guard !conflict else {
            NSSound.beep()
            hotkeyWarningLabel?.stringValue = "该快捷键已经被 MyPaste 的其他功能占用，请换一个。"
            syncState()
            return
        }

        switch kind {
        case .capture: settings.captureShortcut = shortcut
        case .pin: settings.pinShortcut = shortcut
        case .fullScreen: settings.fullScreenShortcut = shortcut
        }
        // 快捷键写成功后立刻刷新使用说明：说明里引用的就是当前快捷键
        syncState()
        applyHotkeys()
    }

    private func applyHotkeys() {
        let failures = onHotkeysChanged()
        if failures.isEmpty {
            hotkeyWarningLabel?.stringValue = ""
        } else {
            hotkeyWarningLabel?.stringValue = "快捷键注册失败：\(failures.joined(separator: "、"))。可能被其他应用占用。"
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "操作失败"
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
    }

    @objc private func soundToggled(_ sender: NSSwitch) {
        settings.playSound = sender.state == .on
    }

    @objc private func magnifierToggled(_ sender: NSSwitch) {
        settings.showMagnifier = sender.state == .on
    }

    @objc private func autoSaveToggled(_ sender: NSSwitch) {
        settings.autoSave = sender.state == .on
    }

    @objc private func saveFormatChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let format = SaveFormat(rawValue: raw) else { return }
        settings.saveFormat = format
        refreshJPEGQualityState()
    }

    @objc private func jpegQualityChanged(_ sender: NSPopUpButton) {
        let tag = sender.selectedTag()
        guard tag > 0 else { return }
        settings.jpegQuality = CGFloat(tag) / 100
    }

    @objc private func captureDelayChanged(_ sender: NSPopUpButton) {
        settings.captureDelaySeconds = sender.selectedTag()
    }

    private func refreshJPEGQualityState() {
        let enabled = settings.saveFormat == .jpeg
        jpegQualityPopup?.isEnabled = enabled
        jpegQualityPopup?.toolTip = enabled ? nil : "仅 JPEG 格式需要设置压缩质量"
    }

    @objc private func launchAtLoginToggled(_ sender: NSSwitch) {
        let enable = sender.state == .on
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            sender.state = enable ? .off : .on
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法更改开机启动"
            alert.informativeText = "\(error.localizedDescription)\n\n请先将 MyPaste 移动到“应用程序”文件夹后再试。"
            if let window {
                alert.beginSheetModal(for: window)
            }
        }
    }

    @objc private func historyLimitChanged(_ sender: NSPopUpButton) {
        let limit = sender.selectedTag()
        guard limit > 0 else { return }
        settings.historyLimit = limit
        HistoryStore.shared.pruneAsync(limit: limit, onError: { [weak self] error in self?.presentPruneError(error) })
    }

    @objc private func historyDiskLimitChanged(_ sender: NSPopUpButton) {
        let limit = sender.selectedTag()
        guard limit > 0 else { return }
        settings.historyDiskLimitMB = limit
        HistoryStore.shared.pruneAsync(limit: settings.historyLimit, diskLimitMB: limit, onError: { [weak self] error in self?.presentPruneError(error) })
    }

    private func presentPruneError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "清理历史记录失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func chooseFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.saveDirectory
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.settings.saveDirectory = url
            self?.folderLabel?.stringValue = self?.displayPath(url) ?? url.path
        }
    }

    @objc private func openPermissionSettings() {
        ScreenPermission.openSystemSettings()
    }

    @objc private func resetHotkeys() {
        settings.captureShortcut = .capture
        settings.pinShortcut = .pin
        settings.fullScreenShortcut = .fullScreen
        syncState()
        applyHotkeys()
    }

    @objc private func closeWindow() {
        window?.performClose(nil)
    }

    public func windowDidResignKey(_ notification: Notification) {
        // Recording monitors are cleaned up by the recorder's own observers.
    }
}
