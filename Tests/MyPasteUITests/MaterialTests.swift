import AppKit
import MyPasteCore
import XCTest
@testable import MyPasteUI

final class MaterialTests: XCTestCase {
    private static let suite = "com.mypaste.tests.material"

    @MainActor
    func testGlassSettingDefaultsFalsePersistsAndBroadcasts() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        defaults.removePersistentDomain(forName: Self.suite)
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.glassEnabled, "玻璃材质默认关闭")

        var notifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: .myPasteSettingsDidChange,
            object: settings,
            queue: nil
        ) { _ in notifications += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        settings.glassEnabled = true
        XCTAssertTrue(settings.glassEnabled)
        XCTAssertTrue(AppSettings(defaults: defaults).glassEnabled, "开启状态写入后读回一致")
        XCTAssertEqual(notifications, 1, "写入应发出 .myPasteSettingsDidChange")

        settings.glassEnabled = false
        XCTAssertFalse(AppSettings(defaults: defaults).glassEnabled)
        XCTAssertEqual(notifications, 2)
    }

    func testUsesGlassHonorsSwitchAndAccessibilityFallback() {
        XCTAssertTrue(Material.usesGlass(glassEnabled: true, reduceTransparency: false, increaseContrast: false))
        XCTAssertFalse(Material.usesGlass(glassEnabled: false, reduceTransparency: false, increaseContrast: false))
        XCTAssertFalse(Material.usesGlass(glassEnabled: true, reduceTransparency: true, increaseContrast: false), "减少透明度开启时必须退回自绘")
        XCTAssertFalse(Material.usesGlass(glassEnabled: true, reduceTransparency: false, increaseContrast: true), "增加对比度开启时必须退回自绘")
        XCTAssertFalse(Material.usesGlass(glassEnabled: true, reduceTransparency: true, increaseContrast: true))
    }

    @MainActor
    func testPanelOffKeepsSelfDrawnAndOnWrapsContent() throws {
        let bar = EditorToolbarView()
        let off = Material.panel(content: bar, cornerRadius: 11, usesMaterial: false)
        XCTAssertTrue(off === bar, "关闭路径直接返回 content 自身，不加包装层")
        XCTAssertTrue(bar.drawsPanelBackground)
        XCTAssertTrue(bar.translatesAutoresizingMaskIntoConstraints)

        let on = Material.panel(content: bar, cornerRadius: 14, usesMaterial: true)
        XCTAssertFalse(on === bar, "开启路径返回包装后的材质面板")
        XCTAssertFalse(bar.drawsPanelBackground, "材质面板里的 content 不再画自己的底色与描边")
        XCTAssertTrue(bar.isDescendant(of: on))

        let effect = try XCTUnwrap(on.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        XCTAssertEqual(effect.material, .menu)
        XCTAssertEqual(effect.blendingMode, .withinWindow, "覆盖层内采样窗口内冻结画面，不能采桌面壁纸")
        XCTAssertEqual(effect.state, .active, "覆盖层非 key 窗口时材质仍保持 active 外观")
        XCTAssertEqual(effect.layer?.cornerRadius, 14)
        XCTAssertEqual(effect.layer?.masksToBounds, true, "材质按面板圆角裁切")
        XCTAssertEqual(on.layer?.masksToBounds, false, "外层不裁切以保留投影")
        XCTAssertGreaterThan(on.layer?.shadowOpacity ?? 0, 0, "材质面板保留浮层投影")
        XCTAssertEqual(bar.layer?.shadowOpacity ?? -1, 0, "content 不再叠自己的阴影")

        on.frame = NSRect(origin: .zero, size: bar.intrinsicContentSize)
        on.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.frame.width, on.bounds.width, accuracy: 0.5)
        XCTAssertEqual(bar.frame.height, on.bounds.height, accuracy: 0.5)

        let backToOff = Material.panel(content: bar, cornerRadius: 11, usesMaterial: false)
        XCTAssertTrue(backToOff === bar)
        XCTAssertTrue(bar.drawsPanelBackground)
        XCTAssertTrue(bar.translatesAutoresizingMaskIntoConstraints)
    }

    @MainActor
    func testPreferencesGlassSwitchWritesSetting() throws {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        defaults.removePersistentDomain(forName: Self.suite)
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        let settings = AppSettings(defaults: defaults)
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: PreferencesPage.system.rawValue))

        let toggle = try XCTUnwrap(
            root.descendants(of: NSSwitch.self).first { $0.accessibilityLabel() == "浮层玻璃材质" },
            "系统页应有独立的「浮层玻璃材质」开关与无障碍标签"
        )
        XCTAssertEqual(toggle.state, .off)

        toggle.performClick(nil)
        XCTAssertTrue(settings.glassEnabled)
        XCTAssertTrue(AppSettings(defaults: defaults).glassEnabled)

        toggle.performClick(nil)
        XCTAssertFalse(settings.glassEnabled)
        XCTAssertFalse(AppSettings(defaults: defaults).glassEnabled)
    }

    @MainActor
    func testCanvasSwitchesToolbarMaterialLiveAndKeepsFrame() throws {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        try XCTSkipIf(
            reduceTransparency || increaseContrast,
            "当前系统开启减少透明度或增加对比度，Material.usesGlass 按设计降级为自绘"
        )

        _ = NSApplication.shared
        let originalGlass = AppSettings.shared.glassEnabled
        defer { AppSettings.shared.glassEnabled = originalGlass }

        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(BitmapContext.make(width: 1600, height: 1200, colorSpace: space))
        let image = try XCTUnwrap(ctx.makeImage())
        let captured = CapturedScreen(screen: NSScreen.main ?? NSScreen.screens[0], image: image, scale: 2)
        let canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)

        AppSettings.shared.glassEnabled = false
        canvas.configureForSnapshot(
            selection: CGRect(x: 100, y: 120, width: 500, height: 320),
            annotations: [],
            tool: .rectangle,
            color: .red,
            lineWidth: 4
        )
        let bar = try XCTUnwrap(canvas.toolbar)
        XCTAssertTrue(canvas.toolbarContainer === bar)
        XCTAssertTrue(bar.drawsPanelBackground)
        XCTAssertTrue(bar.superview === canvas)
        let selfDrawnFrame = bar.frame

        // 开关打开：同一张工具栏 content 被材质面板接管，外框位置与尺寸不变
        AppSettings.shared.glassEnabled = true
        let container = try XCTUnwrap(canvas.toolbarContainer)
        XCTAssertFalse(container === bar, "开关打开后工具栏应切到材质面板包装")
        XCTAssertFalse(bar.drawsPanelBackground)
        XCTAssertTrue(bar.isDescendant(of: container))
        XCTAssertTrue(container.superview === canvas)
        XCTAssertEqual(container.frame.origin.x, selfDrawnFrame.origin.x, accuracy: 0.5)
        XCTAssertEqual(container.frame.origin.y, selfDrawnFrame.origin.y, accuracy: 0.5)
        XCTAssertEqual(container.frame.size.width, selfDrawnFrame.width, accuracy: 0.5)
        XCTAssertEqual(container.frame.size.height, selfDrawnFrame.height, accuracy: 0.5)

        // 再关掉：回到自绘原视图与原位置，无残留包装层
        AppSettings.shared.glassEnabled = false
        XCTAssertTrue(canvas.toolbarContainer === bar)
        XCTAssertTrue(bar.superview === canvas)
        XCTAssertTrue(bar.drawsPanelBackground)
        XCTAssertEqual(bar.frame.origin.x, selfDrawnFrame.origin.x, accuracy: 0.5)
        XCTAssertEqual(bar.frame.origin.y, selfDrawnFrame.origin.y, accuracy: 0.5)

        // 隐藏状态下切换开关，不能把工具栏意外点亮
        canvas.hideToolbar(animated: false)
        XCTAssertTrue(bar.isHidden)
        AppSettings.shared.glassEnabled = true
        XCTAssertEqual(canvas.toolbarContainer?.isHidden, true)
        canvas.showToolbar()
        XCTAssertEqual(canvas.toolbarContainer?.isHidden, false)
    }
}

