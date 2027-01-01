import AppKit
import Carbon
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class ThemeAxesTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "com.mypaste.tests.themeAxes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    func testLegacyThemeMigratesAndAxesPersistIndependently() throws {
        let (freshDefaults, freshSuite) = try makeIsolatedDefaults()
        defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
        let fresh = AppSettings(defaults: freshDefaults)
        XCTAssertEqual(fresh.menuBarTheme, .viewfinder)
        XCTAssertEqual(fresh.settingsTheme, .viewfinder)
        XCTAssertEqual(fresh.toolbarTheme, .viewfinder)

        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("crosshair", forKey: "com.mypaste.interfaceTheme")
        defaults.set(InterfaceTheme.stack.rawValue, forKey: "com.mypaste.toolbarTheme")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.menuBarTheme, .crosshair, "旧 interfaceTheme 迁移到未设置过的菜单栏轴")
        XCTAssertEqual(settings.settingsTheme, .crosshair, "旧 interfaceTheme 迁移到未设置过的设置界面轴")
        XCTAssertEqual(settings.toolbarTheme, .stack, "已写入的新轴键不得被迁移覆盖")

        settings.menuBarTheme = .stack
        let reread = AppSettings(defaults: defaults)
        XCTAssertEqual(reread.menuBarTheme, .stack)
        XCTAssertEqual(reread.settingsTheme, .crosshair)
        XCTAssertEqual(reread.toolbarTheme, .stack)
    }

    func testToolbarRebuildsOnlyWhenToolbarThemeChanges() {
        let shared = AppSettings.shared
        let originals = (shared.menuBarTheme, shared.settingsTheme, shared.toolbarTheme)
        defer {
            shared.menuBarTheme = originals.0
            shared.settingsTheme = originals.1
            shared.toolbarTheme = originals.2
        }
        shared.toolbarTheme = .viewfinder
        shared.menuBarTheme = .viewfinder
        shared.settingsTheme = .viewfinder

        let toolbar = EditorToolbarView()
        toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
        toolbar.layoutSubtreeIfNeeded()
        let idsBefore = Set(toolbar.descendants(of: ToolbarButton.self).map { ObjectIdentifier($0) })
        XCTAssertFalse(idsBefore.isEmpty)

        shared.menuBarTheme = .stack
        shared.settingsTheme = .crosshair
        let idsAfterOtherAxes = Set(toolbar.descendants(of: ToolbarButton.self).map { ObjectIdentifier($0) })
        XCTAssertEqual(idsAfterOtherAxes, idsBefore, "切换菜单栏或设置皮肤不得让截图工具栏无谓重建")

        shared.toolbarTheme = .crosshair
        let idsAfterToolbar = Set(toolbar.descendants(of: ToolbarButton.self).map { ObjectIdentifier($0) })
        XCTAssertNotEqual(idsAfterToolbar, idsBefore, "切换工具栏主题必须原地重建工具栏")
    }

    func testMenuBarIconDefaultUsesMenuBarTheme() {
        let shared = AppSettings.shared
        let original = shared.menuBarTheme
        defer { shared.menuBarTheme = original }

        shared.menuBarTheme = .crosshair
        let crosshairTiff = MenuBarIcon.image(theme: .crosshair).tiffRepresentation
        XCTAssertEqual(MenuBarIcon.image().tiffRepresentation, crosshairTiff)
        shared.menuBarTheme = .stack
        let stackTiff = MenuBarIcon.image(theme: .stack).tiffRepresentation
        XCTAssertEqual(MenuBarIcon.image().tiffRepresentation, stackTiff)
        XCTAssertNotEqual(crosshairTiff, stackTiff)
    }

    func testThreeThemePickersAreIndependentAndSettingsSkinRebuildsLive() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        defer { controller.window?.close() }

        _ = controller.makeSnapshotContentView(pageIndex: PreferencesPage.system.rawValue)
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(controller.splitViewController)
        guard let initialContent = window.contentView else { return XCTFail("窗口无 contentView") }

        let glassSwitch = try XCTUnwrap(initialContent.descendants(of: NSSwitch.self).first { $0.accessibilityLabel() == "浮层玻璃材质" })
        glassSwitch.performClick(nil)
        XCTAssertTrue(settings.glassEnabled)

        func findCard(_ label: String) -> NSView? {
            func search(_ view: NSView) -> NSView? {
                if view.accessibilityLabel() == label { return view }
                for sub in view.subviews {
                    if let hit = search(sub) { return hit }
                }
                return nil
            }
            guard let live = window.contentView else { return nil }
            return search(live)
        }

        func clickCard(_ label: String) throws {
            let card = try XCTUnwrap(findCard(label), "找不到主题卡片：\(label)")
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            card.mouseUp(with: event)
        }

        XCTAssertNotNil(findCard("菜单栏样式 方案 A · 取景框"))
        XCTAssertNotNil(findCard("设置界面样式 方案 A · 取景框"))
        XCTAssertNotNil(findCard("截图工具栏样式 方案 A · 取景框"))

        try clickCard("截图工具栏样式 方案 C · 叠层卡片")
        XCTAssertEqual(settings.toolbarTheme, .stack)
        XCTAssertEqual(settings.menuBarTheme, .viewfinder)
        XCTAssertEqual(settings.settingsTheme, .viewfinder)

        try clickCard("菜单栏样式 方案 B · 十字准星")
        XCTAssertEqual(settings.menuBarTheme, .crosshair)
        XCTAssertEqual(settings.toolbarTheme, .stack)
        XCTAssertEqual(settings.settingsTheme, .viewfinder)

        let oldSidebarRoot = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        let oldNavLabel = try XCTUnwrap(oldSidebarRoot.descendants(of: NSTextField.self).first { $0.stringValue == "系统" })
        let oldColor = try XCTUnwrap(oldNavLabel.textColor?.usingColorSpace(.sRGB))
        XCTAssertEqual(oldNavLabel.superview?.layer?.cornerRadius ?? 0, PrefsTheme.tokens(for: .viewfinder).navItemCornerRadius, accuracy: 0.01)

        try clickCard("设置界面样式 方案 B · 十字准星")
        XCTAssertEqual(settings.settingsTheme, .crosshair)
        XCTAssertEqual(settings.menuBarTheme, .crosshair)
        XCTAssertEqual(settings.toolbarTheme, .stack)
        XCTAssertTrue(controller.window === window, "切设置皮肤必须原地刷新同一个窗口实例")
        XCTAssertEqual(controller.window?.title, "MyPaste 设置 · 系统", "切设置皮肤后停留在当前页")
        XCTAssertEqual(split.splitViewItems.count, 2)
        let liveContent = try XCTUnwrap(window.contentView)
        XCTAssertFalse(oldSidebarRoot.isDescendant(of: liveContent), "旧侧栏应从窗口视图树移除")
        let newSidebarRoot = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        XCTAssertFalse(newSidebarRoot === oldSidebarRoot, "设置皮肤切换应换装侧栏与内容视图")
        let newNavLabel = try XCTUnwrap(newSidebarRoot.descendants(of: NSTextField.self).first { $0.stringValue == "系统" })
        let expectedTokensB = PrefsTheme.tokens(for: .crosshair)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            XCTAssertEqual(
                newNavLabel.textColor?.usingColorSpace(.sRGB)?.redComponent ?? -1,
                expectedTokensB.navSelectedText.usingColorSpace(.sRGB)?.redComponent ?? -2,
                accuracy: 0.01
            )
        }
        XCTAssertNotEqual(
            try XCTUnwrap(newNavLabel.textColor?.usingColorSpace(.sRGB)).redComponent,
            oldColor.redComponent,
            accuracy: 0.05,
            "B 皮肤选中导航应为反白字而非 A 深青字"
        )
        XCTAssertEqual(newNavLabel.superview?.layer?.cornerRadius ?? 0, expectedTokensB.navItemCornerRadius, accuracy: 0.01)
        let rebuiltGlass = try XCTUnwrap(liveContent.descendants(of: NSSwitch.self).first { $0.accessibilityLabel() == "浮层玻璃材质" })
        XCTAssertEqual(rebuiltGlass.state, .on, "换肤重建后普通开关状态必须从设置同步回来")

        try clickCard("设置界面样式 方案 C · 叠层卡片")
        let cNavLabel = try XCTUnwrap(split.splitViewItems.first?.viewController.view.descendants(of: NSTextField.self).first { $0.stringValue == "系统" })
        XCTAssertEqual(cNavLabel.superview?.layer?.cornerRadius ?? 0, PrefsTheme.tokens(for: .stack).navItemCornerRadius, accuracy: 0.01)
        XCTAssertTrue(controller.window === window)
    }

    func testSettingsSkinTokensMeetContrastInLightAndDark() {
        func linear(_ v: CGFloat) -> CGFloat {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        func luminance(_ c: NSColor) -> CGFloat {
            let s = c.usingColorSpace(.sRGB) ?? c
            return 0.2126 * linear(s.redComponent) + 0.7152 * linear(s.greenComponent) + 0.0722 * linear(s.blueComponent)
        }
        func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
            let l1 = luminance(a), l2 = luminance(b)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
        func composite(_ fg: NSColor, over bg: NSColor) -> NSColor {
            let c = fg.usingColorSpace(.sRGB) ?? fg
            let a = c.alphaComponent
            return NSColor(
                srgbRed: c.redComponent * a + bg.redComponent * (1 - a),
                green: c.greenComponent * a + bg.greenComponent * (1 - a),
                blue: c.blueComponent * a + bg.blueComponent * (1 - a),
                alpha: 1
            )
        }

        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                let winBg = PrefsTheme.windowBackground.usingColorSpace(.sRGB) ?? PrefsTheme.windowBackground
                let cardBg = PrefsTheme.cardBackground.usingColorSpace(.sRGB) ?? PrefsTheme.cardBackground
                for theme in InterfaceTheme.allCases {
                    let t = PrefsTheme.tokens(for: theme)
                    let navBg = composite(t.navSelectedFill, over: winBg)
                    XCTAssertGreaterThanOrEqual(contrast(t.navSelectedText, navBg), 4.5, "\(name) \(theme) 侧栏选中文字对比度不足")
                    XCTAssertGreaterThanOrEqual(contrast(t.accent, winBg), 3.0, "\(name) \(theme) 图形 accent 对页面底非文字对比度需 ≥3")
                    XCTAssertGreaterThanOrEqual(contrast(t.accentText, winBg), 4.5, "\(name) \(theme) accentText 对页面底对比度不足")
                    XCTAssertGreaterThanOrEqual(contrast(t.accentText, cardBg), 4.5, "\(name) \(theme) accentText 对卡片底对比度不足")
                    let tagBg = composite(t.accentSoft, over: cardBg)
                    XCTAssertGreaterThanOrEqual(contrast(t.accentText, tagBg), 4.5, "\(name) \(theme) 标签文字对浅底色对比度不足")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(contrast(NSColor.white, PrefsTheme.recordingFill), 4.5, "录制态白字在固定深青底上必须 ≥4.5")
    }

    private func findCardView(_ label: String, in view: NSView) -> NSView? {
        if view.accessibilityLabel() == label { return view }
        for sub in view.subviews {
            if let hit = findCardView(label, in: sub) { return hit }
        }
        return nil
    }

    private func cardIsSelectedFlag(_ card: NSView) -> Bool? {
        Mirror(reflecting: card).children.first { $0.label == "isSelected" }?.value as? Bool
    }

    private func renderCardLeftStrip(_ card: NSView) -> (pixelsWide: Int, pixelsHigh: Int, bytesPerRow: Int, data: UnsafeMutablePointer<UInt8>)? {
        let scale: CGFloat = 2
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(card.bounds.width * scale),
            pixelsHigh: Int(card.bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = card.bounds.size
        card.cacheDisplay(in: card.bounds, to: rep)
        guard let base = rep.bitmapData else { return nil }
        let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: rep.bytesPerRow * rep.pixelsHigh)
        copy.initialize(from: base, count: rep.bytesPerRow * rep.pixelsHigh)
        return (rep.pixelsWide, rep.pixelsHigh, rep.bytesPerRow, copy)
    }

    /// 内层焦点环采样带 x = 5..<8 px（2.5–4pt），避开外侧选中描边（外沿 0–1.8pt）。
    private func innerFocusBandMetrics(_ card: NSView) -> (coloredCount: Int, selectionGreenCount: Int, peakColor: NSColor?) {
        guard let buf = renderCardLeftStrip(card) else { return (-1, -1, nil) }
        defer { buf.data.deallocate() }
        var colored = 0, green = 0
        var peakSpread = -1
        var peak: NSColor? = nil
        for y in 24..<56 {
            for x in 5..<8 {
                let p = y * buf.bytesPerRow + x * 4
                let r = Int(buf.data[p]), g = Int(buf.data[p + 1]), b = Int(buf.data[p + 2])
                let spread = max(r, g, b) - min(r, g, b)
                if spread > 20 { colored += 1 }
                if r < 120 && g > r + 20 && abs(g - b) < 20 { green += 1 }
                if spread > peakSpread {
                    peakSpread = spread
                    peak = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
                }
            }
        }
        return (colored, green, peak)
    }

    private func mouseClickOnView(_ card: NSView, in window: NSWindow) throws {
        let loc = card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: loc, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        let up = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: loc, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0
        ))
        card.mouseDown(with: down)
        card.mouseUp(with: up)
    }

    func testThemeCardFocusRingIsDistinctFromSelectionAndHiddenAfterMouseClick() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        defer { controller.window?.close() }

        _ = controller.makeSnapshotContentView(pageIndex: PreferencesPage.system.rawValue)
        let window = try XCTUnwrap(controller.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        window.layoutIfNeeded()
        guard let root = window.contentView else { return XCTFail("无 contentView") }
        root.layoutSubtreeIfNeeded()

        let cardA = try XCTUnwrap(findCardView("菜单栏样式 方案 A · 取景框", in: root))
        let cardC = try XCTUnwrap(findCardView("菜单栏样式 方案 C · 叠层卡片", in: root))

        // 1. 鼠标点卡只更新选中态，不叠加内层键盘焦点环
        try mouseClickOnView(cardC, in: window)
        XCTAssertEqual(settings.menuBarTheme, .stack)
        XCTAssertEqual(cardIsSelectedFlag(cardC), true)
        XCTAssertEqual(innerFocusBandMetrics(cardC).coloredCount, 0, "鼠标点击选中 C 卡后不应在卡片内再叠一圈焦点环")

        try mouseClickOnView(cardA, in: window)
        XCTAssertEqual(settings.menuBarTheme, .viewfinder)
        XCTAssertEqual(cardIsSelectedFlag(cardC), false)
        XCTAssertEqual(innerFocusBandMetrics(cardC).coloredCount, 0, "切走后 C 卡内不应残留焦点环")
        XCTAssertEqual(innerFocusBandMetrics(cardA).coloredCount, 0, "鼠标点击选中 A 卡同样只画选中描边")

        // 2. 键盘 / Tab 焦点落在未选中卡上必须可见，且用系统焦点色而不是选中色
        XCTAssertTrue(window.makeFirstResponder(cardC))
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let keyboardFocus = innerFocusBandMetrics(cardC)
        XCTAssertEqual(cardIsSelectedFlag(cardC), false, "键盘焦点移到 C 不等于选中 C")
        XCTAssertGreaterThan(keyboardFocus.coloredCount, 0, "键盘焦点必须有可见焦点环")
        if let peak = keyboardFocus.peakColor?.usingColorSpace(.sRGB) {
            let sys = NSColor.controlAccentColor.usingColorSpace(.sRGB)!
            let dr = abs(peak.redComponent - sys.redComponent)
            let dg = abs(peak.greenComponent - sys.greenComponent)
            let db = abs(peak.blueComponent - sys.blueComponent)
            XCTAssertLessThan(max(dr, max(dg, db)), 0.2, "焦点环应使用系统 controlAccentColor 与选中令牌色区分")
        }

        // 3. 焦点仍在 A 上而通过辅助功能动作选中 C（复现用户截图 A 灰底带绿环、C 选中的形态）
        XCTAssertTrue(window.makeFirstResponder(cardA))
        XCTAssertTrue(cardC.accessibilityPerformPress())
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        XCTAssertEqual(settings.menuBarTheme, .stack)
        XCTAssertEqual(cardIsSelectedFlag(cardA), false)
        XCTAssertEqual(cardIsSelectedFlag(cardC), true)
        XCTAssertEqual(innerFocusBandMetrics(cardA).selectionGreenCount, 0, "未选中 A 卡即使持有焦点也不能画出与选中同色的深青环")
    }

    func testHotkeysPageContainsAndEditsAllFiveGlobalShortcuts() throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        defer { controller.window?.close() }

        let hotkeyRoot = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: PreferencesPage.hotkeys.rawValue))
        let hotkeyPage = try XCTUnwrap(hotkeyRoot.descendants(of: NSScrollView.self).first { !$0.isHidden })
        let recorders = hotkeyPage.descendants(of: ShortcutRecorderButton.self)
        XCTAssertEqual(recorders.count, 5, "快捷键页应列出全部 5 个全局快捷键，包含框选录屏与全屏录屏")

        func recorder(_ label: String) -> ShortcutRecorderButton? {
            recorders.first { $0.accessibilityLabel() == label }
        }
        let recordBtn = try XCTUnwrap(recorder("录制框选录屏快捷键"))
        let fullRecordBtn = try XCTUnwrap(recorder("录制全屏录屏快捷键"))
        XCTAssertTrue(controller.recordRecorder === recordBtn, "控制器持有的框选录屏按钮应指向快捷键页实例")
        XCTAssertTrue(controller.fullRecordRecorder === fullRecordBtn, "控制器持有的全屏录屏按钮应指向快捷键页实例")

        let custom = Shortcut(keyCode: 40, modifiers: UInt32(cmdKey))
        recordBtn.onRecord?(custom)
        XCTAssertEqual(settings.recordShortcut, custom)
        XCTAssertEqual(recordBtn.title, custom.displayString)

        fullRecordBtn.onRecord?(custom)
        XCTAssertEqual(settings.fullRecordShortcut, .fullRecord, "与框选录屏撞键应拒绝写入")
        let warningShown = hotkeyPage.descendants(of: NSTextField.self).contains {
            $0.stringValue.contains("已经被 MyPaste 的其他功能占用")
        } || hotkeyRoot.descendants(of: NSTextField.self).contains {
            $0.stringValue.contains("已经被 MyPaste 的其他功能占用")
        }
        XCTAssertTrue(warningShown, "撞键拒绝后快捷键页应显示冲突提示")

        let customFull = Shortcut(keyCode: 42, modifiers: UInt32(cmdKey))
        fullRecordBtn.onRecord?(customFull)
        XCTAssertEqual(settings.fullRecordShortcut, customFull)

        let usageRoot = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: PreferencesPage.usage.rawValue))
        let grids = usageRoot.descendants(of: UsageGridView.self)
        let globalGrid = try XCTUnwrap(grids.first { $0.pairs.first?.labelText == "区域截图" })
        let recordPair = try XCTUnwrap(globalGrid.pairs.first { $0.labelText == "框选 / 停止录屏" })
        XCTAssertEqual(recordPair.keyText, custom.displayString, "改完快捷键后使用说明必须同步")

        let recordingRoot = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: PreferencesPage.recording.rawValue))
        let recordingPage = try XCTUnwrap(recordingRoot.descendants(of: NSScrollView.self).first { !$0.isHidden })
        XCTAssertTrue(recordingPage.descendants(of: ShortcutRecorderButton.self).isEmpty, "录屏页不再重复放快捷键录制按钮，统一在快捷键页修改")
        XCTAssertFalse(recordingPage.descendants(of: NSPopUpButton.self).isEmpty, "录屏参数弹窗仍在录屏页保留")

        let resetButton = try XCTUnwrap(hotkeyPage.descendants(of: NSButton.self).first { $0.title == "恢复默认快捷键" })
        resetButton.performClick(nil)
        XCTAssertEqual(settings.captureShortcut, .capture)
        XCTAssertEqual(settings.pinShortcut, .pin)
        XCTAssertEqual(settings.fullScreenShortcut, .fullScreen)
        XCTAssertEqual(settings.recordShortcut, .record)
        XCTAssertEqual(settings.fullRecordShortcut, .fullRecord)
        XCTAssertEqual(recordBtn.title, Shortcut.record.displayString)
        XCTAssertEqual(fullRecordBtn.title, Shortcut.fullRecord.displayString)
    }
}
