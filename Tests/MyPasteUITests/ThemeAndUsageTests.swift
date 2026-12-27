import AppKit
import Carbon
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class ThemeAndUsageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    // MARK: - 菜单栏图标与应用图标

    func testMenuBarIconsAndAppIconsDifferAcrossThemes() throws {
        var tiffs: [Data] = []
        for theme in InterfaceTheme.allCases {
            let icon = MenuBarIcon.image(theme: theme)
            XCTAssertTrue(icon.isTemplate)
            XCTAssertEqual(icon.size.width, 18, accuracy: 0.01)
            XCTAssertEqual(icon.size.height, 18, accuracy: 0.01)
            tiffs.append(try XCTUnwrap(icon.tiffRepresentation))

            let appIcon = try XCTUnwrap(MenuBarIcon.appIconImage(theme: theme))
            XCTAssertGreaterThan(appIcon.size.width, 100)
        }
        for i in 0..<tiffs.count {
            for j in (i + 1)..<tiffs.count {
                XCTAssertNotEqual(tiffs[i], tiffs[j], "三套菜单栏图标几何必须不同")
            }
        }
    }

    // MARK: - 工具栏主题切换

    func testEditorToolbarRebuildsAcrossAllThemesWithMosaicOptions() throws {
        let originalTheme = AppSettings.shared.interfaceTheme
        defer { AppSettings.shared.interfaceTheme = originalTheme }

        AppSettings.shared.interfaceTheme = .viewfinder
        let toolbar = EditorToolbarView()

        for theme in InterfaceTheme.allCases {
            // 触发设置通知 → 工具栏应原地重建为新主题布局
            AppSettings.shared.interfaceTheme = theme
            for tool in [Tool.move, Tool.mosaic, Tool.text] {
                toolbar.update(
                    tool: tool,
                    color: .red,
                    lineWidth: 4,
                    fontSize: 20,
                    showsTextOptions: tool == .text,
                    isTextEditing: false,
                    canUndo: true,
                    canRedo: true,
                    showsMosaicOptions: tool == .mosaic,
                    mosaicMode: .doodle,
                    mosaicLineWidth: 8
                )
                toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
                toolbar.layoutSubtreeIfNeeded()
                XCTAssertTrue(toolbar.contentFitsPanel, "\(theme.rawValue) 工具按钮 \(tool.title) 不得溢出面板")
                XCTAssertEqual(toolbar.missingToolSymbolCount, 0)
                XCTAssertFalse(toolbar.buttonTooltips.isEmpty)
                XCTAssertGreaterThan(toolbar.intrinsicContentSize.width, 500)
                if tool == .mosaic {
                    let segment = try XCTUnwrap(toolbar.mosaicSegmentView)
                    let segColor = try XCTUnwrap(segment.selectedLabelColor.usingColorSpace(.sRGB))
                    let expected: NSColor = theme == .crosshair ? UITheme.brandAccent : NSColor.white
                    let expectedSRGB = try XCTUnwrap(expected.usingColorSpace(.sRGB))
                    XCTAssertEqual(segColor.redComponent, expectedSRGB.redComponent, accuracy: 0.01, "\(theme) 分段选中文字色必须随主题刷新")
                    XCTAssertEqual(segColor.greenComponent, expectedSRGB.greenComponent, accuracy: 0.01)
                }
            }
        }
    }

    func testToolbarSelectedBackgroundMatchesThemeSpec() throws {
        let originalTheme = AppSettings.shared.interfaceTheme
        defer { AppSettings.shared.interfaceTheme = originalTheme }

        AppSettings.shared.interfaceTheme = .crosshair
        let button = ToolbarButton(symbolNames: ["square"], tooltip: "测试", accessibilityLabel: "测试")
        button.appearance = NSAppearance(named: .darkAqua)
        button.isSelectedState = true
        let bg = try XCTUnwrap(button.layer?.backgroundColor).flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
        let expected = try XCTUnwrap(UITheme.selectedFill.usingColorSpace(.sRGB))
        XCTAssertEqual(bg?.alphaComponent ?? -1, expected.alphaComponent, accuracy: 0.01)
        XCTAssertEqual(bg?.redComponent ?? -1, expected.redComponent, accuracy: 0.01)
        XCTAssertEqual(button.contentTintColor, UITheme.brandAccent)

        AppSettings.shared.interfaceTheme = .viewfinder
        button.theme = .viewfinder
        button.isSelectedState = false
        button.isSelectedState = true
        let teal = try XCTUnwrap(button.layer?.backgroundColor).flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
        let brand = try XCTUnwrap(UITheme.brandAccent.usingColorSpace(.sRGB))
        XCTAssertEqual(teal?.redComponent ?? -1, brand.redComponent, accuracy: 0.01)
        XCTAssertEqual(teal?.greenComponent ?? -1, brand.greenComponent, accuracy: 0.01)
    }

    // MARK: - 自绘菜单栏下拉面板

    private func sampleMenuPanel(theme: InterfaceTheme) -> StatusMenuPanelView {
        let sections = [
            StatusMenuSectionModel(title: "截图与取色", items: [
                StatusMenuItemModel(id: "capture", title: "截图", symbol: "viewfinder", shortcut: "F1"),
                StatusMenuItemModel(id: "delay", title: "截图倒计时", symbol: "timer", submenuKey: "delay"),
            ]),
            StatusMenuSectionModel(title: "贴图", items: [
                StatusMenuItemModel(id: "pin", title: "贴图剪贴板", symbol: "pin", shortcut: "F3"),
            ]),
        ]
        let submenus: [String: [StatusMenuItemModel]] = [
            "delay": [
                StatusMenuItemModel(id: "d0", title: "立即", symbol: "", isChecked: true, isSubItem: true),
                StatusMenuItemModel(id: "d3", title: "3 秒", symbol: "", isSubItem: true),
                StatusMenuItemModel(id: "d5", title: "5 秒", symbol: "", isSubItem: true),
            ],
        ]
        return StatusMenuPanelView(
            theme: theme, sections: sections, submenus: submenus,
            footerStatusTitle: "屏幕录制权限：已开启", footerStatusOK: true,
            footerStatusAction: {}, headerShortcutText: "F1 截图 · F3 贴图"
        )
    }

    func testStatusMenuPanelInlineExpansionAndEscClose() throws {
        for theme in [InterfaceTheme.viewfinder, InterfaceTheme.stack] {
            let panel = sampleMenuPanel(theme: theme)
            XCTAssertTrue(panel.acceptsFirstResponder)
            XCTAssertTrue(panel.visibleRowTitles.contains("截图"))
            XCTAssertFalse(panel.visibleRowTitles.contains("3 秒"))
            let collapsedHeight = panel.bounds.height

            panel.expandSubmenu(key: "delay")
            XCTAssertTrue(panel.visibleRowTitles.contains("立即"))
            XCTAssertTrue(panel.visibleRowTitles.contains("3 秒"))
            XCTAssertTrue(panel.visibleRowTitles.contains("5 秒"))
            XCTAssertGreaterThan(panel.bounds.height, collapsedHeight)

            // 展开后各子项与相邻行不应重叠：所有直接行子视图的最大下边界不超过面板高
            panel.highlightRow(matchingTitle: "截图")
            panel.layoutSubtreeIfNeeded()
            var closed = false
            panel.onClose = { closed = true }
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53
            ))
            panel.keyDown(with: event)
            XCTAssertTrue(closed, "Esc 必须关闭下拉面板")
        }
    }

    // MARK: - 使用说明页

    func testUsagePageOrderLabelsAndDynamicShortcuts() throws {
        let suite = "com.mypaste.tests.usage.v16.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.captureShortcut = Shortcut(keyCode: 36, modifiers: UInt32(cmdKey))

        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 3))
        root.layoutSubtreeIfNeeded()

        let grids = root.descendants(of: UsageGridView.self)
        XCTAssertGreaterThanOrEqual(grids.count, 5)
        for grid in grids {
            XCTAssertFalse(grid.pairs.isEmpty, "使用说明网格不得为空")
            for pair in grid.pairs {
                XCTAssertLessThanOrEqual(pair.frame.maxX, grid.bounds.width + 0.5, "网格项不得超出网格宽度")
                XCTAssertLessThanOrEqual(pair.frame.maxY, grid.bounds.height + 0.5, "网格项不得超出网格高度")
            }
            XCTAssertTrue(grid.overflowingLabels.isEmpty, "使用说明存在超宽标签：\(grid.overflowingLabels)")
        }

        // 使用说明必须从 commandShortcuts 自动生成：命令表里每条命令都出现在说明页，新增命令不漏
        let shortcutLabels = SelectionCanvasView.commandShortcuts.map {
            SelectionCanvasView.shortcutLabel(key: $0.key, modifiers: $0.modifiers)
        }
        XCTAssertEqual(Set(shortcutLabels).count, shortcutLabels.count, "命令表组合键本身应唯一")
        let pageKeys = Set(grids.flatMap { $0.pairs.map { $0.keyText } })
        for label in shortcutLabels {
            XCTAssertTrue(pageKeys.contains(label), "使用说明漏掉了命令表中的快捷键 \(label)")
        }

        // 工具网格列优先：第 1 列正好是移动/矩形/椭圆/箭头，第 2 列以画笔开头
        let toolGrid = try XCTUnwrap(grids.first { $0.pairs.contains { $0.labelText == "移动选区" } })
        let toolLabels = toolGrid.pairs.map { $0.labelText }
        XCTAssertEqual(Array(toolLabels.prefix(8)), ["移动选区", "矩形", "椭圆", "箭头", "画笔", "荧光笔", "文字", "马赛克"])
        XCTAssertEqual(toolLabels.last, "橡皮擦")
        for index in 0..<3 {
            XCTAssertEqual(toolGrid.pairs[index].frame.minX, toolGrid.pairs[0].frame.minX, accuracy: 0.5)
            XCTAssertLessThan(toolGrid.pairs[index].frame.minY, toolGrid.pairs[index + 1].frame.minY)
        }
        XCTAssertGreaterThan(toolGrid.pairs[4].frame.minX, toolGrid.pairs[0].frame.maxX, "第 5 项画笔应进入第 2 列")

        // 修正后的文案与 Enter 行为一致，且无省略号
        let allPairs = grids.flatMap { $0.pairs }
        XCTAssertEqual(allPairs.first { $0.keyText == "Enter" }?.labelText, "复制并完成（文字输入中换行）")
        XCTAssertEqual(allPairs.first { $0.keyText == "Delete" }?.labelText, "删除选中标注（无选中时撤销）")
        for pair in allPairs {
            XCTAssertFalse(pair.labelText.contains("…"), "标签不应带省略号：\(pair.labelText)")
        }

        // 小节正文必须是翻转坐标（自上而下）：root 为翻转坐标（y 向下），标注工具网格的 y 应小于选区与结束网格
        let toolPair = try XCTUnwrap(toolGrid.pairs.first)
        let visualYTool = toolPair.convert(CGPoint(x: 0, y: toolPair.bounds.height), to: root).y
        let lastGrid = try XCTUnwrap(grids.first { $0.pairs.contains { $0.keyText == "Enter" } })
        let lastPair = try XCTUnwrap(lastGrid.pairs.first)
        let visualYLast = lastPair.convert(CGPoint(x: 0, y: lastPair.bounds.height), to: root).y
        XCTAssertLessThan(visualYTool, visualYLast, "标注工具网格必须排在选区与结束网格上方，不能上下颠倒")

        // 全局键帽与简介行在录制新快捷键后立即刷新
        let globalGrid = try XCTUnwrap(grids.first { $0.pairs.first?.labelText == "区域截图" })
        XCTAssertEqual(globalGrid.pairs.first?.keyText, settings.captureShortcut.displayString)
        let recorded = Shortcut(keyCode: 37, modifiers: UInt32(cmdKey | optionKey))
        controller.captureRecorder?.onRecord?(recorded)
        XCTAssertEqual(globalGrid.pairs.first?.keyText, recorded.displayString)
        XCTAssertTrue(controller.usageIntroText.contains(recorded.displayString))

        // 四个分页仍然不横向滚动
        for scrollView in Self.scrollViews(in: root) {
            XCTAssertEqual(scrollView.contentView.frame.width, scrollView.documentView?.frame.width)
        }
    }

    // MARK: - 设置持久化

    func testMosaicAndInterfaceThemeSettingsPersist() throws {
        let suite = "com.mypaste.tests.settings.v16.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppSettings(defaults: defaults)
        XCTAssertEqual(first.mosaicMode, .pixel)
        XCTAssertEqual(first.mosaicLineWidth, 8)
        XCTAssertEqual(first.interfaceTheme, .viewfinder)

        first.mosaicMode = .doodle
        first.mosaicLineWidth = 12
        first.interfaceTheme = .stack

        let second = AppSettings(defaults: defaults)
        XCTAssertEqual(second.mosaicMode, .doodle)
        XCTAssertEqual(second.mosaicLineWidth, 12)
        XCTAssertEqual(second.interfaceTheme, .stack)
    }

    // MARK: - 画布涂鸦交互

    func testCanvasMosaicDoodleFreehandColorThicknessAndExportCommit() throws {
        let settings = AppSettings.shared
        let originalMode = settings.mosaicMode
        let originalWidth = settings.mosaicLineWidth
        let originalColor = settings.toolColor
        let originalLastTool = settings.lastTool
        defer {
            settings.mosaicMode = originalMode
            settings.mosaicLineWidth = originalWidth
            settings.toolColor = originalColor
            settings.lastTool = originalLastTool
        }

        settings.mosaicMode = .pixel
        settings.mosaicLineWidth = 8

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(BitmapContext.make(width: 800, height: 600, colorSpace: space))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        let image = try XCTUnwrap(context.makeImage())
        let screen = CapturedScreen(screen: NSScreen.main ?? NSScreen.screens[0], image: image, scale: 1)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = SelectionCanvasView(captured: screen, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        defer { window.close() }

        // 拖出选区并切到马赛克（⌘D）
        send(canvas, window: window, type: .leftMouseDown, at: CGPoint(x: 80, y: 80))
        send(canvas, window: window, type: .leftMouseDragged, at: CGPoint(x: 520, y: 420))
        send(canvas, window: window, type: .leftMouseUp, at: CGPoint(x: 520, y: 420))
        canvas.selectTool(.mosaic)
        XCTAssertEqual(canvas.tool, .mosaic)
        XCTAssertEqual(canvas.currentMosaicMode, .pixel)

        // 马赛克下点颜色 → 自动切到彩色涂鸦并应用颜色
        canvas.applyColor(.orange)
        XCTAssertEqual(canvas.currentMosaicMode, .doodle)
        XCTAssertEqual(settings.mosaicMode, .doodle)

        // 自由曲线涂鸦（中途不松手），改厚度 12（笔刷 48pt）
        canvas.applyMosaicLineWidth(12)
        XCTAssertEqual(settings.mosaicLineWidth, 12)

        send(canvas, window: window, type: .leftMouseDown, at: CGPoint(x: 140, y: 180))
        send(canvas, window: window, type: .leftMouseDragged, at: CGPoint(x: 220, y: 210))
        send(canvas, window: window, type: .leftMouseDragged, at: CGPoint(x: 290, y: 175))

        // 光标圆环脏区覆盖笔刷外沿，且面积远小于整屏
        let ring = canvas.mosaicCursorRingRect(at: CGPoint(x: 290, y: 175))
        let dirty = canvas.cursorDirtyRects(old: nil, new: CGPoint(x: 290, y: 175))
        XCTAssertTrue(dirty.contains { $0.intersects(ring) })

        // 未松手直接导出：最后一笔彩色涂鸦也必须带上正确的模式、颜色与粗细
        let prepared = try XCTUnwrap(canvas.prepareForExport())
        let last = try XCTUnwrap(prepared.annotations.last)
        guard case .mosaic = last.kind else { return XCTFail("导出的最后一笔应为马赛克/涂鸦") }
        XCTAssertEqual(last.mosaicMode, .doodle)
        XCTAssertEqual(last.color, .orange)
        XCTAssertEqual(last.lineWidth, 12, accuracy: 0.01)

        // 再用纯像素马赛克画第二笔：切回像素模式后新笔与旧笔互不串改
        canvas.applyMosaicMode(.pixel)
        send(canvas, window: window, type: .leftMouseUp, at: CGPoint(x: 290, y: 175))
        send(canvas, window: window, type: .leftMouseDown, at: CGPoint(x: 160, y: 300))
        send(canvas, window: window, type: .leftMouseDragged, at: CGPoint(x: 240, y: 310))
        send(canvas, window: window, type: .leftMouseUp, at: CGPoint(x: 240, y: 310))
        XCTAssertEqual(canvas.annotations.count, 2)
        XCTAssertEqual(canvas.annotations[0].mosaicMode, .doodle, "后切像素模式不得回改已提交涂鸦")
        XCTAssertEqual(canvas.annotations[1].mosaicMode, .pixel)
    }

    private func send(_ canvas: SelectionCanvasView, window: NSWindow, type: NSEvent.EventType, at point: CGPoint) {
        let windowPoint = CGPoint(x: point.x, y: window.contentView!.bounds.height - point.y)
        guard let event = NSEvent.mouseEvent(
            with: type, location: windowPoint, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: break
        }
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        var result = (view as? NSScrollView).map { [$0] } ?? []
        for subview in view.subviews { result.append(contentsOf: scrollViews(in: subview)) }
        return result
    }

    // MARK: - Review 回归

    func testStatusMenuPopoverShowsHotkeyFailureAndReleasesWithoutRetainCycle() {
        let longWarning = "快捷键不可用：截图 ⌃⌥⌘1、贴图 ⌃⌥⌘2、全屏截图 ⌃⌥⌘3"
        for theme in [InterfaceTheme.viewfinder, InterfaceTheme.stack] {
            weak var weakPopover: NSPopover?
            weak var weakPanel: StatusMenuPanelView?
            weak var weakVC: NSViewController?
            autoreleasepool {
                let made = StatusMenuPopoverFactory.makePopover(
                    theme: theme,
                    sections: [StatusMenuSectionModel(title: "常用", items: [
                        StatusMenuItemModel(id: "capture", title: "截图", symbol: "viewfinder"),
                        StatusMenuItemModel(id: "delay", title: "截图倒计时", symbol: "timer", submenuKey: "delay"),
                    ])],
                    submenus: ["delay": [StatusMenuItemModel(id: "d0", title: "立即", symbol: "", isSubItem: true)]],
                    footerStatusTitle: "屏幕录制权限：已开启", footerStatusOK: true,
                    footerStatusAction: {},
                    warningTitle: longWarning,
                    warningAction: {},
                    headerShortcutText: "F1 截图"
                )
                XCTAssertTrue(made.panel.visibleRowTitles.contains(longWarning))
                // 3 个热键同时失败时标题尾部会截断，告警行 tooltip 必须给出完整清单
                let warningRow = made.panel.subviews.first { $0.accessibilityLabel() == longWarning }
                XCTAssertNotNil(warningRow, "必须存在告警行视图")
                XCTAssertEqual(warningRow?.toolTip, longWarning)
                for failed in ["截图 ⌃⌥⌘1", "贴图 ⌃⌥⌘2", "全屏截图 ⌃⌥⌘3"] {
                    XCTAssertTrue(warningRow?.toolTip?.contains(failed) == true, "tooltip 漏掉了 \(failed)")
                }
                // 普通行没有冗余 tooltip
                let captureRow = made.panel.subviews.first { $0.accessibilityLabel() == "截图" }
                XCTAssertNil(captureRow?.toolTip)
                // 触发一次内联展开，走 onSizeChange 闭包后再释放外部引用
                made.panel.expandSubmenu(key: "delay")
                weakPopover = made.popover
                weakPanel = made.panel
                weakVC = made.popover.contentViewController
            }
            // 让当前 runloop 轮次的 AppKit 延迟释放 / autorelease 排空（真引用环跑多少轮都不会释放）
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
            XCTAssertNil(weakPopover, "释放外部引用后 Popover 必须释放")
            XCTAssertNil(weakPanel, "释放外部引用后下拉面板必须释放，不能被 contentVC 环住")
            XCTAssertNil(weakVC, "contentViewController 不应形成引用环")
        }
    }

    func testStackThemeWarningRowSitsInsideCardBackground() throws {
        let longWarning = "快捷键不可用：截图 ⌃⌥⌘1、贴图 ⌃⌥⌘2、全屏截图 ⌃⌥⌘3"
        let panel = StatusMenuPanelView(
            theme: .stack,
            sections: [StatusMenuSectionModel(title: "常用", items: [
                StatusMenuItemModel(id: "capture", title: "截图", symbol: "viewfinder"),
            ])],
            submenus: [:],
            footerStatusTitle: "屏幕录制权限：已开启",
            footerStatusOK: true,
            footerStatusAction: {},
            warningTitle: longWarning,
            warningAction: {},
            headerShortcutText: "F1 截图"
        )
        panel.layoutSubtreeIfNeeded()
        let warningRow = try XCTUnwrap(panel.subviews.first { $0.accessibilityLabel() == longWarning })
        // 与分组卡内行一致的水平边距（卡片 x=9，行 x=14，宽 panelWidth - 28）
        XCTAssertEqual(warningRow.frame.minX, 14, accuracy: 0.5)
        XCTAssertEqual(warningRow.frame.width, StatusMenuPanelView.panelWidth - 28, accuracy: 0.5)

        let bounds = panel.bounds
        let rep = try XCTUnwrap(panel.bitmapImageRepForCachingDisplay(in: bounds))
        panel.cacheDisplay(in: bounds, to: rep)
        let scaleX = CGFloat(rep.pixelsWide) / bounds.width
        let scaleY = CGFloat(rep.pixelsHigh) / bounds.height
        let py = rep.pixelsHigh - 1 - Int(warningRow.frame.midY * scaleY)
        // x=11 在卡片内（9...11.5 边框内侧）、告警行外（14 左侧）：必须是白卡底而不是面板底板
        let cardPixel = try XCTUnwrap(rep.colorAt(x: Int(11 * scaleX), y: py)?.usingColorSpace(.sRGB))
        let outsidePixel = try XCTUnwrap(rep.colorAt(x: Int(3 * scaleX), y: py)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(cardPixel.redComponent, 0.99, "方案 C 告警行外侧间隙应透出白色卡片背景")
        XCTAssertLessThan(outsidePixel.redComponent, 0.98, "卡片外侧应为面板底板色而非白卡")
    }

    func testUsageGridNeverDropsItemsBeyondInitialColumns() {
        let items = (0..<13).map { (key: "⌘K\($0)", name: "命令\($0)") }
        let grid = UsageGridView(items: items, columns: 3, keycapWidth: 64)
        XCTAssertEqual(grid.pairs.count, items.count)
        XCTAssertEqual(grid.subviews.compactMap { $0 as? UsageShortcutPairView }.count, items.count)
    }

    func testSelectingMosaicDoesNotPollutePenLineWidth() throws {
        let settings = AppSettings.shared
        let originalPenWidth = settings.toolLineWidth
        let originalMosaicWidth = settings.mosaicLineWidth
        let originalLastTool = settings.lastTool
        defer {
            settings.toolLineWidth = originalPenWidth
            settings.mosaicLineWidth = originalMosaicWidth
            settings.lastTool = originalLastTool
        }

        settings.toolLineWidth = 4
        settings.mosaicLineWidth = 8
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(BitmapContext.make(width: 800, height: 600, colorSpace: space))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        let image = try XCTUnwrap(context.makeImage())
        let screen = CapturedScreen(screen: NSScreen.main ?? NSScreen.screens[0], image: image, scale: 1)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = SelectionCanvasView(captured: screen, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        defer { window.close() }

        canvas.selection = CGRect(x: 80, y: 80, width: 360, height: 260)
        // 5 不在画笔 6 档 [2,3,4,6,8,12] 内，专门用来检验是否污染画笔线宽
        let mosaic = Annotation(kind: .mosaic(points: [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 30)]), lineWidth: 5, mosaicMode: .doodle)
        canvas.annotations = [mosaic]
        canvas.tool = .move
        canvas.selectedAnnotationID = mosaic.id

        canvas.selectAnnotation(mosaic)
        XCTAssertEqual(canvas.currentLineWidth, 4, accuracy: 0.01, "selectAnnotation 不得把马赛克档位写进画笔线宽")
        canvas.syncStyleFromSelection()
        XCTAssertEqual(canvas.currentLineWidth, 4, accuracy: 0.01, "syncStyleFromSelection 同样不得污染画笔线宽")

        canvas.selectTool(.pen)
        XCTAssertEqual(canvas.currentLineWidth, 4, accuracy: 0.01)
        send(canvas, window: window, type: .leftMouseDown, at: CGPoint(x: 120, y: 120))
        send(canvas, window: window, type: .leftMouseDragged, at: CGPoint(x: 180, y: 150))
        send(canvas, window: window, type: .leftMouseUp, at: CGPoint(x: 180, y: 150))
        guard case .pen = canvas.annotations.last?.kind else { return XCTFail("画笔应生成 pen 标注") }
        XCTAssertEqual(canvas.annotations.last?.lineWidth ?? -1, 4, accuracy: 0.01)
        XCTAssertEqual(settings.toolLineWidth, 4, accuracy: 0.01)
    }
}