extension MaterialTests {
    @MainActor
    func testThemeSwitchWhileMaterialMountedKeepsPanelGeometry() throws {
        try XCTSkipIf(
            NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        _ = NSApplication.shared
        let originalGlass = AppSettings.shared.glassEnabled
        let originalTheme = AppSettings.shared.toolbarTheme
        defer {
            AppSettings.shared.glassEnabled = originalGlass
            AppSettings.shared.toolbarTheme = originalTheme
        }

        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(BitmapContext.make(width: 1600, height: 1200, colorSpace: space))
        let image = try XCTUnwrap(ctx.makeImage())
        let captured = CapturedScreen(screen: NSScreen.main ?? NSScreen.screens[0], image: image, scale: 2)
        let canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)

        AppSettings.shared.toolbarTheme = .viewfinder
        AppSettings.shared.glassEnabled = true
        canvas.configureForSnapshot(
            selection: CGRect(x: 80, y: 100, width: 600, height: 360),
            annotations: [],
            tool: .rectangle,
            color: .red,
            lineWidth: 4
        )
        let bar = try XCTUnwrap(canvas.toolbar)
        let container = try XCTUnwrap(canvas.toolbarContainer)
        XCTAssertFalse(container === bar)
        let viewfinderWidth = bar.intrinsicContentSize.width

        AppSettings.shared.toolbarTheme = .stack
        let stackSize = bar.intrinsicContentSize
        let containerAfter = try XCTUnwrap(canvas.toolbarContainer)
        XCTAssertNotEqual(stackSize.width, viewfinderWidth, "前提：主题切换改变工具栏自然宽度")
        XCTAssertEqual(containerAfter.frame.width, stackSize.width, accuracy: 0.5, "主题切换后材质外框宽度必须跟随工具栏新内容宽度")
        XCTAssertEqual(containerAfter.frame.height, stackSize.height, accuracy: 0.5)
        let effect = try XCTUnwrap(containerAfter.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        XCTAssertEqual(effect.layer?.cornerRadius, UITheme.tokens(for: .stack).panelCornerRadius)
    }
}
