import AppKit
import Carbon
import MyPasteCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    private let settings = AppSettings.shared
    private let hotKeyCenter = HotKeyCenter()
    private let recording = RecordingController()
    private let pinBoard = PinBoard()
    private lazy var captureController = CaptureController(pinBoard: pinBoard)
    private lazy var historyController = HistoryWindowController(pinBoard: pinBoard)
    private lazy var preferencesController: PreferencesWindowController = {
        PreferencesWindowController(settings: settings) { [weak self] in
            self?.reloadHotKeys() ?? []
        }
    }()

    private var statusItem: NSStatusItem?
    private var statusPopover: NSPopover?
    private var lastStatusPopoverClose = Date.distantPast
    private var appliedStatusMenuTheme: InterfaceTheme?
    private var appliedAppIconTheme: InterfaceTheme?
    private var hotKeyFailures: [String] = []
    private var pendingURLs: [URL] = []
    private var hasFinishedLaunching = false

    public override init() {
        super.init()
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let value = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: value) else { return }
        handleIncomingURL(url)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusItem()
        recording.onPhaseChange = { [weak self] phase in self?.applyRecordingPhase(phase) }
        // 录制快捷键期间暂停全局热键，结束后统一恢复（成功/取消都走 endRecording）
        ShortcutRecorderButton.onRecordingStateChange = { [weak self] isRecording in
            guard let self else { return }
            if isRecording {
                self.hotKeyCenter.unregisterAll()
            } else {
                self.hotKeyFailures = self.reloadHotKeys()
            }
        }
        hotKeyFailures = reloadHotKeys()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshStatusItemTooltip),
            name: .myPasteSettingsDidChange,
            object: settings
        )
        _ = HistoryStore.shared
        pinBoard.restoreAll()
        if !settings.hasCompletedWelcome {
            settings.hasCompletedWelcome = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 700_000_000)
                self?.presentFirstRunPrompt()
            }
        }
        hasFinishedLaunching = true
        let queued = pendingURLs
        pendingURLs.removeAll()
        queued.forEach(performIncomingURL)
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let tracker = ConfirmedWriteTracker.shared
        let failures = tracker.failureCount
        if recording.phase == .countingDown || recording.isSelectingRegion { recording.stop() }
        let recordingNeedsFinish = recording.phase != .idle
        if !recordingNeedsFinish, !tracker.hasPending, !pinBoard.hasUnsavedPins, pinBoard.persist() { return .terminateNow }
        Task { @MainActor [weak self] in
            guard let self else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            // 先等录屏停流并写完 MP4（startCapture 途中也会等它落地后停掉），再确认其它写盘
            let recordingStopped = recordingNeedsFinish ? await self.recording.stopForTermination(timeout: 5) : true
            let finished = await tracker.waitUntilIdle(timeout: 8)
            let saved = self.pinBoard.persist()
            if recordingStopped, finished, !tracker.hasPending, tracker.failureCount == failures, saved, !self.pinBoard.hasUnsavedPins {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = !recordingStopped ? "录屏文件尚未写完" : (tracker.hasPending ? "仍有文件正在写入" : "有文件未能保存")
            alert.informativeText = !recordingStopped
                ? "录屏还没停流并写完文件。可以取消退出后手动停止录屏，或仍要退出（未写完的部分可能无法播放）。"
                : "现在退出可能丢失刚确认的贴图或保存。可以取消退出并检查保存结果，或仍要退出。"
            alert.addButton(withTitle: "取消退出")
            alert.addButton(withTitle: "仍要退出")
            NSApp.activate()
            let quitAnyway = alert.runModal() == .alertSecondButtonReturn
            NSApp.reply(toApplicationShouldTerminate: quitAnyway)
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        // 兜底停录：正常退出已在 applicationShouldTerminate 等到文件定稿
        recording.stop()
        pinBoard.persist()
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        preferencesController.showWindow()
        return true
    }

    private func handleIncomingURL(_ url: URL) {
        guard hasFinishedLaunching else {
            pendingURLs.append(url)
            return
        }
        performIncomingURL(url)
    }

    private func performIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "mypaste" else { return }
        let action = ExternalURLAction(host: url.host)
        // 无可见界面的敏感动作不能被任意本地进程静默触发
        if action.requiresConfirmation, !confirmExternal(action) { return }
        switch action {
        case .capture: captureRegion()
        case .colorPicker: openColorPicker()
        case .history: showHistory()
        case .settings: showPreferences()
        case .pin: pinClipboard()
        case .fullScreen:
            closeStatusMenus()
            // 外部触发只写剪贴板与历史库，不自动保存到用户目录
            captureController.captureFullScreen(autoSave: false)
        case .quit: NSApp.terminate(nil)
        case .unknown: break
        }
    }

    private func confirmExternal(_ action: ExternalURLAction) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = action.confirmationTitle
        alert.informativeText = action.confirmationDetail
        alert.addButton(withTitle: "允许")
        alert.addButton(withTitle: "取消")
        // 层级高于截图覆盖窗，避免模态循环被挡住却仍在运行
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func setupMainMenu() {
        NSApp.mainMenu = AppDelegate.makeMainMenu(target: self)
    }

    /// 主菜单构建。**internal** 便于回归测试枚举所有快捷键，
    /// 检查编辑器的组合键是否与主菜单撞车（菜单快捷键在事件进入第一响应者前就被消费）。
    /// `target` 传菜单项的响应者（AppDelegate 实例）；测试可传 nil。
    static func makeMainMenu(target: AnyObject?) -> NSMenu {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let about = NSMenuItem(title: "关于 MyPaste", action: #selector(showAbout), keyEquivalent: "")
        about.target = target
        appMenu.addItem(about)
        let prefs = NSMenuItem(title: "设置…", action: #selector(showPreferences), keyEquivalent: ",")
        prefs.target = target
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "隐藏 MyPaste", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        hideOthers.target = NSApp
        appMenu.addItem(hideOthers)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 MyPaste", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        appMenu.addItem(quit)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        let undo = NSMenuItem(title: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        undo.target = nil
        editMenu.addItem(undo)
        let redo = NSMenuItem(title: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        redo.target = nil
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        let cut = NSMenuItem(title: "剪切", action: NSSelectorFromString("cut:"), keyEquivalent: "x")
        cut.target = nil
        editMenu.addItem(cut)
        let copy = NSMenuItem(title: "复制", action: NSSelectorFromString("copy:"), keyEquivalent: "c")
        copy.target = nil
        editMenu.addItem(copy)
        let paste = NSMenuItem(title: "粘贴", action: NSSelectorFromString("paste:"), keyEquivalent: "v")
        paste.target = nil
        editMenu.addItem(paste)
        editMenu.addItem(.separator())
        let selectAll = NSMenuItem(title: "全选", action: NSSelectorFromString("selectAll:"), keyEquivalent: "a")
        selectAll.target = nil
        editMenu.addItem(selectAll)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        return mainMenu
    }

    private func setupStatusItem() {
        closeStatusMenus()
        if let old = statusItem {
            NSStatusBar.system.removeStatusItem(old)
            statusItem = nil
        }
        let theme = settings.interfaceTheme
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let presentation: StatusMenuPresentation
        if let button = item.button {
            button.image = MenuBarIcon.image(theme: theme)
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("MyPaste")
            button.toolTip = statusItemTooltip
            presentation = Self.configureStatusButton(
                button,
                theme: theme,
                popoverTarget: self,
                popoverAction: #selector(toggleStatusPopover(_:)),
                rightClickTarget: self,
                rightClickAction: #selector(statusItemRightClicked(_:))
            )
        } else {
            presentation = theme == .crosshair ? .nativeMenu : .customPopover
        }
        if presentation == .nativeMenu {
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
        } else {
            item.menu = nil
        }
        statusItem = item
        appliedStatusMenuTheme = theme
        applyAppIconThemeIfNeeded()
    }

    private func applyAppIconThemeIfNeeded() {
        let theme = settings.interfaceTheme
        guard appliedAppIconTheme != theme else { return }
        appliedAppIconTheme = theme
        NSApp.applicationIconImage = MenuBarIcon.appIconImage(theme: theme)
    }

    private var statusItemTooltip: String {
        "MyPaste · \(settings.captureShortcut.displayString) 截图 · \(settings.pinShortcut.displayString) 贴图"
    }

    @objc private func refreshStatusItemTooltip() {
        if appliedStatusMenuTheme != settings.interfaceTheme {
            setupStatusItem()
        } else {
            applyAppIconThemeIfNeeded()
        }
        refreshRecordingIndicator()
    }

    private var recordingTimer: Timer?
    private var recordingStartedAt: Date?

    private func applyRecordingPhase(_ phase: RecordingController.Phase) {
        recordingTimer?.invalidate()
        recordingTimer = nil
        recordingStartedAt = phase == .recording ? Date() : nil
        if phase == .recording {
            // common 模式：菜单展开期间计时也照常刷新
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                // 定时器挂在主 RunLoop 上，回调必然在主线程
                MainActor.assumeIsolated { self?.refreshRecordingIndicator() }
            }
            RunLoop.main.add(timer, forMode: .common)
            recordingTimer = timer
        }
        refreshRecordingIndicator()
    }

    private func refreshRecordingIndicator() {
        guard let item = statusItem, let button = item.button else { return }
        guard let startedAt = recordingStartedAt else {
            item.length = NSStatusItem.squareLength
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
            button.toolTip = statusItemTooltip
            return
        }
        let elapsed = Int(Date().timeIntervalSince(startedAt))
        item.length = NSStatusItem.variableLength
        button.imagePosition = .imageLeading
        button.attributedTitle = RecordingIndicator.attributedTitle(elapsedSeconds: elapsed)
        button.toolTip = "正在录屏 · \(RecordingDuration.text(seconds: elapsed))"
    }

    private func closeStatusMenus() {
        statusPopover?.close()
        statusPopover = nil
        statusItem?.menu?.cancelTracking()
    }

    enum StatusMenuPresentation: Equatable {
        case nativeMenu
        case customPopover
    }

    /// 按主题配置状态栏按钮的菜单交互：方案 B 走原生 NSMenu（清空自定义 target/action、不挂右键手势），
    /// 方案 A/C 走自绘 Popover（左键 action + 右键手势）。幂等清理旧的右键手势；不触碰 NSStatusItem 或 AppIcon。
    @discardableResult
    static func configureStatusButton(
        _ button: NSButton,
        theme: InterfaceTheme,
        popoverTarget: AnyObject,
        popoverAction: Selector,
        rightClickTarget: AnyObject,
        rightClickAction: Selector
    ) -> StatusMenuPresentation {
        for recognizer in button.gestureRecognizers {
            if let click = recognizer as? NSClickGestureRecognizer, click.buttonMask == 0x2 {
                button.removeGestureRecognizer(click)
            }
        }
        if theme == .crosshair {
            button.target = nil
            button.action = nil
            return .nativeMenu
        }
        button.target = popoverTarget
        button.action = popoverAction
        let rightClick = NSClickGestureRecognizer(target: rightClickTarget, action: rightClickAction)
        rightClick.buttonMask = 0x2
        button.addGestureRecognizer(rightClick)
        return .customPopover
    }

    @objc private func statusItemRightClicked(_ gesture: NSClickGestureRecognizer) {
        guard let button = gesture.view as? NSStatusBarButton else { return }
        toggleStatusPopover(button)
    }

    @objc private func toggleStatusPopover(_ sender: NSStatusBarButton) {
        if let popover = statusPopover, popover.isShown {
            popover.close()
            return
        }
        // NSPopover 的 transient 行为会先关掉面板再触发按钮 action：防止同一次点击立刻重开
        guard Date().timeIntervalSince(lastStatusPopoverClose) > 0.25 else { return }

        closeStatusMenus()
        let isStack = settings.interfaceTheme == .stack
        var captureItems: [StatusMenuItemModel] = [
            StatusMenuItemModel(id: "capture", title: "截图", symbol: "viewfinder", shortcut: settings.captureShortcut.displayString) { [weak self] in self?.captureRegion() },
            StatusMenuItemModel(id: "fullscreen", title: "全屏截图", symbol: "rectangle.dashed", shortcut: settings.fullScreenShortcut.displayString) { [weak self] in self?.captureFullScreen() },
        ]
        captureItems.append(contentsOf: recordingMenuModels())
        captureItems.append(contentsOf: [
            StatusMenuItemModel(id: "picker", title: "取色器", symbol: "eyedropper") { [weak self] in self?.openColorPicker() },
            StatusMenuItemModel(id: "delay", title: "截图倒计时", symbol: "timer", submenuKey: "delay"),
        ])
        let sections = [
            StatusMenuSectionModel(
                title: isStack ? "常用" : "截图与取色",
                items: captureItems
            ),
            StatusMenuSectionModel(
                title: "贴图",
                items: [
                    StatusMenuItemModel(id: "pin", title: "贴图剪贴板", symbol: "pin", shortcut: settings.pinShortcut.displayString) { [weak self] in self?.pinClipboard() },
                    StatusMenuItemModel(id: "pins", title: "贴图管理", symbol: "square.stack", submenuKey: "pins"),
                ]
            ),
            StatusMenuSectionModel(
                title: "其他",
                items: [
                    StatusMenuItemModel(id: "history", title: "历史记录…", symbol: "clock.arrow.circlepath") { [weak self] in self?.showHistory() },
                    StatusMenuItemModel(id: "prefs", title: "设置…", symbol: "gearshape", shortcut: "⌘,") { [weak self] in self?.showPreferences() },
                    StatusMenuItemModel(id: "about", title: "关于 MyPaste", symbol: "info.circle") { [weak self] in self?.showAbout() },
                ]
            ),
        ]
        let delayChildren = [("立即", 0), ("3 秒", 3), ("5 秒", 5)].map { title, seconds in
            StatusMenuItemModel(
                id: "delay_\(seconds)", title: title, symbol: "", isChecked: settings.captureDelaySeconds == seconds,
                isSubItem: true
            ) { [weak self] in self?.settings.captureDelaySeconds = seconds }
        }
        let pinChildren: [StatusMenuItemModel] = [
            StatusMenuItemModel(id: "pins_show", title: "显示全部贴图", symbol: "eye", isEnabled: pinBoard.count > 0, isSubItem: true) { [weak self] in self?.showAllPins() },
            StatusMenuItemModel(id: "pins_hide", title: "隐藏全部贴图", symbol: "eye.slash", isEnabled: pinBoard.visibleCount > 0, isSubItem: true) { [weak self] in self?.hideAllPins() },
            StatusMenuItemModel(id: "pins_close", title: "关闭全部贴图", symbol: "xmark.circle", isEnabled: pinBoard.count > 0, isSubItem: true) { [weak self] in self?.closeAllPins() },
        ]

        let granted = ScreenPermission.isGranted
        let (popover, panel) = StatusMenuPopoverFactory.makePopover(
            theme: settings.interfaceTheme,
            sections: sections,
            submenus: ["delay": delayChildren, "pins": pinChildren],
            footerStatusTitle: granted ? "屏幕录制权限：已开启" : "屏幕录制权限：未开启 · 去开启",
            footerStatusOK: granted,
            footerStatusAction: { [weak self] in self?.openPermissionSettings() },
            warningTitle: hotKeyFailures.isEmpty ? nil : "快捷键不可用：\(hotKeyFailures.joined(separator: "、"))",
            warningAction: { [weak self] in self?.showPreferences() },
            headerShortcutText: "\(settings.captureShortcut.displayString) 截图 · \(settings.pinShortcut.displayString) 贴图"
        )
        popover.delegate = self

        statusPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeFirstResponder(panel)
    }

    public func popoverDidClose(_ notification: Notification) {
        lastStatusPopoverClose = Date()
        if let popover = notification.object as? NSPopover {
            popover.contentViewController = nil
        }
        statusPopover = nil
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // 截图与取色：最高频动作放最上面
        addMenuItem(
            to: menu,
            title: "截图",
            symbol: "viewfinder",
            action: #selector(captureRegion),
            shortcut: settings.captureShortcut.displayString
        )
        addMenuItem(
            to: menu,
            title: "全屏截图",
            symbol: "rectangle.dashed",
            action: #selector(captureFullScreen),
            shortcut: settings.fullScreenShortcut.displayString
        )
        if isRecordingFlowActive {
            addMenuItem(
                to: menu,
                title: recording.phase == .recording ? "停止录屏" : "取消录屏",
                symbol: "stop.circle",
                action: #selector(stopRecordingFlow),
                shortcut: ""
            )
        } else {
            addMenuItem(
                to: menu,
                title: "框选录屏",
                symbol: "crop",
                action: #selector(toggleRegionRecording),
                shortcut: settings.recordShortcut.displayString
            )
            addMenuItem(
                to: menu,
                title: "全屏录屏",
                symbol: "record.circle",
                action: #selector(toggleRecording),
                shortcut: settings.fullRecordShortcut.displayString
            )
        }
        addMenuItem(to: menu, title: "取色器", symbol: "eyedropper", action: #selector(openColorPicker))
        let delayItem = NSMenuItem(title: "截图倒计时", action: nil, keyEquivalent: "")
        let delayMenu = NSMenu()
        for (title, seconds) in [("立即", 0), ("3 秒", 3), ("5 秒", 5)] {
            let item = NSMenuItem(title: title, action: #selector(setCaptureDelay(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
            item.state = settings.captureDelaySeconds == seconds ? .on : .off
            delayMenu.addItem(item)
        }
        delayItem.submenu = delayMenu
        delayItem.image = symbolImage("timer")
        menu.addItem(delayItem)
        menu.addItem(.separator())

        // 贴图
        addMenuItem(
            to: menu,
            title: "贴图剪贴板",
            symbol: "pin",
            action: #selector(pinClipboard),
            shortcut: settings.pinShortcut.displayString
        )
        let pinItem = NSMenuItem(title: "贴图管理", action: nil, keyEquivalent: "")
        let pinMenu = NSMenu()
        pinMenu.addItem(menuItem(title: "显示全部贴图", symbol: "eye", action: #selector(showAllPins), enabled: pinBoard.count > 0))
        pinMenu.addItem(menuItem(title: "隐藏全部贴图", symbol: "eye.slash", action: #selector(hideAllPins), enabled: pinBoard.visibleCount > 0))
        pinMenu.addItem(menuItem(title: "关闭全部贴图", symbol: "xmark.circle", action: #selector(closeAllPins), enabled: pinBoard.count > 0))
        pinItem.submenu = pinMenu
        pinItem.image = symbolImage("square.stack")
        menu.addItem(pinItem)
        menu.addItem(.separator())

        // 窗口与设置
        addMenuItem(to: menu, title: "历史记录…", symbol: "clock.arrow.circlepath", action: #selector(showHistory))
        addMenuItem(to: menu, title: "设置…", symbol: "gearshape", action: #selector(showPreferences))

        // 状态提示：权限与快捷键注册失败都属于「需要用户处理」的信息，紧跟设置项
        let permissionTitle = ScreenPermission.isGranted ? "屏幕录制权限：已开启" : "屏幕录制权限：未开启"
        let permissionItem = addMenuItem(
            to: menu,
            title: permissionTitle,
            symbol: ScreenPermission.isGranted ? "checkmark.shield" : "exclamationmark.shield",
            action: #selector(openPermissionSettings)
        )
        if !ScreenPermission.isGranted {
            permissionItem.attributedTitle = coloredTitle(permissionTitle, color: .systemOrange)
        }

        if !hotKeyFailures.isEmpty {
            let failures = NSMenuItem(
                title: "快捷键不可用：\(hotKeyFailures.joined(separator: "、"))",
                action: #selector(showPreferences),
                keyEquivalent: ""
            )
            failures.target = self
            failures.image = symbolImage("exclamationmark.triangle")
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: NSColor.systemOrange,
            ]
            failures.attributedTitle = NSAttributedString(string: failures.title, attributes: attributes)
            failures.toolTip = failures.title
            menu.addItem(failures)
        }

        menu.addItem(.separator())
        addMenuItem(to: menu, title: "关于 MyPaste", symbol: "info.circle", action: #selector(showAbout))
        let quit = NSMenuItem(title: "退出 MyPaste", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        quit.image = symbolImage("power")
        menu.addItem(quit)
    }

    @discardableResult
    private func addMenuItem(
        to menu: NSMenu,
        title: String,
        symbol: String,
        action: Selector,
        shortcut: String? = nil
    ) -> NSMenuItem {
        let item = menuItem(title: title, symbol: symbol, action: action)
        if let shortcut {
            // 快捷键用右对齐制表位固定在菜单右侧，符号与文字长度不同也不会错位
            item.attributedTitle = shortcutTitle(title, shortcut: shortcut)
        }
        menu.addItem(item)
        return item
    }

    /// 菜单项标题 + 右对齐快捷键（段落样式里放一个靠右的制表位）。
    private func shortcutTitle(_ title: String, shortcut: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 168, options: [:])]
        let attributed = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
        )
        attributed.append(NSAttributedString(
            string: "\t\(shortcut)",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
        ))
        return attributed
    }

    private func menuItem(title: String, symbol: String, action: Selector, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        item.image = symbolImage(symbol)
        return item
    }

    private func coloredTitle(_ title: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: color,
        ])
    }

    private func symbolImage(_ name: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }

    @discardableResult
    private func reloadHotKeys() -> [String] {
        hotKeyCenter.unregisterAll()
        var failures: [String] = []
        if hotKeyCenter.register(settings.captureShortcut, handler: { [weak self] in
            Task { @MainActor in self?.captureRegion() }
        }) == nil {
            failures.append("截图 \(settings.captureShortcut.displayString)")
        }
        if hotKeyCenter.register(settings.pinShortcut, handler: { [weak self] in
            Task { @MainActor in self?.pinClipboard() }
        }) == nil {
            failures.append("贴图 \(settings.pinShortcut.displayString)")
        }
        if hotKeyCenter.register(settings.fullScreenShortcut, handler: { [weak self] in
            Task { @MainActor in self?.captureFullScreen() }
        }) == nil {
            failures.append("全屏截图 \(settings.fullScreenShortcut.displayString)")
        }
        if hotKeyCenter.register(settings.recordShortcut, handler: { [weak self] in
            Task { @MainActor in self?.toggleRegionRecording() }
        }) == nil {
            failures.append("框选录屏 \(settings.recordShortcut.displayString)")
        }
        if hotKeyCenter.register(settings.fullRecordShortcut, handler: { [weak self] in
            Task { @MainActor in self?.toggleRecording() }
        }) == nil {
            failures.append("全屏录屏 \(settings.fullRecordShortcut.displayString)")
        }
        hotKeyFailures = failures
        if !failures.isEmpty {
            NSLog("MyPaste hotkey registration failed: %@", failures.joined(separator: ", "))
        }
        return failures
    }

    private func presentFirstRunPrompt() {
        let granted = ScreenPermission.isGranted
        let alert = NSAlert()
        alert.messageText = "MyPaste 已就绪"
        alert.informativeText = "按 \(settings.captureShortcut.displayString) 截图，按 \(settings.pinShortcut.displayString) 贴图。\n\n截图使用 macOS 原生 ScreenCaptureKit，需要“屏幕录制”权限。所有图片只保存在本机。"
        alert.addButton(withTitle: granted ? "开始使用" : "授予屏幕录制权限")
        alert.addButton(withTitle: "稍后")
        NSApp.activate()
        let response = alert.runModal()
        if response == .alertFirstButtonReturn, !granted {
            _ = ScreenPermission.request()
            if !ScreenPermission.isGranted {
                let followUp = NSAlert()
                followUp.messageText = "请在系统设置中授权"
                followUp.informativeText = "打开“系统设置 › 隐私与安全性 › 屏幕录制”，勾选 MyPaste 后重新启动应用。"
                followUp.addButton(withTitle: "打开系统设置")
                followUp.addButton(withTitle: "稍后")
                if followUp.runModal() == .alertFirstButtonReturn {
                    ScreenPermission.openSystemSettings()
                }
            }
        }
    }

    // MARK: - Actions

    @objc private func captureRegion() {
        closeStatusMenus()
        captureController.captureRegion()
    }

    @objc private func captureFullScreen() {
        closeStatusMenus()
        captureController.captureFullScreen()
    }

    @objc private func openColorPicker() {
        closeStatusMenus()
        captureController.openColorPicker()
    }

    @objc private func pinClipboard() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else { return }
        guard let content = PasteboardReader.read() else {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = "剪贴板里没有图片或文字"
            alert.informativeText = "复制一张图片、一段文字或一个颜色值，再按 \(settings.pinShortcut.displayString)。"
            // 截图覆盖窗是 .screenSaver。不抬高层级时，这个模态框会被盖住，但 runModal 仍在跑。
            alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            NSApp.activate()
            alert.runModal()
            return
        }
        let presented: PinWindowController?
        switch content {
        case let .image(image, logicalSize):
            let natural = logicalSize ?? CGSize(width: image.width, height: image.height)
            presented = pinBoard.present(
                image: image,
                at: nil,
                screen: screen,
                scale: max(1, screen.backingScaleFactor),
                originalText: nil,
                preferredSize: natural
            )
        case let .text(text):
            guard let card = ClipboardCard.make(from: text) else {
                NSSound.beep()
                return
            }
            presented = pinBoard.present(
                image: card.image,
                at: nil,
                screen: screen,
                scale: 2,
                originalText: text,
                preferredSize: card.displaySize
            )
        }
        if presented != nil, settings.playSound {
            NSSound(named: "Tink")?.play()
        }
    }

    @objc private func showHistory() {
        historyController.showWindow()
    }

    @objc private func showPreferences() {
        preferencesController.showWindow()
    }

    @objc private func showAllPins() {
        pinBoard.showAll()
    }

    @objc private func setCaptureDelay(_ sender: NSMenuItem) {
        settings.captureDelaySeconds = sender.tag
    }

    @objc private func hideAllPins() {
        pinBoard.hideAll()
    }

    @objc private func closeAllPins() {
        pinBoard.closeAll()
    }

    @objc private func openPermissionSettings() {
        ScreenPermission.openSystemSettings()
    }

    private var isRecordingFlowActive: Bool {
        recording.phase != .idle || recording.isSelectingRegion
    }

    private func recordingMenuModels() -> [StatusMenuItemModel] {
        if isRecordingFlowActive {
            return [
                StatusMenuItemModel(
                    id: "recordStop",
                    title: recording.phase == .recording ? "停止录屏" : "取消录屏",
                    symbol: "stop.circle",
                    shortcut: ""
                ) { [weak self] in self?.stopRecordingFlow() }
            ]
        }
        return [
            StatusMenuItemModel(
                id: "recordRegion",
                title: "框选录屏",
                symbol: "crop",
                shortcut: settings.recordShortcut.displayString
            ) { [weak self] in self?.toggleRegionRecording() },
            StatusMenuItemModel(
                id: "recordFull",
                title: "全屏录屏",
                symbol: "record.circle",
                shortcut: settings.fullRecordShortcut.displayString
            ) { [weak self] in self?.toggleRecording() },
        ]
    }

    @objc private func toggleRegionRecording() {
        closeStatusMenus()
        recording.toggleRegion()
    }

    @objc private func toggleRecording() {
        closeStatusMenus()
        recording.toggle()
    }

    @objc private func stopRecordingFlow() {
        closeStatusMenus()
        recording.stop()
    }

    @objc private func showAbout() {
        NSApp.activate()
        // 标准面板的图标、名称、版本都居中，credits 默认左对齐会贴着窗口左缘；这里统一居中
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 4
        let credits = NSAttributedString(
            string: "原生 macOS 截图与贴图工具\n按 \(settings.captureShortcut.displayString) 截图 · 按 \(settings.pinShortcut.displayString) 贴图\nScreenCaptureKit · AppKit · 本地处理",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "MyPaste",
            .applicationVersion: AppVersion.marketing,
            .version: AppVersion.build,
            .credits: credits,
        ])
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
