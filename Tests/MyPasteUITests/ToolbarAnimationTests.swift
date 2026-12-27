import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 工具栏按钮动效的回归测试。
///
/// - 引导描边不能写 `layer.borderWidth`：borderWidth 变化不可 GPU 合成，会触发布局；
/// - 底色过渡走 `layer.backgroundColor` + `CATransaction`；
/// - 撤销 / 重做的不可用态走 `layer.opacity`（不是 `alphaValue`）。
@MainActor
final class ToolbarAnimationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    // MARK: - 引导描边

    func testHintStrokeStaysOnLayerAndOnlyRewritesOnHintFlip() throws {
        let button = makeButton()
        button.isHinted = true
        // 描边保留在图层上：挪进 draw(_:) 自绘会改变边缘混合，导致离屏快照与既有版本不一致
        XCTAssertEqual(button.layer?.borderWidth ?? -1, 1, "提示描边应保持在图层上")
        if let borderColor = button.layer?.borderColor,
           let border = NSColor(cgColor: borderColor)?.usingColorSpace(.sRGB),
           let accent = NSColor.controlAccentColor.withAlphaComponent(0.9).usingColorSpace(.sRGB) {
            XCTAssertEqual(border.redComponent, accent.redComponent, accuracy: 0.05)
            XCTAssertEqual(border.greenComponent, accent.greenComponent, accuracy: 0.05)
            XCTAssertEqual(border.blueComponent, accent.blueComponent, accuracy: 0.05)
        }
        let accentPixels = Self.accentPixelCount(in: button)
        XCTAssertGreaterThan(accentPixels, 10, "提示描边必须可见（找到 \(accentPixels) 个强调色像素）")

        button.isHinted = false
        XCTAssertEqual(button.layer?.borderWidth ?? -1, 0)
        XCTAssertEqual(Self.accentPixelCount(in: button), 0, "取消提示后不应再有强调色描边")
    }

    func testHoverDoesNotRewriteHintStroke() throws {
        // borderWidth 变化不可 GPU 合成且会触发布局：
        // 悬停进出不能反复重写它，只能在提示状态真正翻转时写
        let button = makeButton()
        button.isHinted = true
        XCTAssertEqual(button.layer?.borderWidth ?? -1, 1)
        button.simulateHover(true)
        XCTAssertEqual(button.layer?.borderWidth ?? -1, 1, "悬停不应重写提示描边")
        button.simulateHover(false)
        XCTAssertEqual(button.layer?.borderWidth ?? -1, 1, "悬停不应重写提示描边")
    }

    // MARK: - 选中态底色

    func testSelectedStateSetsSelectedFillBackground() throws {
        let button = makeButton()
        button.isSelectedState = true
        let background = try XCTUnwrap(button.layer?.backgroundColor)
        Self.assertColor(background, equals: UITheme.selectedFill, label: "选中态底色")

        button.isSelectedState = false
        let cleared = try XCTUnwrap(button.layer?.backgroundColor)
        let alpha = NSColor(cgColor: cleared)?.alphaComponent ?? -1
        XCTAssertEqual(alpha, 0, accuracy: 0.001, "未选中时底色应回到透明")
    }

    // MARK: - 撤销 / 重做可用态

    func testUndoRedoUseLayerOpacityForDisabledState() throws {
        let toolbar = EditorToolbarView()
        let undo = try XCTUnwrap(toolbar.undoControl, "工具栏必须包含撤销按钮")
        let redo = try XCTUnwrap(toolbar.redoControl, "工具栏必须包含重做按钮")

        toolbar.update(
            tool: .move,
            color: .red,
            lineWidth: 4,
            fontSize: 20,
            showsTextOptions: false,
            isTextEditing: false,
            canUndo: false,
            canRedo: false
        )
        XCTAssertEqual(undo.layer?.opacity ?? -1, 0.35, accuracy: 0.001, "撤销不可用时透明度应为 0.35")
        XCTAssertEqual(redo.layer?.opacity ?? -1, 0.35, accuracy: 0.001, "重做不可用时透明度应为 0.35")
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)

        toolbar.update(
            tool: .move,
            color: .red,
            lineWidth: 4,
            fontSize: 20,
            showsTextOptions: false,
            isTextEditing: false,
            canUndo: true,
            canRedo: true
        )
        XCTAssertEqual(undo.layer?.opacity ?? -1, 1, accuracy: 0.001, "撤销可用时透明度应为 1")
        XCTAssertEqual(redo.layer?.opacity ?? -1, 1, accuracy: 0.001, "重做可用时透明度应为 1")
        XCTAssertTrue(undo.isEnabled)
        XCTAssertTrue(redo.isEnabled)
    }

    // MARK: - 辅助

    private func makeButton() -> ToolbarButton {
        let button = ToolbarButton(
            symbolNames: ["square"],
            tooltip: "测试",
            accessibilityLabel: "测试"
        )
        button.appearance = NSAppearance(named: .darkAqua)
        button.frame = NSRect(x: 0, y: 0, width: 27, height: 26)
        return button
    }

    /// 统计与强调色接近的像素数（提示描边是 1pt 强调色描边）
    ///
    /// 强调色按按钮自己的外观解析（`controlAccentColor` 是外观相关的），
    /// 否则测试进程的默认外观与按钮的 darkAqua 会取到不同的强调色。
    private static func accentPixelCount(in view: NSView) -> Int {
        let appearance = view.appearance ?? NSApp.effectiveAppearance
        var count = 0
        appearance.performAsCurrentDrawingAppearance {
            count = accentPixelCountLocked(in: view)
        }
        return count
    }

    private static func accentPixelCountLocked(in view: NSView) -> Int {
        guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let accent = NSColor.controlAccentColor.withAlphaComponent(0.9).usingColorSpace(.sRGB) else { return 0 }
        let target = (
            Int(round(accent.redComponent * 255)),
            Int(round(accent.greenComponent * 255)),
            Int(round(accent.blueComponent * 255))
        )
        var count = 0
        for y in 0..<representation.pixelsHigh {
            for x in 0..<representation.pixelsWide {
                guard let color = representation.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let red = Int(round(color.redComponent * 255))
                let green = Int(round(color.greenComponent * 255))
                let blue = Int(round(color.blueComponent * 255))
                if abs(red - target.0) <= 24, abs(green - target.1) <= 24, abs(blue - target.2) <= 24 {
                    count += 1
                }
            }
        }
        return count
    }

    private static func assertColor(
        _ color: CGColor,
        equals expected: NSColor,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard let actual = NSColor(cgColor: color)?.usingColorSpace(.sRGB),
              let target = expected.usingColorSpace(.sRGB) else {
            XCTFail("\(label)：颜色空间不可读", file: file, line: line)
            return
        }
        XCTAssertEqual(actual.redComponent, target.redComponent, accuracy: 0.002, "\(label) 红色分量不一致", file: file, line: line)
        XCTAssertEqual(actual.greenComponent, target.greenComponent, accuracy: 0.002, "\(label) 绿色分量不一致", file: file, line: line)
        XCTAssertEqual(actual.blueComponent, target.blueComponent, accuracy: 0.002, "\(label) 蓝色分量不一致", file: file, line: line)
        XCTAssertEqual(actual.alphaComponent, target.alphaComponent, accuracy: 0.002, "\(label) 透明度不一致", file: file, line: line)
    }
}
