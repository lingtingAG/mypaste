import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// v1.4：标注合成移出主线程，贴图不再常驻全分辨率位图。
@MainActor
final class Version14Tests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SelectionCanvasView!
    private var captured: CapturedScreen!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        let screen = NSScreen.main ?? NSScreen.screens[0]
        captured = CapturedScreen(screen: screen, image: Self.makeImage(width: 800, height: 600), scale: 2)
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
        window?.close()
        canvas = nil
        window = nil
        captured = nil
        super.tearDown()
    }

    func testCopyWithoutAnnotationsStaysSynchronousAndCloses() {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        let selection = try! XCTUnwrap(canvas.selection)
        var copiedWidth = 0
        var closed = 0
        var copiedBeforeReturn = false
        let session = makeSession(
            onCopy: { result in copiedWidth = result.image.width },
            onClosed: { closed += 1 }
        )
        withExtendedLifetime(session) {
            session.canvasRequestCopy(canvas)
            copiedBeforeReturn = copiedWidth > 0
        }
        XCTAssertTrue(copiedBeforeReturn, "无标注裁剪应在 canvasRequestCopy 返回前完成")
        XCTAssertEqual(closed, 1)
        let expected = Geometry.pixelRect(for: selection, scale: 2).integral
        XCTAssertEqual(copiedWidth, Int(expected.width))
    }

    func testAnnotatedCopyClosesBeforeComposeAndDoesNotTouchCanvasAfterwards() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        XCTAssertEqual(canvas.annotations.count, 1)

        let selection = try XCTUnwrap(canvas.selection)
        let annotations = canvas.annotations
        let baseImage = captured.image
        let expected = try XCTUnwrap(ImageComposer.compose(
            baseImage: baseImage,
            selectionRect: selection,
            screenScale: 2,
            annotations: annotations
        ))

        var order: [String] = []
        var copied: CaptureResult?
        let didCopy = expectation(description: "标注合成在后台完成后回调")
        let session = makeSession(
            onCopy: { result in
                copied = result
                order.append("copied")
                didCopy.fulfill()
            },
            onClosed: { order.append("closed") }
        )

        withExtendedLifetime(session) {
            session.canvasRequestCopy(canvas)
            XCTAssertEqual(order, ["closed"], "有标注时应先关闭覆盖层，再在后台合成")
            XCTAssertNil(copied)
            // 关闭后拆掉画布：若合成回调再去读 canvas，结果会丢或错
            window.contentView = nil
            canvas = nil
        }

        wait(for: [didCopy], timeout: 5)
        XCTAssertEqual(order, ["closed", "copied"])
        XCTAssertEqual(copied?.image.width, expected.width)
        XCTAssertEqual(copied?.image.height, expected.height)
        session.canvasRequestCopy(SelectionCanvasView(captured: captured, mode: .edit))
        XCTAssertEqual(order, ["closed", "copied"], "会话已关闭后不应再次导出")
    }

    func testPinDisplaysResampledBitmapAndHidesWithoutFullResolution() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let board = PinBoard()
        defer { board.closeAll() }
        let image = Self.makeImage(width: 400, height: 300)
        let originalPixels = 400 * 300
        let preferred = CGSize(width: 80, height: 60)
        let pin = board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: preferred
        )
        let window = try XCTUnwrap(pin.window)
        XCTAssertEqual(window.frame.size.width, preferred.width, accuracy: 0.5)
        XCTAssertEqual(window.frame.size.height, preferred.height, accuracy: 0.5)

        let expectedDisplay = displayPixelCount(for: window)
        XCTAssertEqual(pin.originalPixelCount, originalPixels)
        XCTAssertEqual(pin.displayPixelCount, expectedDisplay)
        XCTAssertLessThan(pin.displayPixelCount, originalPixels)
        XCTAssertEqual(pin.retainedOriginalPixelCount, originalPixels, "尚未归档时仍需保留原图以便复制")

        pin.orderOut()
        XCTAssertEqual(pin.displayPixelCount, 0, "隐藏后应释放显示位图")
        XCTAssertEqual(pin.retainedOriginalPixelCount, originalPixels, "无历史文件的贴图隐藏后仍须保留原图")
    }

    func testArchivedPinReleasesOriginalAndCanReloadFromFile() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let board = PinBoard()
        let image = Self.makeImage(width: 400, height: 300)
        let originalPixels = 400 * 300
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: url)
        }

        let preferred = CGSize(width: 80, height: 60)
        let pin = board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: preferred,
            originalFileURL: url
        )
        let window = try XCTUnwrap(pin.window)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0, "已有历史文件时不应再保留全分辨率 CGImage")
        XCTAssertEqual(pin.displayPixelCount, displayPixelCount(for: window))
        XCTAssertLessThan(pin.displayPixelCount, originalPixels)

        pin.orderOut()
        XCTAssertEqual(pin.displayPixelCount, 0)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0)

        pin.showWindowIfHidden()
        let expectedDisplay = displayPixelCount(for: window)
        let deadline = Date().addingTimeInterval(5)
        while pin.displayPixelCount != expectedDisplay, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(pin.displayPixelCount, expectedDisplay)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0)

        let decoded = expectation(description: "复制路径能从文件解出原图")
        pin.withOriginalImage { loaded in
            XCTAssertEqual(loaded?.width, 400)
            XCTAssertEqual(loaded?.height, 300)
            decoded.fulfill()
        }
        wait(for: [decoded], timeout: 5)
    }

    func testAttachOriginalFileDropsInMemoryOriginal() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let board = PinBoard()
        let image = Self.makeImage(width: 200, height: 100)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-attach-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: url)
        }
        let pin = board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 50, height: 25)
        )
        XCTAssertEqual(pin.retainedOriginalPixelCount, 200 * 100)
        pin.attachOriginalFile(url)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0)
        XCTAssertGreaterThan(pin.displayPixelCount, 0)
    }

    // MARK: - Helpers

    private func makeSession(
        onCopy: @escaping (CaptureResult) -> Void = { _ in },
        onClosed: @escaping () -> Void = {}
    ) -> CaptureSession {
        let session = CaptureSession(
            capturedScreens: [],
            mode: .edit,
            callbacks: CaptureSession.Callbacks(
                onCopy: onCopy,
                onPin: { _ in },
                onSaved: { _, _ in },
                onSaveFailed: { _ in },
                onCancel: {},
                onColorPicked: { _ in },
                onClosed: onClosed
            )
        )
        canvas.session = session
        return session
    }

    private func displayPixelCount(for window: NSWindow) -> Int {
        let scale = max(1, window.backingScaleFactor)
        let width = max(1, Int((window.frame.width * scale).rounded()))
        let height = max(1, Int((window.frame.height * scale).rounded()))
        return width * height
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

    private func press(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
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
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
