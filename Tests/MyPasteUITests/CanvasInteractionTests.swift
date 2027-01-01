import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class CanvasInteractionTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SelectionCanvasView!
    private var captured: CapturedScreen!
    // 工具栏动作会写 AppSettings.shared（UserDefaults.standard 的测试域），结束时还原避免污染后续运行
    private var originalFontSize: CGFloat = 20
    private var originalLastTool: Tool = .move
    private var originalToolColor = RGBAColor.red
    private var originalToolLineWidth: CGFloat = 4

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        originalFontSize = AppSettings.shared.toolFontSize
        originalLastTool = AppSettings.shared.lastTool
        originalToolColor = AppSettings.shared.toolColor
        originalToolLineWidth = AppSettings.shared.toolLineWidth
        // 画布初始工具现在读共享设置，每个测试都从默认的移动工具开始
        AppSettings.shared.lastTool = .move
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let image = Self.makeImage(width: 1600, height: 1200)
        captured = CapturedScreen(screen: screen, image: image, scale: 2)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
    }

    override func tearDown() {
        AppSettings.shared.toolFontSize = originalFontSize
        AppSettings.shared.lastTool = originalLastTool
        AppSettings.shared.toolColor = originalToolColor
        AppSettings.shared.toolLineWidth = originalToolLineWidth
        window?.close()
        canvas = nil
        window = nil
        captured = nil
        super.tearDown()
    }

    func testMenuBarIconIsTemplateAndCorrectSize() {
        let image = MenuBarIcon.image()
        // 单色模板图：菜单栏按当前前景色渲染，浅色栏深色、高亮栏浅色
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size.width, 18, accuracy: 0.01)
        XCTAssertEqual(image.size.height, 18, accuracy: 0.01)
        XCTAssertNotNil(image.tiffRepresentation)
    }

    func testDragCreatesSelectionAndShowsToolbar() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        XCTAssertEqual(canvas.selection, CGRect(x: 100, y: 100, width: 300, height: 200))
        XCTAssertTrue(canvas.subviews.contains { $0 is EditorToolbarView })
    }

    func testClickWithoutDragSelectsWholeScreen() {
        click(at: CGPoint(x: 200, y: 200))
        XCTAssertEqual(canvas.selection, CGRect(x: 0, y: 0, width: 800, height: 600))
    }

    func testDrawingRectangleCreatesAnnotation() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))

        XCTAssertEqual(canvas.annotations.count, 1)
        guard case let .rectangle(rect) = canvas.annotations[0].kind else {
            return XCTFail("Expected rectangle")
        }
        XCTAssertEqual(rect.minX, 50, accuracy: 0.5)
        XCTAssertEqual(rect.minY, 50, accuracy: 0.5)
        XCTAssertEqual(rect.width, 150, accuracy: 0.5)
        XCTAssertEqual(rect.height, 100, accuracy: 0.5)
    }

    func testCommittedShapeCanBeSelectedMovedRestyledAndResized() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        XCTAssertEqual(canvas.selectedAnnotationID, canvas.annotations[0].id)

        press("g", keyCode: 5, modifiers: .command)
        canvas.toolbar(EditorToolbarView(), perform: .selectColor(.blue))
        XCTAssertEqual(canvas.annotations[0].color, .blue)

        canvas.toolbar(EditorToolbarView(), perform: .selectLineWidth(8))
        XCTAssertEqual(canvas.annotations[0].lineWidth, 8, accuracy: 0.01)

        guard case let .rectangle(rect) = canvas.annotations[0].kind else {
            return XCTFail("Expected rectangle")
        }
        // 矩形只画边框：拖动必须从描边处起手（避开缩放手柄），点内部不会选中标注
        let edge = CGPoint(x: 100 + rect.minX + rect.width * 0.25, y: 100 + rect.minY)
        drag(from: edge, to: CGPoint(x: edge.x + 40, y: edge.y + 20))
        guard case let .rectangle(moved) = canvas.annotations[0].kind else {
            return XCTFail("Expected rectangle")
        }
        XCTAssertEqual(moved.minX, rect.minX + 40, accuracy: 0.5)
        XCTAssertEqual(moved.minY, rect.minY + 20, accuracy: 0.5)

        let handle = CGPoint(x: 100 + moved.maxX, y: 100 + moved.midY)
        drag(from: handle, to: CGPoint(x: handle.x + 30, y: handle.y))
        guard case let .rectangle(resized) = canvas.annotations[0].kind else {
            return XCTFail("Expected rectangle")
        }
        XCTAssertEqual(resized.width, moved.width + 30, accuracy: 1.5)

        sendKey(keyCode: 51)
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertNil(canvas.selectedAnnotationID)
    }

    func testUndoAndRedo() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        canvas.undo(nil)
        XCTAssertTrue(canvas.annotations.isEmpty)
        canvas.redo(nil)
        XCTAssertEqual(canvas.annotations.count, 1)
    }

    func testUndoRestoresToolbarStyleFromSelectedAnnotation() throws {
        let previousColor = AppSettings.shared.toolColor
        defer { AppSettings.shared.toolColor = previousColor }
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        XCTAssertEqual(canvas.annotations.count, 1)
        // 样式只作用于移动工具下选中的标注：先切回移动工具再点选
        press("g", keyCode: 5, modifiers: .command)
        canvas.selectedAnnotationID = canvas.annotations[0].id
        let original = canvas.annotations[0].color
        let changed = original == RGBAColor.blue ? RGBAColor.red : RGBAColor.blue
        canvas.applyColor(changed)
        XCTAssertEqual(canvas.annotations[0].color, changed)
        XCTAssertEqual(canvas.currentColor, changed)
        canvas.undo(nil)
        XCTAssertEqual(canvas.annotations.count, 1)
        XCTAssertEqual(canvas.annotations[0].color, original)
        XCTAssertEqual(canvas.currentColor, original, "撤销后工具栏颜色应与选中标注一致")
        let undoCount = canvas.undoStackCount
        canvas.applyColor(original)
        XCTAssertEqual(canvas.undoStackCount, undoCount, "颜色已同步时再点相同色不应新增撤销记录")
    }

    func testNumberAndEraser() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("n", keyCode: 45, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        XCTAssertEqual(canvas.annotations.count, 1)
        if case let .number(_, value) = canvas.annotations[0].kind {
            XCTAssertEqual(value, 1)
        } else {
            XCTFail("Expected number annotation")
        }
        press("k", keyCode: 40, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        XCTAssertTrue(canvas.annotations.isEmpty)
    }

    func testTextEditingCommitsAnnotation() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.textField.stringValue = "Hello MyPaste"
        canvas.commitTextEditing()

        XCTAssertEqual(canvas.annotations.count, 1)
        guard case let .text(_, string, _, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(string, "Hello MyPaste")
        XCTAssertEqual(canvas.tool, .move)
        XCTAssertEqual(canvas.selectedTextID, canvas.annotations[0].id)
    }

    func testTextEditorClampKeepsBodyInsideSelection() throws {
        drag(from: CGPoint(x: 50, y: 40), to: CGPoint(x: 450, y: 340))
        let selection = try XCTUnwrap(canvas.selection)
        canvas.beginTextEditing(at: CGPoint(x: selection.width - 24, y: selection.height - 6))
        let box = try XCTUnwrap(canvas.textEditingBox)
        XCTAssertLessThanOrEqual(
            box.frame.maxY,
            selection.maxY + 0.5,
            "输入框底边（文字本体的底）不能落到选区外"
        )
        XCTAssertGreaterThanOrEqual(box.bodyOrigin.y, selection.minY - 0.5)
    }

    func testEmptyTextCommitDoesNotConsumeTextHint() throws {
        let original = AppSettings.shared.hasUsedTextAnnotation
        defer { AppSettings.shared.hasUsedTextAnnotation = original }
        AppSettings.shared.hasUsedTextAnnotation = false

        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("   ")
        canvas.commitTextEditing()

        XCTAssertEqual(canvas.annotations.count, 0, "空白提交不应留下文字标注")
        XCTAssertFalse(
            AppSettings.shared.hasUsedTextAnnotation,
            "没提交出文字时，文字引导还应保留"
        )
    }

    func testToolSwitchStartsANewNudgeUndo() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        press("g", keyCode: 5, modifiers: .command)
        click(at: CGPoint(x: 150, y: 200))

        sendKey(keyCode: 123)
        let afterFirstNudge = canvas.undoStackCount
        XCTAssertGreaterThan(afterFirstNudge, 0)

        canvas.selectTool(.pen)
        canvas.selectTool(.move)
        canvas.selectedAnnotationID = canvas.annotations[0].id
        sendKey(keyCode: 123)
        XCTAssertEqual(
            canvas.undoStackCount,
            afterFirstNudge + 1,
            "切走再切回移动工具后，下一次微调应另记一条撤销"
        )
    }

    func testMenuCopyWithoutAreaAsksForSelection() {
        canvas.selection = CGRect(x: 20, y: 20, width: 0, height: 0)
        canvas.copy(nil)
        XCTAssertEqual(canvas.currentToastText, "请先选择区域")
    }

    func testTextInputHintShowsUntilFirstTextIsCommitted() throws {
        let original = AppSettings.shared.hasUsedTextAnnotation
        defer { AppSettings.shared.hasUsedTextAnnotation = original }
        AppSettings.shared.hasUsedTextAnnotation = false

        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        XCTAssertEqual(canvas.currentToastText, SelectionCanvasView.textInputHintMessage, "首次选区应提示文字输入入口")

        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("Hello")
        canvas.commitTextEditing()
        XCTAssertTrue(AppSettings.shared.hasUsedTextAnnotation, "提交过文字后不再需要引导")
    }

    func testTextInputHintSkippedAfterFirstUse() {
        let original = AppSettings.shared.hasUsedTextAnnotation
        defer { AppSettings.shared.hasUsedTextAnnotation = original }
        AppSettings.shared.hasUsedTextAnnotation = true

        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        XCTAssertNil(canvas.currentToastText, "用过文字后不应再弹引导")
    }

    func testMultilineTextCommitsAndMatchesExportPreview() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("Hello\nMyPaste")
        canvas.commitTextEditing()
        guard case let .text(_, string, fontSize, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(string, "Hello\nMyPaste")
        let single = TextMetrics.textSize("Hello", fontSize: fontSize)
        let multi = TextMetrics.textSize(string, fontSize: fontSize)
        XCTAssertGreaterThan(multi.height, single.height + 8)

        let prepared = try XCTUnwrap(canvas.prepareForExport())
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: captured.image,
            selectionRect: prepared.selection,
            screenScale: captured.scale,
            annotations: prepared.annotations
        ))
        let layer = try XCTUnwrap(canvas.committedAnnotationLayer(
            for: prepared.selection,
            visibleAnnotations: prepared.annotations
        ))
        XCTAssertEqual(composed.height, layer.height)
        XCTAssertEqual(composed.width, layer.width)
    }

    func testLongWrappedLineCommitsLayoutMatchingExport() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 280, y: 360))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 60, y: 80))
        let box = try XCTUnwrap(canvas.textEditingBox)
        let long = String(repeating: "WrappingText ", count: 12)
        box.setText(long)
        let layoutWidth = box.layoutWidth
        XCTAssertGreaterThan(layoutWidth, 40)
        let editorHeight = box.frame.height
        canvas.commitTextEditing()
        guard case let .text(_, string, fontSize, wrapWidth) = canvas.annotations[0].kind else {
            return XCTFail("Expected wrapped text annotation")
        }
        XCTAssertEqual(string, long.trimmingCharacters(in: .whitespacesAndNewlines))
        let committedWrap = try XCTUnwrap(wrapWidth)
        XCTAssertEqual(committedWrap, layoutWidth, accuracy: 1)
        let metrics = TextMetrics.textSize(string, fontSize: fontSize, wrapWidth: committedWrap)
        XCTAssertGreaterThan(metrics.height, TextMetrics.textSize(string, fontSize: fontSize).height)
        XCTAssertLessThanOrEqual(metrics.width, ceil(committedWrap) + 0.5)
        XCTAssertGreaterThan(metrics.width, committedWrap * 0.4)

        let prepared = try XCTUnwrap(canvas.prepareForExport())
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: captured.image,
            selectionRect: prepared.selection,
            screenScale: captured.scale,
            annotations: prepared.annotations
        ))
        let layer = try XCTUnwrap(canvas.committedAnnotationLayer(
            for: prepared.selection,
            visibleAnnotations: prepared.annotations
        ))
        XCTAssertEqual(composed.height, layer.height)
        XCTAssertEqual(composed.width, layer.width)
        let exportRect = TextMetrics.textRect(origin: .zero, string: string, fontSize: fontSize, wrapWidth: committedWrap)
        XCTAssertGreaterThan(exportRect.height, editorHeight * 0.3)
    }

    func testMultilineEditorTextFieldGrowsWithLineCount() {
        let box = TextEditingBox(
            origin: .zero,
            width: 300,
            maxWidth: 300,
            fontSize: 20,
            color: .red,
            text: "Line1"
        )
        box.setText("Line1")
        let singleField = box.textField.frame.height
        let singleBox = box.frame.height
        XCTAssertGreaterThan(singleField, 10)
        box.setText("Line1\nLine2\nLine3")
        XCTAssertGreaterThan(box.frame.height, singleBox + 8)
        XCTAssertGreaterThan(
            box.textField.frame.height,
            singleField + 8,
            "编辑时文本域高度应随行数增长，不能只增高外框"
        )
        XCTAssertGreaterThan(box.textField.frame.height, box.frame.height * 0.4)
    }

    func testShortTextCommitsWithoutWrapWidthAndCanMoveToRightEdge() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("Hi")
        canvas.commitTextEditing()
        guard case let .text(origin, string, fontSize, wrapWidth) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(string, "Hi")
        XCTAssertNil(wrapWidth, "短文本不应保存 wrapWidth")
        let rect = TextMetrics.textRect(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth)
        XCTAssertLessThan(rect.width, 80)

        let center = CGPoint(x: 100 + rect.midX, y: 100 + rect.midY)
        drag(from: center, to: CGPoint(x: 490, y: center.y))
        guard case let .text(movedOrigin, _, _, movedWrap) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertNil(movedWrap)
        let moved = TextMetrics.textRect(origin: movedOrigin, string: string, fontSize: fontSize, wrapWidth: nil)
        XCTAssertEqual(moved.maxX, 400, accuracy: 2, "短文本应能拖到选区右缘")
    }

    func testExplicitNewlineKeepsWrapWidthAndReeditDoesNotWiden() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 280, y: 360))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 60, y: 80))
        let box = try XCTUnwrap(canvas.textEditingBox)
        let long = String(repeating: "WrappingText ", count: 12)
        box.setText(long)
        let originalLayout = box.layoutWidth
        canvas.commitTextEditing()
        guard case let .text(_, _, _, wrapWidth) = canvas.annotations[0].kind else {
            return XCTFail("Expected wrapped text")
        }
        let committedWrap = try XCTUnwrap(wrapWidth)
        XCTAssertEqual(committedWrap, originalLayout, accuracy: 1)

        let annotation = canvas.annotations[0]
        canvas.beginTextEditing(at: .zero, existing: annotation)
        let editor = try XCTUnwrap(canvas.textEditingBox)
        XCTAssertLessThanOrEqual(editor.layoutWidth, committedWrap + 1)
        XCTAssertLessThanOrEqual(
            editor.frame.width,
            committedWrap + TextMetrics.padding.width * 2 + 2,
            "再编辑已折行文字时不应把输入框扩到选区宽度"
        )
        canvas.commitTextEditing()
        guard case let .text(_, _, _, wrapAfter) = canvas.annotations[0].kind else {
            return XCTFail("Expected wrapped text")
        }
        XCTAssertEqual(try XCTUnwrap(wrapAfter), committedWrap, accuracy: 1)

        // 显式换行同样保留 wrapWidth
        canvas.annotations = []
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 60, y: 80))
        let multi = try XCTUnwrap(canvas.textEditingBox)
        multi.setText("Hello\nMyPaste")
        let newlineLayout = multi.layoutWidth
        canvas.commitTextEditing()
        guard case let .text(_, newlineString, _, newlineWrap) = canvas.annotations[0].kind else {
            return XCTFail("Expected multiline text")
        }
        XCTAssertEqual(newlineString, "Hello\nMyPaste")
        XCTAssertEqual(try XCTUnwrap(newlineWrap), newlineLayout, accuracy: 1)
    }

    func testUnwrappedTextHorizontalHandleSetsWrapWidth() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 160, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("Hello World Hello World")
        canvas.commitTextEditing()
        guard case let .text(_, string, fontSize, wrapBefore) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertNil(wrapBefore)
        press("g", keyCode: 5, modifiers: .command)
        canvas.selectedAnnotationID = canvas.annotations[0].id
        let bounds = canvas.annotations[0].contentBounds
        let undoBefore = canvas.undoStackCount
        let right = CGPoint(x: 100 + bounds.maxX, y: 100 + bounds.midY)
        drag(from: right, to: CGPoint(x: right.x + 40, y: right.y))
        guard case let .text(_, _, _, wrapAfterWiden) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertNil(wrapAfterWiden, "向右拉宽未折行文本不应改布局")
        XCTAssertEqual(canvas.undoStackCount, undoBefore, "无操作的横向缩放不应写入撤销")

        drag(from: right, to: CGPoint(x: right.x - (bounds.width * 0.55), y: right.y))
        guard case let .text(_, narrowedString, narrowedSize, wrapAfterNarrow) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(narrowedString, string)
        let wrap = try XCTUnwrap(wrapAfterNarrow, "向内拖动手柄应为未折行文本建立 wrapWidth")
        XCTAssertLessThan(wrap, bounds.width - TextMetrics.padding.width * 2)
        XCTAssertGreaterThan(
            TextMetrics.textSize(narrowedString, fontSize: narrowedSize, wrapWidth: wrap).height,
            TextMetrics.textSize(string, fontSize: fontSize).height
        )
        XCTAssertEqual(canvas.undoStackCount, undoBefore + 1)
        canvas.undo(nil)
        guard case let .text(_, _, _, wrapRestored) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertNil(wrapRestored)
    }

    func testShrinkingTextBoxRecomputesWrappedHeight() {
        let long = String(repeating: "ShrinkWrap ", count: 16)
        let box = TextEditingBox(
            origin: .zero,
            width: 600,
            maxWidth: 600,
            fontSize: 20,
            color: .red,
            text: long
        )
        box.setText(long)
        let widthBefore = box.frame.width
        let heightBefore = box.frame.height
        XCTAssertGreaterThan(widthBefore, 200)
        box.setAvailableWidth(140)
        XCTAssertLessThan(box.frame.width, widthBefore)
        XCTAssertLessThanOrEqual(box.frame.width, 140)
        XCTAssertGreaterThan(box.frame.height, heightBefore, "变窄后应按折行重算高度，避免文字被裁切")
    }

    func testSwitchingDrawingToolClearsSelectionSoStyleAppliesToDefaults() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        XCTAssertEqual(canvas.annotations.count, 1)
        XCTAssertNotNil(canvas.selectedAnnotationID)
        let original = canvas.annotations[0].color
        press("e", keyCode: 14, modifiers: .command)
        XCTAssertEqual(canvas.tool, Tool.ellipse)
        XCTAssertNil(canvas.selectedAnnotationID, "切换到绘制工具应取消上一笔的选中")
        let changed = original == RGBAColor.blue ? RGBAColor.red : RGBAColor.blue
        canvas.applyColor(changed)
        XCTAssertEqual(canvas.annotations[0].color, original, "新工具上的颜色应变默认值，不应改已有标注")
        XCTAssertEqual(canvas.currentColor, changed)
    }

    func testCancelTextEditingRestoresToolbarStyle() throws {
        let previousSize = AppSettings.shared.toolFontSize
        defer { AppSettings.shared.toolFontSize = previousSize }
        canvas.currentFontSize = 20
        AppSettings.shared.toolFontSize = 20
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("Hello")
        canvas.commitTextEditing()
        XCTAssertEqual(canvas.annotations.count, 1)
        XCTAssertEqual(canvas.currentFontSize, 20, accuracy: 0.01)
        let annotation = canvas.annotations[0]
        let local = CGPoint(x: 200 - (canvas.selection?.minX ?? 0), y: 200 - (canvas.selection?.minY ?? 0))
        canvas.beginTextEditing(at: local, existing: annotation)
        XCTAssertNotNil(canvas.textEditingBox)
        canvas.applyFontSize(32)
        XCTAssertEqual(canvas.currentFontSize, 32, accuracy: 0.01)
        canvas.cancelTextEditing()
        XCTAssertNil(canvas.textEditingBox)
        XCTAssertEqual(canvas.currentFontSize, 20, accuracy: 0.01, "取消编辑应恢复进入前的工具栏字号")
        guard case let .text(_, string, fontSize, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(string, "Hello")
        XCTAssertEqual(fontSize, 20, accuracy: 0.01)
    }

    func testZeroSizeSelectionPinShowsSelectAreaToast() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        canvas.selection = CGRect(x: 40, y: 40, width: 0, height: 20)
        canvas.toastText = nil
        canvas.requestPin()
        XCTAssertEqual(canvas.toastText, "请先选择区域")
        canvas.selection = CGRect(x: 40, y: 40, width: 20, height: 0)
        canvas.toastText = nil
        canvas.requestCopy()
        XCTAssertEqual(canvas.toastText, "请先选择区域")
    }


    func testFontSizeAppliesToEditingAndCommittedText() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.textField.stringValue = "Hello"

        canvas.toolbar(EditorToolbarView(), perform: .selectFontSize(32))
        XCTAssertNotNil(canvas.textEditingBox)
        XCTAssertEqual(box.fontSize, 32, accuracy: 0.01)
        XCTAssertEqual(box.textField.font?.pointSize ?? 0, 32, accuracy: 0.01)

        canvas.commitTextEditing()
        guard case let .text(_, _, committedSize, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(committedSize, 32, accuracy: 0.01)

        canvas.toolbar(EditorToolbarView(), perform: .selectFontSize(18))
        guard case let .text(_, _, resized, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(resized, 18, accuracy: 0.01)

        canvas.undo(nil)
        guard case let .text(_, _, restored, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(restored, 32, accuracy: 0.01)
    }

    func testDraggingInputBoxHeaderMovesText() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.textField.stringValue = "Hello MyPaste"

        let originalOrigin = box.frame.origin
        let header = CGPoint(x: originalOrigin.x + 20, y: originalOrigin.y + 8)
        drag(view: box, from: header, to: CGPoint(x: header.x + 30, y: header.y + 20))

        XCTAssertEqual(box.frame.origin.x, originalOrigin.x + 30, accuracy: 0.5)
        XCTAssertEqual(box.frame.origin.y, originalOrigin.y + 20, accuracy: 0.5)

        canvas.commitTextEditing()
        guard case let .text(origin, _, _, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(origin.x, 130, accuracy: 0.5)
        XCTAssertEqual(origin.y, 120, accuracy: 0.5)
    }

    func testCommittedTextCanBeMovedAndEdited() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.textField.stringValue = "Hello MyPaste"
        canvas.commitTextEditing()
        guard case let .text(before, _, _, wrapBefore) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }

        drag(from: CGPoint(x: 220, y: 220), to: CGPoint(x: 270, y: 250))
        guard case let .text(origin, _, fontSize, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        let textSize = TextMetrics.textRect(
            origin: .zero,
            string: "Hello MyPaste",
            fontSize: fontSize,
            wrapWidth: wrapBefore
        ).size
        let maxX = 400 - textSize.width
        let maxY = 300 - textSize.height
        XCTAssertEqual(origin.x, min(before.x + 50, max(0, maxX)), accuracy: 1)
        XCTAssertEqual(origin.y, min(before.y + 30, max(0, maxY)), accuracy: 1)

        let textRect = TextMetrics.textRect(origin: origin, string: "Hello MyPaste", fontSize: fontSize, wrapWidth: wrapBefore)
        let center = CGPoint(x: 100 + textRect.midX, y: 100 + textRect.midY)
        click(at: center)
        sendMouse(.leftMouseDown, at: center, clickCount: 2)
        sendMouse(.leftMouseUp, at: center, clickCount: 2)

        let editor = try XCTUnwrap(canvas.textEditingBox)
        XCTAssertEqual(editor.textField.stringValue, "Hello MyPaste")
        editor.textField.stringValue = "Updated"
        canvas.commitTextEditing()

        XCTAssertEqual(canvas.annotations.count, 1)
        guard case let .text(updatedOrigin, updatedString, _, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(updatedString, "Updated")
        XCTAssertEqual(updatedOrigin, origin)
    }

    func testResizeSelectionWithHandle() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        drag(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 500, y: 450))
        let selection = canvas.selection!
        XCTAssertEqual(selection.minX, 100, accuracy: 0.5)
        XCTAssertEqual(selection.minY, 100, accuracy: 0.5)
        XCTAssertEqual(selection.width, 400, accuracy: 0.5)
        XCTAssertEqual(selection.height, 350, accuracy: 0.5)
    }

    func testThinDragKeepsUserSelection() throws {
        // 宽/高不足 8pt 的有意细长拖选不应被替换为全屏选区
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 105))
        let selection = try XCTUnwrap(canvas.selection)
        XCTAssertEqual(selection.minX, 100, accuracy: 0.5)
        XCTAssertEqual(selection.minY, 100, accuracy: 0.5)
        XCTAssertEqual(selection.width, 200, accuracy: 0.5)
        XCTAssertEqual(selection.height, 8, accuracy: 0.5)
    }

    func testToolbarRelayoutsAfterReselecting() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        let toolbar = try XCTUnwrap(canvas.subviews.compactMap { $0 as? EditorToolbarView }.first)
        let firstFrame = toolbar.frame

        // 选区外按下会先隐藏工具栏，再拖出新选区；工具栏必须按新选区重新布局
        drag(from: CGPoint(x: 500, y: 450), to: CGPoint(x: 700, y: 550))
        XCTAssertEqual(try XCTUnwrap(canvas.selection), CGRect(x: 500, y: 450, width: 200, height: 100))
        XCTAssertNotEqual(toolbar.frame, firstFrame)
        XCTAssertEqual(toolbar.frame.maxX, 700, accuracy: 0.5)
        XCTAssertLessThan(toolbar.frame.maxY, 450)
    }

    func testArrowNudgeCoalescesIntoOneUndoStep() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.textField.stringValue = "Nudge"
        canvas.commitTextEditing()

        guard case let .text(original, _, fontSize, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        let textRect = TextMetrics.textRect(origin: original, string: "Nudge", fontSize: fontSize)
        click(at: CGPoint(x: 100 + textRect.midX, y: 100 + textRect.midY))

        sendKey(keyCode: 124)
        sendKey(keyCode: 124)
        sendKey(keyCode: 124)
        guard case let .text(nudged, _, _, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(nudged.x, original.x + 3, accuracy: 0.5)

        // 连续方向键微调合并为一条撤销记录：一次撤销回到起点且不删除文字
        canvas.undo(nil)
        XCTAssertEqual(canvas.annotations.count, 1)
        guard case let .text(restored, _, _, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(restored.x, original.x, accuracy: 0.5)
    }

    func testPrepareForExportComposesAnnotations() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        let prepared = try XCTUnwrap(canvas.prepareForExport())
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: captured.image,
            selectionRect: prepared.selection,
            screenScale: captured.scale,
            annotations: prepared.annotations
        ))
        XCTAssertEqual(composed.width, 800)
        XCTAssertEqual(composed.height, 600)
    }

    func testEffectiveScaleDerivesFromImage() {
        // HiDPI 缩放分辨率：图像实际像素与 backingScaleFactor 推算不一致时以图像为准
        XCTAssertEqual(
            CapturedScreen.effectiveScale(imageWidth: 3840, frameWidth: 1920, fallback: 2),
            2,
            accuracy: 0.001
        )
        XCTAssertEqual(
            CapturedScreen.effectiveScale(imageWidth: 2560, frameWidth: 1440, fallback: 2),
            2560.0 / 1440.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            CapturedScreen.effectiveScale(imageWidth: 1800, frameWidth: 1440, fallback: 2),
            1.25,
            accuracy: 0.001
        )
        XCTAssertEqual(
            CapturedScreen.effectiveScale(imageWidth: 0, frameWidth: 1440, fallback: 2),
            2,
            accuracy: 0.001
        )
    }

    func testPenDrawingCollectsPoints() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("b", keyCode: 11, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150), clickCount: 1)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 200, y: 180), clickCount: 1)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 260, y: 200), clickCount: 1)
        XCTAssertEqual(canvas.annotations.count, 0, "拖动中不应把未完成的笔画写入已提交标注")
        XCTAssertGreaterThanOrEqual(canvas.inProgressStrokePointCount, 3)
        sendMouse(.leftMouseUp, at: CGPoint(x: 260, y: 200), clickCount: 1)
        XCTAssertEqual(canvas.inProgressStrokePointCount, 0)
        XCTAssertEqual(canvas.annotations.count, 1)
        guard case let .pen(points) = canvas.annotations[0].kind else {
            return XCTFail("Expected pen annotation")
        }
        XCTAssertGreaterThanOrEqual(points.count, 3)
    }

    func testShiftConstrainsSquareAndArrowAngle() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150), clickCount: 1, modifiers: .shift)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 300, y: 210), clickCount: 1, modifiers: .shift)
        sendMouse(.leftMouseUp, at: CGPoint(x: 300, y: 210), clickCount: 1, modifiers: .shift)
        guard case let .rectangle(rect) = canvas.annotations[0].kind else {
            return XCTFail("Expected rectangle")
        }
        XCTAssertEqual(rect.width, rect.height, accuracy: 0.5)

        press("j", keyCode: 38, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 300), clickCount: 1, modifiers: .shift)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 300, y: 320), clickCount: 1, modifiers: .shift)
        sendMouse(.leftMouseUp, at: CGPoint(x: 300, y: 320), clickCount: 1, modifiers: .shift)
        guard case let .arrow(from, to) = canvas.annotations[1].kind else {
            return XCTFail("Expected arrow")
        }
        let angle = atan2(to.y - from.y, to.x - from.x) * 180 / .pi
        XCTAssertEqual(angle.truncatingRemainder(dividingBy: 45), 0, accuracy: 0.5)
    }

    func testRightClickCancelsStrokeButKeepsSession() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150), clickCount: 1)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 300, y: 250), clickCount: 1)
        canvas.rightMouseDown(with: NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!)
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertNotNil(canvas.selection)
        // 会话未取消：仍可继续绘制
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 220))
        XCTAssertEqual(canvas.annotations.count, 1)
    }

    func testArrowKeysNudgeSelection() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        sendKey(keyCode: 124)
        sendKey(keyCode: 125)
        let selection = try XCTUnwrap(canvas.selection)
        XCTAssertEqual(selection.origin.x, 101, accuracy: 0.5)
        XCTAssertEqual(selection.origin.y, 101, accuracy: 0.5)
        sendKey(keyCode: 123, modifiers: .option)
        XCTAssertEqual(try XCTUnwrap(canvas.selection).origin.x, 91, accuracy: 0.5)
    }

    func testUndoStackCappedAt50() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 700, y: 550))
        press("n", keyCode: 45, modifiers: .command)
        for index in 0..<55 {
            click(at: CGPoint(x: 120 + CGFloat(index) * 8, y: 150))
        }
        XCTAssertEqual(canvas.annotations.count, 55)
        for _ in 0..<50 { canvas.undo(nil) }
        XCTAssertEqual(canvas.annotations.count, 5)
        canvas.undo(nil)
        XCTAssertEqual(canvas.annotations.count, 5)
    }

    func testCachedAnnotationLayerRendersSameAsDirect() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 350, y: 280))
        press("n", keyCode: 45, modifiers: .command)
        click(at: CGPoint(x: 420, y: 350))

        func renderCanvas() throws -> CGImage {
            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            return try XCTUnwrap(rep.cgImage)
        }

        // 第一次渲染建立缓存位图层，第二次走缓存路径；两者必须像素一致
        let first = try renderCanvas()
        let second = try renderCanvas()
        XCTAssertEqual(first.width, second.width)
        XCTAssertEqual(first.height, second.height)
        let firstSampler = PixelSampler(image: first)
        let secondSampler = PixelSampler(image: second)
        var mismatches = 0
        for y in stride(from: 0, to: first.height, by: 3) {
            for x in stride(from: 0, to: first.width, by: 3) {
                let a = firstSampler.color(at: CGPoint(x: x, y: y))
                let b = secondSampler.color(at: CGPoint(x: x, y: y))
                if a != b { mismatches += 1 }
            }
        }
        XCTAssertEqual(mismatches, 0)

        // 缓存位图本身与导出合成器渲染的标注层一致（所见即所得）
        let selection = try XCTUnwrap(canvas.selection)
        let pixels = Geometry.pixelRect(for: selection, scale: captured.scale)
        let source = RenderSource(
            image: captured.image,
            originInImage: pixels.origin,
            pixelsPerPoint: captured.scale,
            selectionPixelSize: pixels.size
        )
        let cacheImage = try XCTUnwrap(canvas.renderAnnotationCache(
            canvas.annotations,
            selection: selection,
            source: source
        ))
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: captured.image,
            selectionRect: selection,
            screenScale: captured.scale,
            annotations: canvas.annotations
        ))
        XCTAssertEqual(cacheImage.width, composed.width)
        XCTAssertEqual(cacheImage.height, composed.height)
        // 序号圆心局部坐标 (320, 250)：中心被白色数字覆盖，取圆内左侧纯色区域；
        // 抽样多点而非单点，避免单点偶然一致掩盖渲染差异
        let cacheSampler = PixelSampler(image: cacheImage)
        let composedSampler = PixelSampler(image: composed)
        let expected = canvas.annotations[1].color
        for offsetY in stride(from: -4, through: 4, by: 2) {
            let dotPoint = CGPoint(x: 310 * captured.scale, y: (250 + CGFloat(offsetY)) * captured.scale)
            let cacheColor = try XCTUnwrap(cacheSampler.color(at: dotPoint))
            let composedColor = try XCTUnwrap(composedSampler.color(at: dotPoint))
            XCTAssertEqual(cacheColor.red, expected.red, accuracy: 0.08)
            XCTAssertEqual(cacheColor.green, expected.green, accuracy: 0.08)
            XCTAssertEqual(cacheColor.blue, expected.blue, accuracy: 0.08)
            XCTAssertEqual(composedColor.red, cacheColor.red, accuracy: 0.02)
            XCTAssertEqual(composedColor.green, cacheColor.green, accuracy: 0.02)
            XCTAssertEqual(composedColor.blue, cacheColor.blue, accuracy: 0.02)
        }
    }

    func testMovingSelectionResamplesMosaicCache() throws {
        // 底图左半红、右半蓝（像素坐标），马赛克效果依赖选区 origin 采样
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 1600,
            height: 1200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 800, y: 0, width: 800, height: 1200))
        let splitImage = try XCTUnwrap(context.makeImage())
        captured = CapturedScreen(screen: NSScreen.main ?? NSScreen.screens[0], image: splitImage, scale: 2)
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas

        // 马赛克不要铺满选区：点空白处移动选区，点标注则移动标注本身
        let mosaic = Annotation(kind: .mosaic(points: [CGPoint(x: 20, y: 40), CGPoint(x: 60, y: 40)]), color: .red, lineWidth: 4, mosaicMode: .pixel)
        let redSelection = CGRect(x: 100, y: 100, width: 200, height: 200)
        canvas.configureForSnapshot(
            selection: redSelection,
            annotations: [mosaic],
            tool: .move,
            color: .red,
            lineWidth: 4,
            withToolbar: false
        )
        let samplePoint = CGPoint(x: 80, y: 80)
        let first = try XCTUnwrap(canvas.committedAnnotationLayer(for: redSelection, visibleAnnotations: canvas.annotations))
        let firstColor = try XCTUnwrap(PixelSampler(image: first).color(at: samplePoint))
        XCTAssertGreaterThan(firstColor.red, 0.8)
        XCTAssertLessThan(firstColor.blue, 0.2)

        // 尺寸与标注集合不变，仅移动选区到蓝色区域：缓存必须按新 origin 重采样
        drag(from: CGPoint(x: 200, y: 200), to: CGPoint(x: 600, y: 200))
        let blueSelection = CGRect(x: 500, y: 100, width: 200, height: 200)
        XCTAssertEqual(canvas.selection, blueSelection)
        let second = try XCTUnwrap(canvas.committedAnnotationLayer(for: blueSelection, visibleAnnotations: canvas.annotations))
        let secondColor = try XCTUnwrap(PixelSampler(image: second).color(at: samplePoint))
        XCTAssertGreaterThan(secondColor.blue, 0.8)
        XCTAssertLessThan(secondColor.red, 0.2)
    }

    func testMosaicAtSelectionEdgeMatchesExportAfterResize() throws {
        let context = try XCTUnwrap(BitmapContext.make(width: 200, height: 100, colorSpace: CGColorSpaceCreateDeviceRGB()))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 101, height: 100))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 101, y: 0, width: 99, height: 100))
        let image = try XCTUnwrap(context.makeImage())
        let screen = CapturedScreen(screen: captured.screen, image: image, scale: 1)
        let view = SelectionCanvasView(captured: screen, mode: .edit)
        let stroke = Annotation(kind: .mosaic(points: [CGPoint(x: 49, y: 30)]), lineWidth: 4, mosaicMode: .pixel)
        // 同一原点缩窄选区：末块只剩 1px 红色，预览不能继续采到选区外的蓝色。
        for width: CGFloat in [80, 51] {
            let selection = CGRect(x: 50, y: 10, width: width, height: 60)
            let layer = try XCTUnwrap(view.committedAnnotationLayer(for: selection, visibleAnnotations: [stroke]))
            let exported = try XCTUnwrap(ImageComposer.compose(
                baseImage: image, selectionRect: selection, screenScale: 1, annotations: [stroke]
            ))
            let point = CGPoint(x: 50, y: 30)
            let preview = try XCTUnwrap(PixelSampler(image: layer).color(at: point))
            let output = try XCTUnwrap(PixelSampler(image: exported).color(at: point))
            XCTAssertEqual(preview.alpha, 1, accuracy: 0.01)
            XCTAssertEqual(preview.red, output.red, accuracy: 0.01)
            if width == 51 { XCTAssertGreaterThan(output.red, 0.99) }
        }
    }

    func testAnnotationCachePixelSizeMatchesExportRounding() throws {
        // 分数坐标 + 非整数 scale：缓存位图尺寸必须与导出裁剪的逐边舍入一致
        // scale 1.5 时 round(width*scale)=150 而逐边舍入=151，可区分两种策略
        let image = Self.makeImage(width: 1200, height: 900)
        captured = CapturedScreen(screen: NSScreen.main ?? NSScreen.screens[0], image: image, scale: 1.5)
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas

        let selection = CGRect(x: 10.3, y: 20.7, width: 100.2, height: 50.5)
        let annotation = Annotation(kind: .rectangle(CGRect(x: 5, y: 5, width: 40, height: 20)), color: .red)
        canvas.configureForSnapshot(
            selection: selection,
            annotations: [annotation],
            tool: .move,
            color: .red,
            lineWidth: 4,
            withToolbar: false
        )
        let layer = try XCTUnwrap(canvas.committedAnnotationLayer(for: selection, visibleAnnotations: canvas.annotations))
        let expected = Geometry.pixelRect(for: selection, scale: 1.5)
        XCTAssertEqual(layer.width, Int(expected.width))
        XCTAssertEqual(layer.height, Int(expected.height))
        XCTAssertEqual(layer.width, 151)
    }

    // MARK: - Enter 确认复制与选区外点击保护

    func testReturnAndKeypadEnterCopyAndFinishWhenSelectionExists() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        var copied: [CGSize] = []
        // canvas.session 是弱引用，测试期间必须留住会话
        withExtendedLifetime(attachSession(onCopy: { copied.append(CGSize(width: $0.image.width, height: $0.image.height)) })) {
            sendKey(keyCode: 36)
            XCTAssertEqual(copied.count, 1, "Return 应复制并结束截图")
            XCTAssertGreaterThan(copied[0].width, 0)
        }

        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        var keypadCopied = 0
        withExtendedLifetime(attachSession(onCopy: { _ in keypadCopied += 1 })) {
            sendKey(keyCode: 76)
            XCTAssertEqual(keypadCopied, 1, "小键盘 Enter 应复制并结束截图")
        }
    }

    func testEnterInColorPickerSamplesColorInsteadOfCopying() {
        let picker = SelectionCanvasView(captured: captured, mode: .colorPicker)
        picker.frame = canvas.frame
        window.contentView = picker
        canvas = picker

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        picker.colorPasteboard = pasteboard
        picker.configureForSnapshot(
            selection: nil,
            annotations: [],
            tool: .move,
            color: .red,
            lineWidth: 4,
            cursor: CGPoint(x: 200, y: 200),
            withToolbar: false
        )

        var copied = 0
        var picked: [String] = []
        // canvas.session 是弱引用，测试期间必须留住会话
        withExtendedLifetime(attachSession(
            onCopy: { _ in copied += 1 },
            onColorPicked: { picked.append($0) }
        )) {
            sendKey(keyCode: 36)
            XCTAssertEqual(copied, 0, "取色器里 Enter 不得结束截图或复制图像")
            XCTAssertEqual(picker.currentToastText?.hasPrefix("已复制颜色"), true)
            XCTAssertNotNil(pasteboard.string(forType: .string))

            let expectation = expectation(description: "color picked callback")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                XCTAssertEqual(picked.count, 1, "取色器 Enter 应采样并回调已选颜色")
                expectation.fulfill()
            }
            waitForExpectations(timeout: 1)
        }
    }

    func testEnterDuringTextEditingDoesNotConfirmCopy() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.textField.stringValue = "Still editing"

        var copied = 0
        withExtendedLifetime(attachSession(onCopy: { _ in copied += 1 })) {
            sendKey(keyCode: 36)
            sendKey(keyCode: 76)
            XCTAssertEqual(copied, 0, "文字输入中 Enter 不得复制并结束截图")
            XCTAssertNotNil(canvas.textEditingBox, "直接派发到画布的 Enter 不应结束文字输入")
            XCTAssertTrue(canvas.annotations.isEmpty)
        }
    }

    func testClickOutsideSelectionDoesNotClearAnnotationsOrUndo() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        XCTAssertEqual(canvas.annotations.count, 1)
        XCTAssertGreaterThan(canvas.undoStackCount, 0)
        let selection = try XCTUnwrap(canvas.selection)

        // 已有标注：选区外点击必须忽略，不能静默丢掉工作
        click(at: CGPoint(x: 500, y: 450))
        XCTAssertEqual(canvas.annotations.count, 1, "点选区外不得丢掉标注")
        XCTAssertGreaterThan(canvas.undoStackCount, 0, "点选区外不得清空撤销栈")
        XCTAssertEqual(canvas.selection, selection)
        XCTAssertEqual(canvas.currentToastText, SelectionCanvasView.cannotChangeSelectionMessage)

        // 撤销后标注为空，但重做栈仍在，同样不得靠点选区外丢掉
        canvas.undo(nil)
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertGreaterThan(canvas.redoStackCount, 0)
        click(at: CGPoint(x: 500, y: 450))
        XCTAssertGreaterThan(canvas.redoStackCount, 0, "点选区外不得丢掉重做栈")
        XCTAssertEqual(canvas.selection, selection)
        canvas.redo(nil)
        XCTAssertEqual(canvas.annotations.count, 1)
    }

    func testClickOutsideEmptySelectionCanReselect() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertEqual(canvas.undoStackCount, 0)
        drag(from: CGPoint(x: 500, y: 450), to: CGPoint(x: 700, y: 550))
        XCTAssertEqual(try XCTUnwrap(canvas.selection), CGRect(x: 500, y: 450, width: 200, height: 100))
        XCTAssertTrue(canvas.annotations.isEmpty)
    }

    func testClickOutsideSelectionDoesNothingWhenOptionDisabled() throws {
        let original = AppSettings.shared.clickOutsideSelectionSelectsFullScreen
        defer { AppSettings.shared.clickOutsideSelectionSelectsFullScreen = original }
        AppSettings.shared.clickOutsideSelectionSelectsFullScreen = false

        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        let selection = try XCTUnwrap(canvas.selection)

        click(at: CGPoint(x: 500, y: 450))
        XCTAssertEqual(canvas.selection, selection, "选项关闭时单击选区外不得改选区")
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertEqual(canvas.undoStackCount, 0)
    }

    func testClickOutsideSelectionSelectsWholeScreenWhenOptionEnabled() {
        let original = AppSettings.shared.clickOutsideSelectionSelectsFullScreen
        defer { AppSettings.shared.clickOutsideSelectionSelectsFullScreen = original }
        AppSettings.shared.clickOutsideSelectionSelectsFullScreen = true

        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        click(at: CGPoint(x: 500, y: 450))
        XCTAssertEqual(canvas.selection, canvas.bounds, "开启后单击选区外应改为全屏")
    }

    // MARK: - v1.4 回归：样式误改 / 位图重建 / 撤销选中 / 命中优先级

    func testStyleChangeInDrawingToolDoesNotModifyLastStroke() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("j", keyCode: 38, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        XCTAssertEqual(canvas.annotations.count, 1)
        let originalColor = canvas.annotations[0].color
        let originalWidth = canvas.annotations[0].lineWidth

        // 仍在箭头绘制工具里改样式：作用于下一笔，不能回改刚画完的形状
        canvas.toolbar(EditorToolbarView(), perform: .selectColor(.blue))
        canvas.toolbar(EditorToolbarView(), perform: .selectLineWidth(8))
        XCTAssertEqual(canvas.annotations[0].color, originalColor, "绘制工具下改颜色不应回改上一笔")
        XCTAssertEqual(canvas.annotations[0].lineWidth, originalWidth, "绘制工具下改线宽不应回改上一笔")

        // 切回移动工具后再改，才作用到选中的标注
        press("g", keyCode: 5, modifiers: .command)
        canvas.toolbar(EditorToolbarView(), perform: .selectColor(.blue))
        XCTAssertEqual(canvas.annotations[0].color, .blue, "移动工具下改颜色应作用于选中标注")
    }

    func testDrawingRectangleOrEllipseSwitchesToMoveAndAllowsRestyling() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        XCTAssertEqual(canvas.tool, .move, "画完矩形后应自动切回移动工具")
        XCTAssertEqual(canvas.selectedAnnotationID, canvas.annotations[0].id)
        canvas.toolbar(EditorToolbarView(), perform: .selectColor(.green))
        canvas.toolbar(EditorToolbarView(), perform: .selectLineWidth(8))
        XCTAssertEqual(canvas.annotations[0].color, .green)
        XCTAssertEqual(canvas.annotations[0].lineWidth, 8, accuracy: 0.01)

        press("e", keyCode: 14, modifiers: .command)
        drag(from: CGPoint(x: 160, y: 160), to: CGPoint(x: 280, y: 240))
        XCTAssertEqual(canvas.tool, .move, "画完椭圆后应自动切回移动工具")
        XCTAssertEqual(canvas.selectedAnnotationID, canvas.annotations[1].id)
        canvas.toolbar(EditorToolbarView(), perform: .selectColor(.orange))
        canvas.toolbar(EditorToolbarView(), perform: .selectLineWidth(6))
        XCTAssertEqual(canvas.annotations[1].color, .orange)
        XCTAssertEqual(canvas.annotations[1].lineWidth, 6, accuracy: 0.01)
    }

    func testMosaicBrushCollectsPoints() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("d", keyCode: 2, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150), clickCount: 1)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 200, y: 180), clickCount: 1)
        sendMouse(.leftMouseDragged, at: CGPoint(x: 260, y: 200), clickCount: 1)
        XCTAssertEqual(canvas.annotations.count, 0, "涂抹中不应提前提交马赛克标注")
        XCTAssertGreaterThanOrEqual(canvas.inProgressStrokePointCount, 3)
        sendMouse(.leftMouseUp, at: CGPoint(x: 260, y: 200), clickCount: 1)
        XCTAssertEqual(canvas.inProgressStrokePointCount, 0)
        XCTAssertEqual(canvas.annotations.count, 1)
        guard case let .mosaic(points) = canvas.annotations[0].kind else {
            return XCTFail("Expected brushed mosaic annotation")
        }
        XCTAssertGreaterThanOrEqual(points.count, 3)
    }

    func testClickingAnnotationKeepsCachedAnnotationLayer() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 350, y: 280))
        press("g", keyCode: 5, modifiers: .command)

        func renderCanvas() throws {
            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
        }
        try renderCanvas()
        let before = canvas.annotationLayerRenderCount
        click(at: CGPoint(x: 150, y: 200))
        XCTAssertNotNil(canvas.selectedAnnotationID, "应选中矩形")
        try renderCanvas()
        XCTAssertEqual(canvas.annotationLayerRenderCount, before, "点击标注不应丢弃整张选区标注位图")
    }

    func testUndoAfterDeleteRestoresSelection() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        press("g", keyCode: 5, modifiers: .command)
        click(at: CGPoint(x: 150, y: 200))
        XCTAssertNotNil(canvas.selectedAnnotationID)
        sendKey(keyCode: 51)
        XCTAssertTrue(canvas.annotations.isEmpty)
        XCTAssertNil(canvas.selectedAnnotationID)

        canvas.undo(nil)
        XCTAssertEqual(canvas.annotations.count, 1)
        XCTAssertEqual(canvas.selectedAnnotationID, canvas.annotations[0].id, "撤销后应恢复选中")
        XCTAssertEqual(canvas.currentColor, canvas.annotations[0].color, "撤销后工具栏样式应与选中标注一致")
    }

    func testUnfilledRectangleDoesNotStealSelectionFromInnerAnnotation() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("j", keyCode: 38, modifiers: .command)
        drag(from: CGPoint(x: 200, y: 200), to: CGPoint(x: 300, y: 250))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 350, y: 300))
        press("g", keyCode: 5, modifiers: .command)

        // 点框内的箭头：后画的未填充矩形不应抢走选中
        click(at: CGPoint(x: 250, y: 225))
        guard let selected = canvas.selectedAnnotation,
              case .arrow = selected.kind else {
            return XCTFail("应选中箭头，而不是后画的未填充矩形")
        }
    }

    func testMovingTextWiderThanSelectionKeepsItInsideSelection() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 300))
        press("t", keyCode: 17, modifiers: .command)
        click(at: CGPoint(x: 120, y: 150))
        let box = try XCTUnwrap(canvas.textEditingBox)
        box.setText("Hello")
        canvas.commitTextEditing()
        XCTAssertEqual(canvas.annotations.count, 1)

        // 放大字号：文字变得比选区宽
        canvas.toolbar(EditorToolbarView(), perform: .selectFontSize(120))
        let selectionWidth = try XCTUnwrap(canvas.selection).width
        XCTAssertGreaterThan(canvas.annotations[0].contentBounds.width, selectionWidth, "文字应比选区宽")

        // 方向键微调 1px：不能把文字推出选区
        sendKey(keyCode: 123)
        guard case let .text(origin, _, _, _) = canvas.annotations[0].kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertGreaterThanOrEqual(origin.x, -0.5, "文字不应被反向推出选区")
    }

    func testChangingSelectionClearsStaleAnnotationEditingState() {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        // 拖动态残留：覆盖层、快照、微调标记还挂在画布上
        canvas.movingAnnotationOverlay = canvas.annotations[0]
        canvas.movingAnnotationSnapshot = canvas.annotations
        canvas.movingAnnotationDidChange = true
        canvas.nudgingSelectedAnnotation = true

        canvas.resetSelection()
        XCTAssertNil(canvas.movingAnnotationOverlay, "重置选区必须清掉拖动覆盖层")
        XCTAssertNil(canvas.movingAnnotationSnapshot)
        XCTAssertFalse(canvas.movingAnnotationDidChange)
        XCTAssertFalse(canvas.nudgingSelectedAnnotation)
        XCTAssertTrue(canvas.undoStack.isEmpty)
        XCTAssertNil(canvas.selectedAnnotationID)

        canvas.requestSelectWholeScreen()
        XCTAssertEqual(canvas.selection, canvas.bounds)
        XCTAssertNil(canvas.movingAnnotationOverlay)
        XCTAssertTrue(canvas.undoStack.isEmpty)
    }

    // MARK: - Event helpers

    @discardableResult
    private func attachSession(
        onCopy: @escaping (CaptureResult) -> Void = { _ in },
        onColorPicked: @escaping (String) -> Void = { _ in }
    ) -> CaptureSession {
        let session = CaptureSession(
            capturedScreens: [],
            mode: canvas.mode,
            callbacks: CaptureSession.Callbacks(
                onCopy: onCopy,
                onPin: { _ in },
                onSaved: { _, _ in },
                onSaveFailed: { _ in },
                onCancel: {},
                onColorPicked: onColorPicked,
                onClosed: {}
            )
        )
        canvas.session = session
        return session
    }

    private func drag(from: CGPoint, to: CGPoint) {
        sendMouse(.leftMouseDown, at: from, clickCount: 1)
        sendMouse(.leftMouseDragged, at: to, clickCount: 1)
        sendMouse(.leftMouseUp, at: to, clickCount: 1)
    }

    private func click(at point: CGPoint) {
        sendMouse(.leftMouseDown, at: point, clickCount: 1)
        sendMouse(.leftMouseUp, at: point, clickCount: 1)
    }

    private func sendMouse(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = makeMouseEvent(type, at: point, clickCount: clickCount, modifiers: modifiers) else {
            XCTFail("Failed to create mouse event")
            return
        }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: break
        }
    }

    private func drag(view: NSView, from: CGPoint, to: CGPoint) {
        guard let down = makeMouseEvent(.leftMouseDown, at: from, clickCount: 1),
              let moved = makeMouseEvent(.leftMouseDragged, at: to, clickCount: 1),
              let up = makeMouseEvent(.leftMouseUp, at: to, clickCount: 1)
        else {
            XCTFail("Failed to create mouse events")
            return
        }
        view.mouseDown(with: down)
        view.mouseDragged(with: moved)
        view.mouseUp(with: up)
    }

    private func makeMouseEvent(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int, modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        let windowPoint = CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 600) - point.y)
        return NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        )
    }

    private func sendKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ) else {
            XCTFail("Failed to create key event")
            return
        }
        canvas.keyDown(with: event)
    }

    private func press(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: character,
            charactersIgnoringModifiers: character,
            isARepeat: false,
            keyCode: keyCode
        ) else {
            XCTFail("Failed to create key event")
            return
        }
        canvas.keyDown(with: event)
    }

    private static func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.19, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.systemOrange.cgColor)
        context.fill(CGRect(x: 100, y: 100, width: 400, height: 300))
        return context.makeImage()!
    }
}
