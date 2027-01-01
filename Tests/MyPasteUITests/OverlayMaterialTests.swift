import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class OverlayMaterialTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func makeCanvas() -> (NSWindow, SelectionCanvasView) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let image = NSImage(size: NSSize(width: 1600, height: 1200))
        image.lockFocus()
        NSColor(srgbRed: 0.3, green: 0.5, blue: 0.7, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 1600, height: 1200).fill()
        image.unlockFocus()
        let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let captured = CapturedScreen(screen: screen, image: cgImage, scale: 1)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        return (window, canvas)
    }

    func testCanvasOverlayPillsTrackStatePassMouseThroughAndKeepZOrder() throws {
        let shared = AppSettings.shared
        let originalGlass = shared.glassEnabled
        let originalMagnifier = shared.showMagnifier
        defer {
            shared.glassEnabled = originalGlass
            shared.showMagnifier = originalMagnifier
        }
        shared.glassEnabled = false
        shared.showMagnifier = true

        let (window, canvas) = makeCanvas()
        defer { window.close() }
        canvas.cursorPoint = CGPoint(x: 120, y: 120)
        let magnifierPanel = try XCTUnwrap(canvas.magnifierInfoPanel)
        XCTAssertFalse(magnifierPanel.isHidden, "无选区时移动光标应显示放大镜信息条")
        let expectedUnion = SelectionCanvasView.magnifierUnionRect(for: CGPoint(x: 120, y: 120), in: canvas.bounds.size)
        XCTAssertEqual(magnifierPanel.frame, SelectionCanvasView.magnifierInfoRect(union: expectedUnion))

        let sel = CGRect(x: 200, y: 180, width: 320, height: 220)
        canvas.selection = sel
        canvas.layoutSubtreeIfNeeded()

        let badgePanel = try XCTUnwrap(canvas.sizeBadgePanel)
        XCTAssertFalse(badgePanel.isHidden, "有选区且非文字工具时尺寸角标必须显示")
        XCTAssertTrue(magnifierPanel.isHidden, "固定选区后不再绘制放大镜")
        XCTAssertEqual(badgePanel.frame, canvas.sizeBadgeLayout(for: sel).pill)
        XCTAssertTrue(badgePanel === canvas.sizeBadgeOverlayView, "关闭玻璃时容器即内容视图本身")
        XCTAssertTrue(canvas.sizeBadgeOverlayView.drawsPanelBackground)
        XCTAssertNil(canvas.sizeBadgeOverlayView.hitTest(.zero), "角标必须鼠标穿透，不挡画布操作")

        canvas.showToast("已复制", duration: nil, owner: 99)
        let toastPanel = try XCTUnwrap(canvas.toastPanel)
        XCTAssertFalse(toastPanel.isHidden)
        XCTAssertEqual(canvas.toastOverlayView.text, "已复制")
        let indices = [
            canvas.subviews.firstIndex(where: { $0 === badgePanel }),
            canvas.subviews.firstIndex(where: { $0 === magnifierPanel }),
            canvas.subviews.firstIndex(where: { $0 === toastPanel }),
        ]
        XCTAssertTrue(indices.allSatisfy { $0 != nil })
        XCTAssertLessThan(indices[0] ?? 0, indices[1] ?? -1)
        XCTAssertLessThan(indices[1] ?? 0, indices[2] ?? -1, "toast 必须在角标与信息条之上")

        canvas.dismissToast(owner: 123)
        XCTAssertFalse(toastPanel.isHidden, "别人的 owner 不能撤掉当前 toast")
        canvas.dismissToast(owner: 99)
        XCTAssertTrue(toastPanel.isHidden)
        XCTAssertEqual(canvas.toastOverlayView.alphaValue, 1, "撤掉后隐藏再显示不能残留透明模型值")

        canvas.tool = .text
        XCTAssertTrue(badgePanel.isHidden, "文字工具下不显示尺寸角标")
        canvas.tool = .move
        canvas.selection = nil
        XCTAssertTrue(badgePanel.isHidden)
        XCTAssertFalse(magnifierPanel.isHidden)
    }

    func testCanvasOverlayMaterialToggleMountsAndUnmountsCleanly() throws {
        let shared = AppSettings.shared
        let originalGlass = shared.glassEnabled
        defer {
            shared.glassEnabled = originalGlass
            AppSettings.shared.glassEnabled = originalGlass
        }
        shared.glassEnabled = false
        let (window, canvas) = makeCanvas()
        defer { window.close() }
        canvas.selection = CGRect(x: 180, y: 200, width: 240, height: 160)
        canvas.cursorPoint = CGPoint(x: 90, y: 90)
        canvas.layoutSubtreeIfNeeded()

        shared.glassEnabled = true
        canvas.refreshOverlayMaterialIfNeeded()
        canvas.layoutSubtreeIfNeeded()

        XCTAssertEqual(canvas.overlayPanelsMaterialMounted, true)
        let badgePanel = try XCTUnwrap(canvas.sizeBadgePanel)
        XCTAssertTrue(badgePanel !== canvas.sizeBadgeOverlayView, "开玻璃后角标应有材质包装容器")
        XCTAssertFalse(canvas.sizeBadgeOverlayView.drawsPanelBackground)
        XCTAssertEqual(badgePanel.frame, canvas.sizeBadgeLayout(for: canvas.selection ?? .zero).pill)
        XCTAssertEqual(badgePanel.layer?.shadowOpacity ?? 0, 0, "跟随角标不加投影避免重绘开销与视觉噪声")
        XCTAssertNil(badgePanel.hitTest(NSPoint(x: 5, y: 5)), "材质包装容器也不能吞掉鼠标事件")
        let effect = try XCTUnwrap(badgePanel.descendants(of: NSVisualEffectView.self).first)
        XCTAssertEqual(effect.blendingMode, .withinWindow, "覆盖层材质必须采样窗口内画布画面")

        shared.glassEnabled = false
        canvas.refreshOverlayMaterialIfNeeded()
        XCTAssertEqual(canvas.overlayPanelsMaterialMounted, false)
        XCTAssertTrue(canvas.sizeBadgePanel === canvas.sizeBadgeOverlayView)
        XCTAssertTrue(canvas.sizeBadgeOverlayView.drawsPanelBackground)
        XCTAssertFalse(try XCTUnwrap(canvas.sizeBadgePanel).isHidden, "切换材质开关后角标可见性必须保留")
        let staleEffects = canvas.subviews.compactMap { $0 as? NSVisualEffectView }
        XCTAssertTrue(staleEffects.isEmpty, "关回自绘后不得残留空材质容器")
    }

    func testMaterialCustomBlendingAndShadowParameters() {
        let content = NSView(frame: .zero)
        let container = Material.panel(
            content: content,
            cornerRadius: 12,
            usesMaterial: true,
            material: .hudWindow,
            blendingMode: .behindWindow,
            appearanceName: .aqua,
            drawsShadow: false
        )
        let effect = container.subviews.compactMap { $0 as? NSVisualEffectView }.first
        XCTAssertNotNil(effect)
        XCTAssertEqual(effect?.material, .hudWindow)
        XCTAssertEqual(effect?.blendingMode, .behindWindow)
        XCTAssertEqual(effect?.appearance?.name, .aqua)
        XCTAssertEqual(container.layer?.shadowOpacity ?? -1, 0, accuracy: 0.001)

        let shadowed = Material.panel(content: NSView(), cornerRadius: 12, usesMaterial: true, drawsShadow: true)
        XCTAssertEqual(shadowed.layer?.shadowOpacity ?? -1, 0.42, accuracy: 0.001)
    }

    func testAppNoticeUsesBehindWindowMaterialAndKeepsFadeContract() throws {
        let shared = AppSettings.shared
        let originalGlass = shared.glassEnabled
        defer {
            shared.glassEnabled = originalGlass
            AppNotice.show(title: "还原", duration: 0.05, dedupe: false)
        }

        shared.glassEnabled = true
        AppNotice.show(title: "材质通知测试A", detail: "背后桌面采样", duration: 0.2, dedupe: false)
        let panel = try XCTUnwrap(AppNotice.panel)
        XCTAssertEqual(panel.contentView?.layer?.opacity ?? 0, 1, accuracy: 0.001)
        let effects = panel.contentView?.descendants(of: NSVisualEffectView.self) ?? []
        let effect = try XCTUnwrap(effects.first, "开玻璃时通知面板内应有 NSVisualEffectView")
        XCTAssertEqual(effect.blendingMode, .behindWindow, "独立悬浮窗必须采样窗口背后的桌面")

        shared.glassEnabled = false
        AppNotice.show(title: "自绘通知测试B", detail: "关闭材质", duration: 0.2, dedupe: false)
        XCTAssertTrue(panel.contentView?.descendants(of: NSVisualEffectView.self).isEmpty == true, "关玻璃后通知不得残留材质视图")
        XCTAssertEqual((panel.contentView as? MaterialPanelContent)?.drawsPanelBackground, true)
        XCTAssertEqual(panel.contentView?.layer?.opacity ?? 0, 1, accuracy: 0.001)
    }

    func testTextEditingBoxMaterialHeaderNeverOverlapsTypedTextAndPassesClicks() {
        let shared = AppSettings.shared
        let originalGlass = shared.glassEnabled
        defer { shared.glassEnabled = originalGlass }

        for glass in [false, true] {
            shared.glassEnabled = glass
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            let box = TextEditingBox(
                origin: CGPoint(x: 40, y: 40),
                width: 180,
                maxWidth: 260,
                fontSize: 22,
                color: .red,
                text: "输入测试"
            )
            host.addSubview(box)
            box.layoutSubtreeIfNeeded()

            XCTAssertFalse(box.textField.isHidden)
            XCTAssertGreaterThanOrEqual(
                box.textField.frame.minY,
                TextEditingBox.headerHeight + 1,
                "文字输入框不得被顶栏材质面板覆盖"
            )
            let effects = box.subviews.flatMap { $0.descendants(of: NSVisualEffectView.self) + ($0 is NSVisualEffectView ? [$0 as! NSVisualEffectView] : []) }
            if glass {
                XCTAssertFalse(effects.isEmpty, "开玻璃时顶栏应挂材质视图")
            } else {
                XCTAssertTrue(effects.isEmpty, "关玻璃时顶栏不得挂材质视图")
            }

            let bodyPoint = CGPoint(x: box.frame.minX + 6, y: box.frame.minY + box.frame.height - 6)
            let hit = host.hitTest(bodyPoint)
            XCTAssertNotNil(hit)
            XCTAssertFalse(String(describing: type(of: hit!)).contains("Overlay"), "装饰层不能吃掉输入框区域的鼠标事件")
        }
    }
}
