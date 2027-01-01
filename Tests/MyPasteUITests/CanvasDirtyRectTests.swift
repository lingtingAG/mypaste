import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 拖动期局部脏区的回归测试。
/// 脏区漏标会在画布上留下残影（旧描边 / 旧角标 / 旧笔画 / 旧选中框），
/// 标得过大则退回整屏重绘（实测 2x 整屏约 7ms，局部约 0.2ms）。
@MainActor
final class CanvasDirtyRectTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SelectionCanvasView!
    private var captured: CapturedScreen!
    private var originalLastTool: Tool = .move
    private var originalShowMagnifier = true
    private var originalLineWidth: CGFloat = 4

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        originalLastTool = AppSettings.shared.lastTool
        originalShowMagnifier = AppSettings.shared.showMagnifier
        originalLineWidth = AppSettings.shared.toolLineWidth
        AppSettings.shared.lastTool = .move
        AppSettings.shared.showMagnifier = true
        AppSettings.shared.toolLineWidth = 4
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
        AppSettings.shared.lastTool = originalLastTool
        AppSettings.shared.showMagnifier = originalShowMagnifier
        AppSettings.shared.toolLineWidth = originalLineWidth
        window?.close()
        canvas = nil
        window = nil
        captured = nil
        super.tearDown()
    }

    // MARK: - 选区

    func testCreatingSelectionInvalidatesEverythingThatChanges() throws {
        canvas.tool = .mosaic
        XCTAssertFalse(canvas.shouldDrawMosaicCursorRing, "拖选截图范围前不得显示马赛克笔刷圆环")
        let start = CGPoint(x: 200, y: 200)
        sendMouse(.leftMouseDown, at: start)
        var previousSelection = try XCTUnwrap(canvas.selection)
        var previousCursor = start
        for point in [CGPoint(x: 240, y: 230), CGPoint(x: 320, y: 300), CGPoint(x: 400, y: 360)] {
            let oldBadge = canvas.sizeBadgeLayout(for: previousSelection).pill
            sendMouse(.leftMouseDragged, at: point)
            XCTAssertFalse(canvas.shouldDrawMosaicCursorRing, "拖选截图范围时不得显示马赛克笔刷圆环")
            let current = try XCTUnwrap(canvas.selection)
            let rects = canvas.lastDragInvalidationRects
            XCTAssertFalse(rects.isEmpty)
            assertSelectionChangeCovered(old: previousSelection, new: current, by: rects)
            assertCovered(oldBadge, by: rects, label: "旧尺寸角标")
            assertCovered(canvas.sizeBadgeLayout(for: current).pill, by: rects, label: "新尺寸角标")
            let oldLoupe = SelectionCanvasView.magnifierUnionRect(for: previousCursor, in: canvas.bounds.size)
            let newLoupe = SelectionCanvasView.magnifierUnionRect(for: point, in: canvas.bounds.size)
            assertCovered(oldLoupe, by: rects, label: "旧放大镜")
            assertCovered(newLoupe, by: rects, label: "新放大镜")
            previousSelection = current
            previousCursor = point
        }
        sendMouse(.leftMouseUp, at: previousCursor)
    }

    func testCreatingSelectionDoesNotInvalidateWholeScreen() throws {
        sendMouse(.leftMouseDown, at: CGPoint(x: 200, y: 200))
        sendMouse(.leftMouseDragged, at: CGPoint(x: 400, y: 360))
        let area = canvas.lastDragInvalidationRects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertLessThan(area, canvas.bounds.width * canvas.bounds.height * 0.6)
        sendMouse(.leftMouseUp, at: CGPoint(x: 400, y: 360))
    }

    func testMovingSelectionInvalidatesUnionOfOldAndNew() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        sendMouse(.leftMouseDown, at: CGPoint(x: 250, y: 200))
        var previous = try XCTUnwrap(canvas.selection)
        for point in [CGPoint(x: 262, y: 212), CGPoint(x: 300, y: 260)] {
            sendMouse(.leftMouseDragged, at: point)
            let current = try XCTUnwrap(canvas.selection)
            let rects = canvas.lastDragInvalidationRects
            assertSelectionChangeCovered(old: previous, new: current, by: rects)
            assertCovered(canvas.sizeBadgeLayout(for: previous).pill, by: rects, label: "旧尺寸角标")
            assertCovered(canvas.sizeBadgeLayout(for: current).pill, by: rects, label: "新尺寸角标")
            previous = current
        }
        sendMouse(.leftMouseUp, at: CGPoint(x: 300, y: 260))
    }

    func testChangedBandsCoverSymmetricDifferenceAndSkipIntersection() {
        let old = CGRect(x: 100, y: 100, width: 200, height: 100)
        let new = CGRect(x: 100, y: 100, width: 260, height: 180)
        let bands = SelectionCanvasView.changedBands(from: old, to: new, margin: 4)
        XCTAssertEqual(bands.count, 2)
        let intersection = old.intersection(new)
        // 差集必须被完整覆盖
        assertCovered(old.union(new), by: bands, label: "并集", excluding: intersection)
        // 交集内部（留出 margin）不该被标脏：这就是省下来的重绘面积
        let inner = intersection.insetBy(dx: 10, dy: 10)
        XCTAssertFalse(bands.contains { $0.intersects(inner) })
    }

    func testChangedBandsHandleDisjointRects() {
        let old = CGRect(x: 100, y: 100, width: 100, height: 100)
        let new = CGRect(x: 400, y: 400, width: 80, height: 60)
        let bands = SelectionCanvasView.changedBands(from: old, to: new, margin: 4)
        XCTAssertEqual(bands.count, 1)
        assertCovered(old.union(new), by: bands, label: "并集")
    }

    // MARK: - 绘制

    func testDrawingShapeInvalidatesOldAndNewPreview() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        let selection = try XCTUnwrap(canvas.selection)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150))
        var previous = try XCTUnwrap(canvas.previewAnnotation).drawnBounds
            .offsetBy(dx: selection.minX, dy: selection.minY)
        for point in [CGPoint(x: 200, y: 180), CGPoint(x: 320, y: 260)] {
            sendMouse(.leftMouseDragged, at: point)
            let current = try XCTUnwrap(canvas.previewAnnotation).drawnBounds
                .offsetBy(dx: selection.minX, dy: selection.minY)
            let rects = canvas.lastDragInvalidationRects
            assertCovered(previous, by: rects, label: "旧预览")
            assertCovered(current, by: rects, label: "新预览")
            previous = current
        }
        sendMouse(.leftMouseUp, at: CGPoint(x: 320, y: 260))
    }

    func testPenStrokeInvalidatesGrowingStroke() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("b", keyCode: 11, modifiers: .command)
        let selection = try XCTUnwrap(canvas.selection)
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150))
        var previous = try XCTUnwrap(canvas.previewAnnotation).drawnBounds
            .offsetBy(dx: selection.minX, dy: selection.minY)
        for point in [CGPoint(x: 190, y: 170), CGPoint(x: 260, y: 240), CGPoint(x: 330, y: 300)] {
            sendMouse(.leftMouseDragged, at: point)
            let current = try XCTUnwrap(canvas.previewAnnotation).drawnBounds
                .offsetBy(dx: selection.minX, dy: selection.minY)
            let rects = canvas.lastDragInvalidationRects
            assertCovered(previous, by: rects, label: "旧笔画")
            assertCovered(current, by: rects, label: "新笔画")
            previous = current
        }
        sendMouse(.leftMouseUp, at: CGPoint(x: 330, y: 300))
    }

    /// 荧光笔按 max(8, lineWidth * 3.6) 画：线宽大时 `bounds` 偏小，脏区必须按真实线宽取。
    func testMarkerStrokeWithLargeLineWidthInvalidatesActualStrokeWidth() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        canvas.applyLineWidth(12)
        press("i", keyCode: 34, modifiers: .command)
        let selection = try XCTUnwrap(canvas.selection)
        sendMouse(.leftMouseDown, at: CGPoint(x: 200, y: 200))
        sendMouse(.leftMouseDragged, at: CGPoint(x: 260, y: 220))
        let annotation = try XCTUnwrap(canvas.previewAnnotation)
        XCTAssertEqual(annotation.lineWidth, 12, accuracy: 0.01)
        let actualHalfWidth: CGFloat = max(8, 12 * 3.6) / 2
        let required = annotation.contentBounds
            .offsetBy(dx: selection.minX, dy: selection.minY)
            .insetBy(dx: -actualHalfWidth, dy: -actualHalfWidth)
        assertCovered(required, by: canvas.lastDragInvalidationRects, label: "荧光笔真实线宽")
        // 旧 bounds（只按 lineWidth 外扩）盖不住真实笔迹，drawnBounds 才够
        let edgePoint = CGPoint(
            x: annotation.contentBounds.minX - actualHalfWidth + 0.5,
            y: annotation.contentBounds.midY
        )
        XCTAssertTrue(annotation.drawnBounds.contains(edgePoint))
        XCTAssertFalse(annotation.bounds.contains(edgePoint))
        sendMouse(.leftMouseUp, at: CGPoint(x: 260, y: 220))
    }

    func testMarkerTileCoversDrawnBoundsNotClippedToHitBounds() throws {
        let selection = CGRect(x: 100, y: 100, width: 400, height: 300)
        let marker = Annotation(
            kind: .marker(points: [CGPoint(x: 80, y: 120), CGPoint(x: 220, y: 120)]),
            color: .red,
            lineWidth: 12
        )
        let pixels = Geometry.pixelRect(for: selection, scale: captured.scale)
        let source = RenderSource(
            image: captured.image,
            originInImage: pixels.origin,
            pixelsPerPoint: captured.scale,
            selectionPixelSize: pixels.size
        )
        let tile = try XCTUnwrap(canvas.renderAnnotationTile([marker], selection: selection, source: source))
        let tileHeightPoints = CGFloat(tile.image.height) / captured.scale
        XCTAssertGreaterThanOrEqual(
            tileHeightPoints,
            marker.drawnBounds.height,
            "瓦片必须覆盖荧光笔的真实绘制范围（drawnBounds），不能按 bounds 裁切"
        )
        XCTAssertGreaterThan(tileHeightPoints, marker.bounds.height + 8)
    }

    func testMouseExitedWindowHighlightCoversExtendedTitlePill() throws {
        let narrowWindow = DetectedWindow(
            windowID: 42,
            ownerName: "A Very Long Application Name",
            windowName: "Document With A Long Title",
            localRect: CGRect(x: 40, y: 60, width: 50, height: 40),
            cocoaRect: .zero
        )
        let expected = canvas.conservativeWindowHighlightRect(narrowWindow)
        XCTAssertGreaterThan(expected.width, narrowWindow.localRect.width + 20)
        canvas.hoveredWindow = narrowWindow
        canvas.mouseExited(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved,
            location: CGPoint(x: 100, y: 100),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )))
        assertCovered(expected, by: canvas.lastDragInvalidationRects, label: "窄窗长标题高亮胶囊")
    }

    func testPenStrokeInvalidatesOnlyChangedTailSegment() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 600, y: 500))
        press("b", keyCode: 11, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 120, y: 120))
        for point in [
            CGPoint(x: 180, y: 150),
            CGPoint(x: 240, y: 180),
            CGPoint(x: 300, y: 210),
            CGPoint(x: 360, y: 240),
            CGPoint(x: 420, y: 270),
        ] {
            sendMouse(.leftMouseDragged, at: point)
        }
        let rects = canvas.lastDragInvalidationRects
        XCTAssertFalse(rects.isEmpty)
        XCTAssertTrue(
            rects.contains { $0.contains(CGPoint(x: 420, y: 270)) },
            "最新笔画端点必须在脏区内"
        )
        XCTAssertFalse(
            rects.contains { $0.contains(CGPoint(x: 120, y: 120)) },
            "未变化的起始笔画段不应在每次拖笔时被重新标脏"
        )
        sendMouse(.leftMouseUp, at: CGPoint(x: 420, y: 270))
    }

    // MARK: - 拖动标注

    func testMovingAnnotationInvalidatesOverlayAndSelectionChrome() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 150, y: 150), to: CGPoint(x: 300, y: 250))
        press("g", keyCode: 5, modifiers: .command)
        let selection = try XCTUnwrap(canvas.selection)
        XCTAssertEqual(canvas.annotations.count, 1)

        // 点在矩形描边上开始拖动
        sendMouse(.leftMouseDown, at: CGPoint(x: 150, y: 150))
        var previous = try XCTUnwrap(canvas.annotations.first)
        for point in [CGPoint(x: 162, y: 165), CGPoint(x: 200, y: 210)] {
            sendMouse(.leftMouseDragged, at: point)
            let overlay = try XCTUnwrap(canvas.movingAnnotationOverlay)
            let rects = canvas.lastDragInvalidationRects
            for (label, annotation) in [("旧标注", previous), ("新标注", overlay)] {
                assertCovered(
                    annotation.drawnBounds.offsetBy(dx: selection.minX, dy: selection.minY),
                    by: rects,
                    label: label
                )
                assertCovered(
                    annotation.contentBounds
                        .offsetBy(dx: selection.minX, dy: selection.minY)
                        .insetBy(dx: -9, dy: -9),
                    by: rects,
                    label: "\(label)选中框"
                )
            }
            previous = overlay
        }
        sendMouse(.leftMouseUp, at: CGPoint(x: 200, y: 210))
        XCTAssertNotNil(canvas.selectedAnnotationID)
    }

    // MARK: - Helpers

    /// 选区变化时真正会变的像素必须全部落在脏区内：
    /// 遮罩变化（旧 / 新选区的对称差）+ 描边环的新旧差异（描边 2pt，按 3pt 环取样）。
    /// 未变化的描边（两条边重合）不必标脏，所以按「是否变化」判断而不是按整块选区。
    private func assertSelectionChangeCovered(
        old: CGRect,
        new: CGRect,
        by rects: [CGRect],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let union = old.union(new)
        let intersection = old.intersection(new)
        let sample = union.insetBy(dx: -4, dy: -4).intersection(canvas.bounds)
        guard !sample.isNull, sample.width > 0, sample.height > 0 else { return }
        let ring: (CGRect) -> (CGPoint) -> Bool = { rect in
            { point in
                rect.insetBy(dx: -3, dy: -3).contains(point) && !rect.insetBy(dx: 3, dy: 3).contains(point)
            }
        }
        let inOldRing = ring(old)
        let inNewRing = ring(new)
        let step: CGFloat = 3
        var y = sample.minY
        while y <= sample.maxY {
            var x = sample.minX
            while x <= sample.maxX {
                let point = CGPoint(x: min(x, sample.maxX - 0.01), y: min(y, sample.maxY - 0.01))
                let dimmingChanged = union.contains(point) && !intersection.contains(point)
                let outlineChanged = inOldRing(point) != inNewRing(point)
                if dimmingChanged || outlineChanged {
                    if !rects.contains(where: { $0.contains(point) }) {
                        XCTFail("选区变化点 \(point) 不在任何脏区内（脏区 \(rects)）", file: file, line: line)
                        return
                    }
                }
                x += step
            }
            y += step
        }
    }

    private func assertCovered(
        _ required: CGRect,
        by rects: [CGRect],
        label: String,
        excluding: CGRect? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let clipped = required.intersection(canvas.bounds)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return }
        let step: CGFloat = 4
        var y = clipped.minY
        while y <= clipped.maxY {
            var x = clipped.minX
            while x <= clipped.maxX {
                let point = CGPoint(x: min(x, clipped.maxX - 0.01), y: min(y, clipped.maxY - 0.01))
                if let excluding, excluding.contains(point) {
                    x += step
                    continue
                }
                if !rects.contains(where: { $0.contains(point) }) {
                    XCTFail("\(label)：点 \(point) 不在任何脏区内（脏区 \(rects)）", file: file, line: line)
                    return
                }
                x += step
            }
            y += step
        }
    }

    private func drag(from: CGPoint, to: CGPoint) {
        sendMouse(.leftMouseDown, at: from)
        sendMouse(.leftMouseDragged, at: to)
        sendMouse(.leftMouseUp, at: to)
    }

    private func sendMouse(_ type: NSEvent.EventType, at point: CGPoint) {
        let windowPoint = CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 600) - point.y)
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else {
            return XCTFail("Failed to create mouse event")
        }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: break
        }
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
            return XCTFail("Failed to create key event")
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
