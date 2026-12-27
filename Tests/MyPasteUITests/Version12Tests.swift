import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// v1.2 性能与存储优化的回归测试。
@MainActor
final class Version12Tests: XCTestCase {
    private var originalMagnifier = true
    private var originalPinLimit = 20

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        originalMagnifier = AppSettings.shared.showMagnifier
        originalPinLimit = AppSettings.shared.pinLimit
    }

    override func tearDown() {
        AppSettings.shared.showMagnifier = originalMagnifier
        AppSettings.shared.pinLimit = originalPinLimit
        super.tearDown()
    }

    func testPixelSamplingDoesNotAllocateFullScreenBuffer() throws {
        AppSettings.shared.showMagnifier = false
        let edit = SelectionCanvasView(captured: try makeCaptured(), mode: .edit)
        AppSettings.shared.showMagnifier = true
        let picker = SelectionCanvasView(captured: try makeCaptured(), mode: .colorPicker)
        // v1.3：取色改为按需单像素采样，常驻缓冲与源图尺寸无关，
        // 放大镜开关不再决定是否分配整屏 RGBA 拷贝。
        // 断言用真实占用上界，不能写成恒真常量
        XCTAssertLessThanOrEqual(edit.pixelSampler.residentPixelCount, 1)
        XCTAssertLessThanOrEqual(picker.pixelSampler.residentPixelCount, 1)
    }

    func testCursorDirtyRectsCoverBothCursorsAndStaySmall() throws {
        AppSettings.shared.showMagnifier = true
        let canvas = SelectionCanvasView(captured: try makeCaptured())
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let old = CGPoint(x: 100, y: 100)
        let new = CGPoint(x: 300, y: 200)
        let rects = canvas.cursorDirtyRects(old: old, new: new)

        XCTAssertFalse(rects.isEmpty)
        // 十字线横贯全屏，旧 / 新光标都必须落在脏区内，否则会留下残影
        XCTAssertTrue(rects.contains { $0.contains(old) })
        XCTAssertTrue(rects.contains { $0.contains(new) })
        let total = rects.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        XCTAssertLessThan(total, canvas.bounds.width * canvas.bounds.height * 0.3)
    }

    func testColorPickerMouseMoveInvalidatesCursorDirtyRects() throws {
        AppSettings.shared.showMagnifier = true
        let canvas = SelectionCanvasView(captured: try makeCaptured(), mode: .colorPicker)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.close() }

        let first = CGPoint(x: 100, y: 100)
        let second = CGPoint(x: 300, y: 200)
        canvas.mouseMoved(with: try XCTUnwrap(Self.mouseEvent(.mouseMoved, at: first, in: window)))
        canvas.mouseMoved(with: try XCTUnwrap(Self.mouseEvent(.mouseMoved, at: second, in: window)))
        let rects = canvas.lastCursorInvalidationRects
        XCTAssertFalse(rects.isEmpty)
        XCTAssertTrue(rects.contains { $0.contains(first) })
        XCTAssertTrue(rects.contains { $0.contains(second) })
        let total = rects.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        XCTAssertLessThan(total, canvas.bounds.width * canvas.bounds.height * 0.3)
    }

    func testColorPickerDirtyRectsIncludeMagnifierWhenSettingOff() throws {
        let previous = AppSettings.shared.showMagnifier
        AppSettings.shared.showMagnifier = false
        defer { AppSettings.shared.showMagnifier = previous }
        let canvas = SelectionCanvasView(captured: try makeCaptured(), mode: .colorPicker)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let point = CGPoint(x: 120, y: 90)
        let rects = canvas.cursorDirtyRects(old: nil, new: point)
        let union = SelectionCanvasView.magnifierUnionRect(for: point, in: canvas.bounds.size)
        XCTAssertTrue(canvas.shouldDrawMagnifier)
        XCTAssertTrue(rects.contains { $0.intersects(union) }, "关闭放大镜设置后取色模式仍应刷新放大镜脏区")
        XCTAssertGreaterThanOrEqual(union.width, 200, "信息条应有足够宽度容纳坐标与 RGB")
    }

    func testCountdownCentersOnGivenScreen() {
        let screen = CGRect(x: 1800, y: -200, width: 1280, height: 800)
        let frame = CountdownOverlay.panelFrame(size: CGSize(width: 180, height: 188), in: screen)
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 0.5)
        XCTAssertEqual(frame.midY, screen.midY, accuracy: 0.5)
        XCTAssertTrue(screen.contains(frame))
    }

    private static func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) -> NSEvent? {
        let windowPoint = CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 600) - point.y)
        return NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 1
        )
    }

    func testPinBoardReplacesOnlyChosenPinAtLimit() throws {
        AppSettings.shared.pinLimit = 5
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: pinRoot)
        }
        let image = try makeImage()
        for _ in 0..<5 {
            board.present(image: image, at: nil, screen: screen, scale: 2)
        }
        let before = board.controllers.map(\.persistenceID)
        board.onPinLimitReached = { $0[2] }
        let newPin = try XCTUnwrap(board.present(image: image, at: nil, screen: screen, scale: 2))
        XCTAssertEqual(board.count, 5)
        XCTAssertEqual(board.controllers.map(\.persistenceID), before.filter { $0 != before[2] } + [newPin.persistenceID])
    }

    func testInteractiveResizeDefersHighQualityRedraw() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: pinRoot)
        }
        let pin = try XCTUnwrap(board.present(image: try makeImage(), at: nil, screen: screen, scale: 2))
        let view = try XCTUnwrap(pin.window?.contentView)
        XCTAssertEqual(view.layerContentsRedrawPolicy, .duringViewResize)
        let originalFrame = try XCTUnwrap(pin.window?.frame)
        let scaled = CGRect(
            origin: originalFrame.origin,
            size: CGSize(width: originalFrame.width * 1.2, height: originalFrame.height * 1.2)
        )
        pin.resizeInteractively(to: scaled)
        XCTAssertEqual(pin.window?.frame.size.width ?? 0, scaled.width, accuracy: 0.5)
        XCTAssertTrue(pin.isInteractivelyResizing, "连续缩放期间应跳过高质量整图重绘")
        // 默认 .duringViewResize 会在 resize 后的下一 runloop 标脏重绘，必须显式关掉
        XCTAssertEqual(view.layerContentsRedrawPolicy, .never)

        let settled = expectation(description: "防抖后恢复高质量重绘")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            XCTAssertFalse(pin.isInteractivelyResizing)
            XCTAssertEqual(view.layerContentsRedrawPolicy, .duringViewResize)
            settled.fulfill()
        }
        wait(for: [settled], timeout: 2)
    }

    private func makeCaptured() throws -> CapturedScreen {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        return CapturedScreen(screen: screen, image: try makeImage(), scale: 2)
    }

    private func makeIsolatedBoard() throws -> (PinBoard, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (PinBoard(store: PinStore(rootURL: root)), root)
    }

    private func makeImage(width: Int = 40, height: Int = 30) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}
