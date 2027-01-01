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
        let originalTheme = AppSettings.shared.toolbarTheme
        defer { AppSettings.shared.toolbarTheme = originalTheme }

        AppSettings.shared.toolbarTheme = .viewfinder
        let toolbar = EditorToolbarView()

        for theme in InterfaceTheme.allCases {
            // 触发设置通知 → 工具栏应原地重建为新主题布局
            AppSettings.shared.toolbarTheme = theme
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
        let originalTheme = AppSettings.shared.toolbarTheme
        defer { AppSettings.shared.toolbarTheme = originalTheme }

        AppSettings.shared.toolbarTheme = .crosshair
        let button = ToolbarButton(symbolNames: ["square.fill"], tooltip: "测试", accessibilityLabel: "测试", theme: .crosshair)
        button.appearance = NSAppearance(named: .darkAqua)
        button.frame = NSRect(x: 0, y: 0, width: 28, height: 28)
        button.isSelectedState = true
        let bg = try XCTUnwrap(button.layer?.backgroundColor).flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
        let expected = try XCTUnwrap(UITheme.selectedFill.usingColorSpace(.sRGB))
        XCTAssertEqual(bg?.alphaComponent ?? -1, expected.alphaComponent, accuracy: 0.01)
        XCTAssertEqual(bg?.redComponent ?? -1, expected.redComponent, accuracy: 0.01)
        // 图标由 draw(_:) 自绘：中心实心图标墨水颜色应为方案 B 品牌青（不依赖已废弃的 cell contentTintColor）
        let rep = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: rep)
        let ink = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        let accent = try XCTUnwrap(UITheme.brandAccent.usingColorSpace(.sRGB))
        XCTAssertEqual(ink.redComponent, accent.redComponent, accuracy: 0.05)
        XCTAssertEqual(ink.greenComponent, accent.greenComponent, accuracy: 0.05)
        XCTAssertEqual(ink.blueComponent, accent.blueComponent, accuracy: 0.05)

        AppSettings.shared.toolbarTheme = .viewfinder
        button.theme = .viewfinder
        button.isSelectedState = false
        button.isSelectedState = true
        let teal = try XCTUnwrap(button.layer?.backgroundColor).flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }
        let brand = try XCTUnwrap(UITheme.brandAccent.usingColorSpace(.sRGB))
        XCTAssertEqual(teal?.redComponent ?? -1, brand.redComponent, accuracy: 0.01)
        XCTAssertEqual(teal?.greenComponent ?? -1, brand.greenComponent, accuracy: 0.01)
    }

    func testToolbarRowOneButtonsHaveImagesAndNoOverlap() throws {
        let originalTheme = AppSettings.shared.toolbarTheme
        defer { AppSettings.shared.toolbarTheme = originalTheme }
        for theme in InterfaceTheme.allCases {
            AppSettings.shared.toolbarTheme = theme
            let toolbar = EditorToolbarView()
            for tool in [Tool.move, .blur, .text, .mosaic] {
                toolbar.update(
                    tool: tool, color: .red, lineWidth: 4, fontSize: 20,
                    showsTextOptions: false, isTextEditing: false, canUndo: true, canRedo: true,
                    highlightsTextTool: true, showsMosaicOptions: tool == .mosaic
                )
                toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
                toolbar.layoutSubtreeIfNeeded()
                // 第一行可见的图标按钮：图像都必须非空、标题恒为空（杜绝退化成「格式」字样）、互不重叠
                let rowOneButtons = toolbar.descendants(of: ToolbarButton.self).filter {
                    !$0.isHidden && $0.convert($0.bounds, to: toolbar).midY < toolbar.bounds.height - 34
                }
                for button in rowOneButtons {
                    XCTAssertNotNil(button.image, "\(theme) \(tool.title) 下存在无图标按钮：\(button.accessibilityLabel() ?? "")")
                }
                for i in 0..<rowOneButtons.count {
                    for j in (i + 1)..<rowOneButtons.count {
                        let r1 = rowOneButtons[i].convert(rowOneButtons[i].bounds, to: toolbar)
                        let r2 = rowOneButtons[j].convert(rowOneButtons[j].bounds, to: toolbar)
                        XCTAssertFalse(r1.intersects(r2), "第一行按钮重叠：\(r1) 与 \(r2)")
                    }
                }
            }
        }
    }

    func testCopyCapsuleButtonKeepsIconAndLabelCompact() throws {
        for theme in InterfaceTheme.allCases {
            let button = ToolbarButton(
                symbolNames: ["doc.on.doc"], tooltip: "复制", accessibilityLabel: "复制",
                theme: theme, labelText: "复制"
            )
            button.isAccent = true
            button.updateBackground()
            button.frame = NSRect(x: 0, y: 0, width: 62, height: 28)
            button.layoutSubtreeIfNeeded()
            let layout = button.contentLayout(in: button.bounds)
            let label = try XCTUnwrap(layout.label)
            XCTAssertEqual(label.minX - layout.icon.maxX, 5, accuracy: 0.01, "图标与文字间距固定为 5pt")
            let groupLeft = layout.icon.minX
            let groupRight = label.maxX
            XCTAssertEqual(groupLeft, button.bounds.width - groupRight, accuracy: 0.5, "图标+文字整体必须在胶囊内居中")
            XCTAssertGreaterThan(groupLeft, 8, "图标与胶囊左边缘保留留白")
        }
    }


    func testAllToolIconsRenderCenteredInkInSlot() throws {
        let originalTheme = AppSettings.shared.toolbarTheme
        defer { AppSettings.shared.toolbarTheme = originalTheme }

        for theme in InterfaceTheme.allCases {
            AppSettings.shared.toolbarTheme = theme
            let toolbar = EditorToolbarView()
            toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
            toolbar.layoutSubtreeIfNeeded()
            let toolButtons = toolbar.descendants(of: ToolbarButton.self)
                .filter { (100..<111).contains($0.tag) }
                .sorted { $0.tag < $1.tag }
            XCTAssertEqual(toolButtons.count, 11)

            for button in toolButtons {
                button.isSelectedState = false // 全部按未选中白图标渲染，背景透明，方便统计图标墨水像素
                button.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(button.bitmapImageRepForCachingDisplay(in: button.bounds))
                button.cacheDisplay(in: button.bounds, to: rep)
                let sx = CGFloat(rep.pixelsWide) / button.bounds.width
                let sy = CGFloat(rep.pixelsHigh) / button.bounds.height

                var count = 0
                var sumX: CGFloat = 0
                var sumY: CGFloat = 0
                var minX = CGFloat.greatestFiniteMagnitude
                var maxX = -CGFloat.greatestFiniteMagnitude
                var minY = CGFloat.greatestFiniteMagnitude
                var maxY = -CGFloat.greatestFiniteMagnitude
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide {
                        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                              c.alphaComponent > 0.3, c.redComponent > 0.5 else { continue }
                        let px = (CGFloat(x) + 0.5) / sx
                        let py = (CGFloat(y) + 0.5) / sy
                        count += 1
                        sumX += px
                        sumY += py
                        minX = min(minX, px); maxX = max(maxX, px)
                        minY = min(minY, py); maxY = max(maxY, py)
                    }
                }
                let label = button.accessibilityLabel() ?? "\(button.tag)"
                XCTAssertGreaterThan(count, Int(12 * sx * sy), "\(theme) \(label) 图标墨水像素过少（疑似没画出来）")
                XCTAssertGreaterThan(maxX - minX, 6, "\(label) 图标宽度过小（疑似缩成点）")
                XCTAssertGreaterThan(maxY - minY, 6, "\(label) 图标高度过小（疑似缩成点）")
                if count > 0 {
                    let meanX = sumX / CGFloat(count)
                    let meanY = sumY / CGFloat(count)
                    XCTAssertEqual(meanX, button.bounds.midX, accuracy: 2.5, "\(label) 图标水平质心应居中")
                    XCTAssertEqual(meanY, button.bounds.midY, accuracy: 2.5, "\(label) 图标垂直质心应居中（y 对称比较）")
                }
            }
        }
    }

    func testStatusButtonConfigurationIsThemeIndependentAndCleansUpOnSwitch() {
        let popoverTarget = NSObject()
        let rightTarget = NSObject()
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        let leftAction = NSSelectorFromString("onLeft:")
        let rightAction = NSSelectorFromString("onRight:")

        func rightGestures() -> [NSClickGestureRecognizer] {
            button.gestureRecognizers.compactMap { $0 as? NSClickGestureRecognizer }.filter { $0.buttonMask == 0x2 }
        }

        // 三套主题统一走自绘 Popover：左键 action + 右键手势，重复配置不叠加手势
        for theme in InterfaceTheme.allCases {
            AppDelegate.configureStatusButton(
                button,
                popoverTarget: popoverTarget, popoverAction: leftAction,
                rightClickTarget: rightTarget, rightClickAction: rightAction
            )
            XCTAssertTrue(button.target as AnyObject? === popoverTarget, "\(theme) 应走自绘 Popover")
            XCTAssertEqual(button.action, leftAction, "\(theme) 应保留左键 action")
            XCTAssertEqual(rightGestures().count, 1, "重复配置不得叠加右键手势")
            XCTAssertTrue(rightGestures().first?.target as AnyObject? === rightTarget)
        }
    }

    func testToolbarRowsHaveExactButtonHeightsAndRightMargin() {
        let originalTheme = AppSettings.shared.toolbarTheme
        defer { AppSettings.shared.toolbarTheme = originalTheme }

        for theme in InterfaceTheme.allCases {
            AppSettings.shared.toolbarTheme = theme
            let toolbar = EditorToolbarView()
            for tool in [Tool.move, .pen, .text, .mosaic] {
                toolbar.update(
                    tool: tool, color: .red, lineWidth: 4, fontSize: 20,
                    showsTextOptions: tool == .text, isTextEditing: false,
                    canUndo: true, canRedo: true, showsMosaicOptions: tool == .mosaic
                )
                toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
                toolbar.layoutSubtreeIfNeeded()
                let allButtons = toolbar.descendants(of: ToolbarButton.self)
                let visibleButtons = allButtons.filter { button in
                    !button.isHidden && button.convert(button.bounds, to: toolbar).height > 0
                }
                for button in visibleButtons {
                    let r = button.convert(button.bounds, to: toolbar)
                    XCTAssertEqual(r.height, button.buttonHeight, accuracy: 0.5, "\(theme) \(tool.title) 按钮 \(button.accessibilityLabel() ?? "") 高度被拉伸/压缩")
                    XCTAssertGreaterThanOrEqual(r.minX, 0)
                    XCTAssertLessThanOrEqual(r.maxX, toolbar.bounds.width + 0.5, "按钮不得越出工具栏右边缘")
                }
                let closeButton = try! XCTUnwrap(allButtons.first { $0.accessibilityLabel() == "取消" })
                let closeRect = closeButton.convert(closeButton.bounds, to: toolbar)
                let rightInset = toolbar.bounds.maxX - closeRect.maxX
                XCTAssertEqual(rightInset, 10, accuracy: 1.0, "\(theme) \(tool.title) 取消按钮右内边距应为 10pt（实测 \(rightInset)）")
            }
        }
    }

    func testStatusMenuExpansionIsNonAnimatedAndPreservesHover() throws {
        for theme in [InterfaceTheme.viewfinder, .stack] {
            let (popover, panel) = StatusMenuPopoverFactory.makePopover(
                theme: theme,
                sections: [
                    StatusMenuSectionModel(title: "常用", items: [
                        StatusMenuItemModel(id: "capture", title: "截图", symbol: "viewfinder"),
                        StatusMenuItemModel(id: "delay", title: "截图倒计时", symbol: "timer", submenuKey: "delay"),
                    ]),
                ],
                submenus: ["delay": [
                    StatusMenuItemModel(id: "d0", title: "立即", symbol: "", isSubItem: true),
                    StatusMenuItemModel(id: "d3", title: "3 秒", symbol: "", isSubItem: true),
                    StatusMenuItemModel(id: "d5", title: "5 秒", symbol: "", isSubItem: true),
                ]],
                footerStatusTitle: "屏幕录制权限：已开启", footerStatusOK: true,
                footerStatusAction: {}, headerShortcutText: "F1 截图"
            )
            XCTAssertFalse(popover.animates, "展开/收起子菜单不得开启 NSPopover 动画（否则整窗抖动）")

            // 模拟鼠标悬停在「截图倒计时」上（走真实 mouseEntered 入口）
            let hoveredRow = try XCTUnwrap(panel.subviews.compactMap { $0 as? StatusMenuRowView }.first { $0.itemModel.id == "delay" })
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ))
            hoveredRow.mouseEntered(with: event)
            XCTAssertTrue(hoveredRow.isHovered)

            let heightBefore = panel.frame.height
            let captureRectBefore = try XCTUnwrap(panel.subviews.compactMap { $0 as? StatusMenuRowView }.first { $0.itemModel.id == "capture" }).frame

            panel.expandSubmenu(key: "delay")

            let expectedGrowth = CGFloat(3 * 29 + 3) // 3 个子项 × 29pt 步距 + 3pt 尾部间隙
            XCTAssertEqual(panel.frame.height - heightBefore, expectedGrowth, accuracy: 0.5, "展开高度必须是精确增量，不能多跳/少跳")
            XCTAssertEqual(popover.contentSize.height, panel.frame.height, accuracy: 0.5, "popover 与面板高度必须一致")
            XCTAssertEqual(panel.frame.origin, .zero)

            let captureRowAfter = try XCTUnwrap(panel.subviews.compactMap { $0 as? StatusMenuRowView }.first { $0.itemModel.id == "capture" })
            XCTAssertEqual(captureRowAfter.frame, captureRectBefore, "上方未变化行位置不得移动")
            let newDelayRow = try XCTUnwrap(panel.subviews.compactMap { $0 as? StatusMenuRowView }.first { $0.itemModel.id == "delay" })
            XCTAssertTrue(newDelayRow.isHovered, "展开后鼠标所在行悬停高亮不得闪断")
            XCTAssertTrue(newDelayRow.isExpanded)
            XCTAssertTrue(panel.visibleRowTitles.contains("3 秒"))
        }
    }

    func testRowTwoStartsAtLeadingMarginAndPanelWidthStaysStableAcrossTools() {
        let originalTheme = AppSettings.shared.toolbarTheme
        defer { AppSettings.shared.toolbarTheme = originalTheme }

        for theme in InterfaceTheme.allCases {
            AppSettings.shared.toolbarTheme = theme
            let toolbar = EditorToolbarView()
            var widths: [CGFloat] = []
            var heights: [CGFloat] = []

            for tool in [Tool.move, .pen, .text, .mosaic] {
                toolbar.update(
                    tool: tool, color: .red, lineWidth: 4, fontSize: 20,
                    showsTextOptions: tool == .text, isTextEditing: false,
                    canUndo: true, canRedo: true, showsMosaicOptions: tool == .mosaic
                )
                let size = toolbar.intrinsicContentSize
                toolbar.frame = NSRect(origin: .zero, size: size)
                toolbar.layoutSubtreeIfNeeded()
                widths.append(size.width)
                heights.append(size.height)

                let outerStacks = toolbar.subviews.compactMap { $0 as? NSStackView }
                guard let contentStack = outerStacks.first, contentStack.arrangedSubviews.count == 2 else {
                    return XCTFail("\(theme) 工具栏外层栈结构异常")
                }
                let row1 = contentStack.arrangedSubviews[0]
                let row2 = contentStack.arrangedSubviews[1]
                let row1Rect = row1.convert(row1.bounds, to: toolbar)
                let row2Rect = row2.convert(row2.bounds, to: toolbar)
                XCTAssertEqual(row2Rect.minX, row1Rect.minX, accuracy: 0.5, "\(theme) \(tool.title) 第二行左缘必须与第一行一致")
                XCTAssertEqual(row2Rect.width, row1Rect.width, accuracy: 1.0, "\(theme) \(tool.title) 第二行宽度应与第一行一致")
                XCTAssertEqual(row2Rect.height, 22, accuracy: 0.5, "\(theme) \(tool.title) 第二行高度必须统一为 22pt")

                let swatches = toolbar.descendants(of: NSView.self).filter {
                    ($0.accessibilityLabel() ?? "").hasPrefix("颜色 ") && $0.tag >= 300 && $0.tag < 310
                }.sorted { $0.tag < $1.tag }
                guard let firstSwatch = swatches.first, let lastSwatch = swatches.last else {
                    return XCTFail("未找到颜色色板")
                }
                let firstRect = firstSwatch.convert(firstSwatch.bounds, to: toolbar)
                XCTAssertEqual(firstRect.minX, 10, accuracy: 0.5, "\(theme) \(tool.title) 色板必须紧贴左侧内边距（实测 \(firstRect.minX)）")

                // 色板末端与右侧选项区起点不得被横向拉开（弹性间隔必须吸收余量而不是拉伸选项栈）
                let optionDots = toolbar.descendants(of: NSView.self).filter {
                    let label = $0.accessibilityLabel() ?? ""
                    return !$0.isHidden && $0.convert($0.bounds, to: toolbar).height > 0 &&
                        (label.hasPrefix("线条粗细 ") || label.hasPrefix("马赛克笔刷 "))
                }.sorted { $0.tag < $1.tag }
                if tool == .pen || tool == .move {
                    let lastColorMaxX = lastSwatch.convert(lastSwatch.bounds, to: toolbar).maxX
                    let firstDotMinX = try! XCTUnwrap(optionDots.first).convert(optionDots[0].bounds, to: toolbar).minX
                    XCTAssertLessThan(firstDotMinX - lastColorMaxX, 24, "\(theme) 色板与线宽点之间不应被拉伸撑出大空档（实测间距 \(firstDotMinX - lastColorMaxX)）")
                }
            }
            XCTAssertEqual(Set(widths).count, 1, "\(theme) 切换工具时面板宽度不应跳动（实测宽度 \(widths)）")
            XCTAssertEqual(Set(heights).count, 1, "\(theme) 切换工具时面板高度不应跳动（实测高度 \(heights)）")
        }
    }

    func testTextToolIconUsesNonChineseWordSymbolSize() {
        let toolbar = EditorToolbarView()
        toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
        toolbar.layoutSubtreeIfNeeded()
        let textButton = toolbar.descendants(of: ToolbarButton.self).first { $0.accessibilityLabel() == "文字" }
        let button = try! XCTUnwrap(textButton)
        let size = try! XCTUnwrap(button.image).size
        // textformat 在中文本地化 Bundle 下会变成 24×13 的「格式」二字；a.square 为约 15×14 的图形图标
        XCTAssertLessThan(size.width, 22, "文字工具图标不得使用会被本地化为中文词的符号（实测 \(size)）")
        XCTAssertGreaterThan(size.height, 10)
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
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 4))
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

        // 小节正文必须是翻转坐标（自上而下）：在同一文档视图内比较，标注工具网格的 y 应小于选区与结束网格
        let toolPair = try XCTUnwrap(toolGrid.pairs.first)
        let lastGrid = try XCTUnwrap(grids.first { $0.pairs.contains { $0.keyText == "Enter" } })
        let lastPair = try XCTUnwrap(lastGrid.pairs.first)
        let document = try XCTUnwrap(toolPair.enclosingScrollView?.documentView)
        XCTAssertTrue(lastPair.isDescendant(of: document))
        let visualYTool = toolPair.convert(CGPoint(x: 0, y: toolPair.bounds.height), to: document).y
        let visualYLast = lastPair.convert(CGPoint(x: 0, y: lastPair.bounds.height), to: document).y
        XCTAssertLessThan(visualYTool, visualYLast, "标注工具网格必须排在选区与结束网格上方，不能上下颠倒")

        // 全局键帽与简介行在录制新快捷键后立即刷新
        let globalGrid = try XCTUnwrap(grids.first { $0.pairs.first?.labelText == "区域截图" })
        XCTAssertEqual(globalGrid.pairs.first?.keyText, settings.captureShortcut.displayString)
        let recorded = Shortcut(keyCode: 37, modifiers: UInt32(cmdKey | optionKey))
        controller.captureRecorder?.onRecord?(recorded)
        XCTAssertEqual(globalGrid.pairs.first?.keyText, recorded.displayString)
        XCTAssertTrue(controller.usageIntroText.contains(recorded.displayString))

        // 五个分页仍然不横向滚动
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
        XCTAssertEqual(first.mosaicMode, .doodle)
        XCTAssertEqual(first.mosaicLineWidth, 8)
        XCTAssertEqual(first.menuBarTheme, .viewfinder)
        XCTAssertEqual(first.settingsTheme, .viewfinder)
        XCTAssertEqual(first.toolbarTheme, .viewfinder)

        first.mosaicMode = .pixel
        first.mosaicLineWidth = 12
        first.menuBarTheme = .stack
        first.settingsTheme = .crosshair
        first.toolbarTheme = .stack

        let second = AppSettings(defaults: defaults)
        XCTAssertEqual(second.mosaicMode, .pixel)
        XCTAssertEqual(second.mosaicLineWidth, 12)
        XCTAssertEqual(second.menuBarTheme, .stack)
        XCTAssertEqual(second.settingsTheme, .crosshair)
        XCTAssertEqual(second.toolbarTheme, .stack)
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
        XCTAssertTrue(canvas.shouldDrawMosaicCursorRing)
        let ring = canvas.mosaicCursorRingRect(at: CGPoint(x: 290, y: 175))
        let dragDirty = canvas.lastDragInvalidationRects
        XCTAssertTrue(dragDirty.contains { $0.contains(ring) }, "拖动笔刷时新圆环必须完整标脏")
        let dirty = canvas.cursorDirtyRects(old: nil, new: CGPoint(x: 290, y: 175))
        XCTAssertTrue(dirty.contains { $0.contains(ring) })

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

    func testToolbarMosaicButtonPaintsPencilPathNotBoundingBox() throws {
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

        settings.mosaicMode = .doodle
        settings.mosaicLineWidth = 5 // 20pt 笔刷（半径 10pt）
        settings.toolColor = .red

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

        // 先拖出截图选区，然后点击工具栏上真实的「马赛克」按钮
        send(canvas, window: window, type: .leftMouseDown, at: CGPoint(x: 80, y: 80))
        send(canvas, window: window, type: .leftMouseDragged, at: CGPoint(x: 700, y: 520))
        send(canvas, window: window, type: .leftMouseUp, at: CGPoint(x: 700, y: 520))
        canvas.showToolbar()
        canvas.toolbar?.layoutSubtreeIfNeeded()
        let bar = try XCTUnwrap(canvas.toolbar)
        let mosaicButton = try XCTUnwrap(
            bar.descendants(of: ToolbarButton.self).first { $0.accessibilityLabel() == "马赛克" },
            "工具栏必须存在马赛克按钮"
        )
        XCTAssertTrue(mosaicButton.toolTip?.contains("自由涂抹") == true, "马赛克悬停提示应写明自由涂抹")
        mosaicButton.performClick(nil)
        XCTAssertEqual(canvas.tool, .mosaic, "点击马赛克按钮后必须切换到马赛克工具")

        // 画一条方波折线：在包围盒内留出 x∈(210,240), y∈(190,310) 的空腔
        let waypoints: [CGPoint] = [
            CGPoint(x: 150, y: 180), CGPoint(x: 200, y: 180), CGPoint(x: 200, y: 320),
            CGPoint(x: 250, y: 320), CGPoint(x: 250, y: 180), CGPoint(x: 320, y: 180),
        ]
        send(canvas, window: window, type: .leftMouseDown, at: waypoints[0])
        var prev = waypoints[0]
        for next in waypoints.dropFirst() {
            let mid = CGPoint(x: (prev.x + next.x) / 2, y: (prev.y + next.y) / 2)
            send(canvas, window: window, type: .leftMouseDragged, at: mid)
            send(canvas, window: window, type: .leftMouseDragged, at: next)
            prev = next
        }
        send(canvas, window: window, type: .leftMouseUp, at: waypoints.last!)

        XCTAssertEqual(canvas.tool, .mosaic, "涂完一笔后应停留在马赛克工具，继续涂下一笔")
        XCTAssertEqual(canvas.annotations.count, 1)
        let stroke = try XCTUnwrap(canvas.annotations.first)
        guard case let .mosaic(points) = stroke.kind else {
            return XCTFail("马赛克工具产生的标注必须是 .mosaic(points:) 路径，不能是矩形")
        }
        XCTAssertGreaterThan(points.count, 8, "必须保留完整鼠标轨迹点，而不是起点和终点两个角点")
        XCTAssertEqual(stroke.mosaicMode, .doodle)
        XCTAssertEqual(stroke.color, .red)
        XCTAssertEqual(stroke.lineWidth, 5, accuracy: 0.01)

        // 直接验证涂抹裁剪路径：笔画段中心被覆盖，包围盒内的空腔中心不被覆盖（排除矩形填充）
        let path = try XCTUnwrap(Annotation.mosaicPath(points, width: Annotation.mosaicBrushWidth(lineWidth: stroke.lineWidth)))
        let verticalSegmentY = (points.map(\.y).min()! + points.map(\.y).max()!) / 2
        // 用原始 path 局部坐标找一条竖段：在相邻同 x 点之间取中点
        var verticalMid: CGPoint?
        for index in 0..<(points.count - 1) where abs(points[index].x - points[index + 1].x) < 0.5 && abs(points[index].y - points[index + 1].y) > 50 {
            verticalMid = CGPoint(x: points[index].x, y: (points[index].y + points[index + 1].y) / 2)
            break
        }
        let onStroke = try XCTUnwrap(verticalMid, "轨迹中应包含竖直笔画段")
        XCTAssertTrue(path.contains(onStroke), "笔刷中心应在涂抹路径内")
        // 空腔中心：取第一条与第二条竖段中点的水平中点
        var verticalXs: [CGFloat] = []
        for index in 0..<(points.count - 1) where abs(points[index].x - points[index + 1].x) < 0.5 && abs(points[index].y - points[index + 1].y) > 50 {
            verticalXs.append(points[index].x)
        }
        let uniqueXs = Array(Set(verticalXs.map { round($0) })).sorted()
        XCTAssertGreaterThanOrEqual(uniqueXs.count, 2, "方波应至少产生两条相距 50pt 的竖直笔画")
        let hollowCenter = CGPoint(x: (uniqueXs[0] + uniqueXs[1]) / 2, y: verticalSegmentY)
        let strokeBox = path.boundingBox
        XCTAssertTrue(strokeBox.contains(hollowCenter), "空腔中心位于笔迹外接矩形内部")
        XCTAssertFalse(path.contains(hollowCenter), "笔迹外接矩形内的空腔不得被涂成马赛克（只允许铅笔式沿轨迹涂）")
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

    func testSelectedMosaicLineWidthChangeRequestsRedraw() throws {
        let settings = AppSettings.shared
        let originalMosaicWidth = settings.mosaicLineWidth
        let originalLastTool = settings.lastTool
        defer {
            settings.mosaicLineWidth = originalMosaicWidth
            settings.lastTool = originalLastTool
        }

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(BitmapContext.make(width: 800, height: 600, colorSpace: space))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
        let screen = CapturedScreen(
            screen: NSScreen.main ?? NSScreen.screens[0],
            image: try XCTUnwrap(context.makeImage()),
            scale: 1
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let canvas = SelectionCanvasView(captured: screen, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        defer { window.close() }

        canvas.selection = CGRect(x: 80, y: 80, width: 360, height: 260)
        let mosaic = Annotation(
            kind: .mosaic(points: [CGPoint(x: 20, y: 20), CGPoint(x: 60, y: 30)]),
            lineWidth: 8,
            mosaicMode: .doodle
        )
        canvas.annotations = [mosaic]
        canvas.tool = .move
        canvas.selectedAnnotationID = mosaic.id

        canvas.needsDisplay = false
        canvas.applyMosaicLineWidth(12)
        XCTAssertEqual(canvas.annotations[0].lineWidth, 12, accuracy: 0.01)
        XCTAssertTrue(canvas.needsDisplay, "选中马赛克换笔刷档位后必须请求重绘，否则画布停在旧粗细")
    }
}
