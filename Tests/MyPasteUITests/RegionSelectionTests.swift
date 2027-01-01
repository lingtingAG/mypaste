import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class RegionSelectionTests: XCTestCase {
    private var hostWindows: [NSWindow] = []

    override func tearDown() async throws {
        for window in hostWindows {
            window.orderOut(nil)
            window.close()
        }
        hostWindows.removeAll()
        try await super.tearDown()
    }

    private func makeCaptured(screen: NSScreen) -> CapturedScreen? {
        guard let ctx = BitmapContext.make(width: 800, height: 600, colorSpace: CGColorSpaceCreateDeviceRGB()),
              let image = ctx.makeImage() else { return nil }
        return CapturedScreen(
            screen: screen,
            image: image,
            scale: CapturedScreen.effectiveScale(imageWidth: image.width, frameWidth: screen.frame.width, fallback: 1)
        )
    }

    private func makeView(
        windowProvider: @escaping (CGPoint) -> DetectedWindow? = { _ in nil }
    ) throws -> RegionSelectionView {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let captured = try XCTUnwrap(makeCaptured(screen: screen))
        let view = RegionSelectionView(captured: captured, windowProvider: windowProvider)
        attachToHiddenWindow(view, size: view.bounds.size)
        return view
    }

    private func attachToHiddenWindow(_ view: NSView, size: NSSize) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        view.frame = NSRect(origin: .zero, size: size)
        hostWindows.append(window)
    }

    private func mouse(
        _ type: NSEvent.EventType,
        at localPoint: CGPoint,
        height: CGFloat,
        modifiers: NSEvent.ModifierFlags = [],
        clickCount: Int = 1
    ) throws -> NSEvent {
        let windowPoint = CGPoint(x: localPoint.x, y: height - localPoint.y)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: windowPoint, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: clickCount, pressure: 1
        ))
    }

    private func key(_ code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: code
        ))
    }

    private func mouseIn(_ view: NSView, _ type: NSEvent.EventType, at point: CGPoint, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1) throws -> NSEvent {
        try mouse(type, at: point, height: view.bounds.height, modifiers: modifiers, clickCount: clickCount)
    }

    private func drag(_ view: RegionSelectionView, from start: CGPoint, to end: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws {
        view.mouseDown(with: try mouseIn(view, .leftMouseDown, at: start, modifiers: modifiers))
        view.mouseDragged(with: try mouseIn(view, .leftMouseDragged, at: end, modifiers: modifiers))
        view.mouseUp(with: try mouseIn(view, .leftMouseUp, at: end, modifiers: modifiers))
    }

    private func findButton(title: String, in view: NSView) -> NSButton? {
        view.descendants(of: NSButton.self).first { $0.title == title }
    }

    func testDragSelectsRectAndReturnOrButtonConfirms() throws {
        let view = try makeView()
        var confirmed: [CGRect] = []
        view.onConfirm = { v in if let r = v.selection { confirmed.append(r) } }

        try drag(view, from: CGPoint(x: 100, y: 120), to: CGPoint(x: 340, y: 360))
        XCTAssertEqual(view.selection, CGRect(x: 100, y: 120, width: 240, height: 240))

        view.keyDown(with: try key(36))
        XCTAssertEqual(confirmed, [CGRect(x: 100, y: 120, width: 240, height: 240)])

        let button = try XCTUnwrap(findButton(title: "开始录制", in: view))
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        XCTAssertEqual(confirmed.count, 2, "点击开始录制按钮同样触发确认")
    }

    func testClickWindowSelectsWindowAndDoubleClickConfirms() throws {
        let windowRect = CGRect(x: 40, y: 50, width: 300, height: 200)
        let target = DetectedWindow(
            windowID: 7, ownerName: "Browser", windowName: nil,
            localRect: windowRect,
            cocoaRect: windowRect
        )
        let view = try makeView(windowProvider: { windowRect.contains($0) ? target : nil })
        var confirmed = 0
        view.onConfirm = { _ in confirmed += 1 }

        view.mouseDown(with: try mouseIn(view, .leftMouseDown, at: CGPoint(x: 80, y: 80)))
        view.mouseUp(with: try mouseIn(view, .leftMouseUp, at: CGPoint(x: 80, y: 80)))
        XCTAssertEqual(view.selection, windowRect, "单击窗口应直接选中窗口范围")

        view.mouseDown(with: try mouseIn(view, .leftMouseDown, at: CGPoint(x: 100, y: 100), clickCount: 2))
        view.mouseUp(with: try mouseIn(view, .leftMouseUp, at: CGPoint(x: 100, y: 100), clickCount: 2))
        XCTAssertEqual(confirmed, 1, "双击选区内部应确认")
    }

    func testShiftSquareHandleResizeMoveAndArrowNudge() throws {
        let view = try makeView()
        try drag(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 170, y: 140), modifiers: .shift)
        let square = try XCTUnwrap(view.selection)
        XCTAssertEqual(square.width, square.height, accuracy: 0.001, "按住 Shift 拖框应为正方形")
        XCTAssertGreaterThanOrEqual(square.width, 70)

        let br = CGPoint(x: square.maxX, y: square.maxY)
        view.mouseDown(with: try mouseIn(view, .leftMouseDown, at: br))
        view.mouseDragged(with: try mouseIn(view, .leftMouseDragged, at: CGPoint(x: br.x + 50, y: br.y + 30)))
        view.mouseUp(with: try mouseIn(view, .leftMouseUp, at: CGPoint(x: br.x + 50, y: br.y + 30)))
        let resized = try XCTUnwrap(view.selection)
        XCTAssertEqual(resized.width, square.width + 50, accuracy: 0.001, "拖右下角手柄应改变宽")
        XCTAssertEqual(resized.height, square.height + 30, accuracy: 0.001, "拖右下角手柄应改变高")

        let inside = CGPoint(x: resized.midX, y: resized.midY)
        view.mouseDown(with: try mouseIn(view, .leftMouseDown, at: inside))
        view.mouseDragged(with: try mouseIn(view, .leftMouseDragged, at: CGPoint(x: inside.x + 25, y: inside.y + 15)))
        view.mouseUp(with: try mouseIn(view, .leftMouseUp, at: CGPoint(x: inside.x + 25, y: inside.y + 15)))
        let moved = try XCTUnwrap(view.selection)
        XCTAssertEqual(moved.minX, resized.minX + 25, accuracy: 0.001)
        XCTAssertEqual(moved.minY, resized.minY + 15, accuracy: 0.001)
        XCTAssertEqual(moved.width, resized.width, accuracy: 0.001)

        view.keyDown(with: try key(124))
        XCTAssertEqual(try XCTUnwrap(view.selection).minX, moved.minX + 1, accuracy: 0.001)
        view.keyDown(with: try key(125, modifiers: .option))
        XCTAssertEqual(try XCTUnwrap(view.selection).minY, moved.minY + 10, accuracy: 0.001, "翻转坐标下方向键向下增加 minY")
    }

    func testTinySelectionCannotConfirmAndEscOrCancelButtonCancels() throws {
        let view = try makeView()
        var confirmed = 0
        var cancelled = 0
        view.onConfirm = { _ in confirmed += 1 }
        view.onCancelRequested = { cancelled += 1 }

        try drag(view, from: CGPoint(x: 50, y: 50), to: CGPoint(x: 55, y: 53))
        view.keyDown(with: try key(36))
        XCTAssertEqual(confirmed, 0, "小于最小尺寸的选区按 Return 不应确认")
        XCTAssertFalse(try XCTUnwrap(findButton(title: "开始录制", in: view)).isEnabled)

        view.keyDown(with: try key(53))
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(confirmed, 0)

        let second = try makeView()
        var cancelledSecond = 0
        second.onCancelRequested = { cancelledSecond += 1 }
        try drag(second, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 200))
        try XCTUnwrap(findButton(title: "取消", in: second)).performClick(nil)
        XCTAssertEqual(cancelledSecond, 1, "点击取消按钮触发取消回调")
    }

    func testDragFrameInvalidationsAreLocalBandsNotFullScreen() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let captured = try XCTUnwrap(makeCaptured(screen: screen))
        let view = TrackingRegionSelectionView(captured: captured, windowProvider: { _ in nil })
        attachToHiddenWindow(view, size: view.bounds.size)

        view.mouseDown(with: try mouseIn(view, .leftMouseDown, at: CGPoint(x: 100, y: 100)))
        view.mouseDragged(with: try mouseIn(view, .leftMouseDragged, at: CGPoint(x: 240, y: 240)))
        view.rects.removeAll()

        for step in 1...8 {
            let p = CGPoint(x: 240 + step * 20, y: 240 + step * 20)
            view.mouseDragged(with: try mouseIn(view, .leftMouseDragged, at: p))
        }
        view.mouseUp(with: try mouseIn(view, .leftMouseUp, at: CGPoint(x: 400, y: 400)))
        XCTAssertFalse(view.rects.isEmpty, "拖动必须实际触发局部重绘")
        XCTAssertFalse(view.rects.contains { $0.equalTo(view.bounds) || $0.contains(view.bounds) }, "拖动帧不得标脏整屏")
        let totalArea = view.rects.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        XCTAssertLessThan(totalArea, view.bounds.width * view.bounds.height * 0.2, "拖动帧脏区总面积应远小于整屏")
    }

    func testViewInstallsHoverTrackingSoOtherScreensCanActivate() throws {
        let view = try makeView()
        view.updateTrackingAreas()
        view.updateTrackingAreas()
        let owned = view.trackingAreas.filter { $0.owner === view }
        XCTAssertEqual(owned.count, 1, "重复更新追踪区域后只应保留一份")
        XCTAssertTrue(owned[0].options.contains(.mouseEnteredAndExited))
        XCTAssertTrue(owned[0].options.contains(.mouseMoved))

        var activated = 0
        view.onActivate = { _ in activated += 1 }
        view.mouseEntered(with: try mouseIn(view, .mouseMoved, at: CGPoint(x: 10, y: 10)))
        XCTAssertEqual(activated, 1)
    }

    func testSessionExternalCancelDuringCaptureIgnoresLateBatchAndNeverFiresCallbacks() async throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let captured = try XCTUnwrap(makeCaptured(screen: screen))
        let service = DelayedBatchCaptureService(screens: [captured])
        let session = RegionSelectionSession(service: service)
        var cancelled = 0
        var selected = 0
        session.onCancelled = { cancelled += 1 }
        session.onSelected = { _, _ in selected += 1 }

        let task = Task { try? await session.start() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        session.cancel()
        session.cancel()
        _ = await task.value

        XCTAssertTrue(session.isClosed)
        XCTAssertEqual(cancelled, 0, "外部主动 cancel 按契约不回调 onCancelled")
        XCTAssertEqual(selected, 0, "抓屏返回前已取消，迟到结果不得回调选中")
    }

    func testSessionFinishAndCancelCallbacksAreExclusiveAndOneShot() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let captured = try XCTUnwrap(makeCaptured(screen: screen))
        let service = DelayedBatchCaptureService(screens: [captured])

        let first = RegionSelectionSession(service: service)
        var selected1 = 0
        var cancelled1 = 0
        first.onSelected = { _, _ in selected1 += 1 }
        first.onCancelled = { cancelled1 += 1 }
        first.finishSelection(screen: screen, rect: CGRect(x: 5, y: 30, width: 4, height: 4))
        XCTAssertFalse(first.isClosed, "太小选区不结束会话")
        first.finishSelection(screen: screen, rect: CGRect(x: 5, y: 30, width: 100, height: 80))
        first.userCancel()
        first.finishSelection(screen: screen, rect: CGRect(x: 5, y: 30, width: 100, height: 80))
        XCTAssertTrue(first.isClosed)
        XCTAssertEqual(selected1, 1)
        XCTAssertEqual(cancelled1, 0, "已确认结束后不能再发取消回调")

        let second = RegionSelectionSession(service: service)
        var selected2 = 0
        var cancelled2 = 0
        second.onSelected = { _, _ in selected2 += 1 }
        second.onCancelled = { cancelled2 += 1 }
        second.userCancel()
        second.finishSelection(screen: screen, rect: CGRect(x: 5, y: 30, width: 100, height: 80))
        XCTAssertEqual(cancelled2, 1)
        XCTAssertEqual(selected2, 0, "用户取消后不能再发选中回调")
    }
}

private final class TrackingRegionSelectionView: RegionSelectionView {
    var rects: [NSRect] = []
    override func setNeedsDisplay(_ invalidRect: NSRect) {
        rects.append(invalidRect)
    }
}

private final class DelayedBatchCaptureService: ScreenCaptureProviding, @unchecked Sendable {
    var hasPermission: Bool { true }
    private let screens: [CapturedScreen]

    init(screens: [CapturedScreen]) {
        self.screens = screens
    }

    func requestPermission() -> Bool { true }

    func captureAllScreens() async throws -> ScreenCaptureBatch {
        try await Task.sleep(nanoseconds: 200_000_000)
        return ScreenCaptureBatch(screens: screens, unmappedScreenCount: 0)
    }

    func captureScreen(under cocoaPoint: CGPoint) async throws -> CapturedScreen {
        guard let first = screens.first else { throw ScreenCaptureError.noDisplays }
        return first
    }
}
