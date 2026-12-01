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
        CaptureSession.testingComposeDelay = 0
        PinImageBacking.testingDecodeDelay = 0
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
        let (board, pinRoot) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: pinRoot)
        }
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
        waitUntil(5) { pin.ownedFileURL != nil }
        XCTAssertNotNil(pin.ownedFileURL, "贴图应写入独立文件，不再依赖历史记录")
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0, "独立文件就绪后可释放内存原图")

        pin.orderOut()
        XCTAssertEqual(pin.displayPixelCount, 0, "隐藏后应释放显示位图")
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pin.ownedFileURL!.path))
    }

    func testArchivedPinReleasesOriginalAndCanReloadFromFile() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        let image = Self.makeImage(width: 400, height: 300)
        let originalPixels = 400 * 300
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: pinRoot)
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
        XCTAssertEqual(pin.displayPixelCount, displayPixelCount(for: window))
        XCTAssertLessThan(pin.displayPixelCount, originalPixels)
        waitUntil(5) { pin.ownedFileURL != nil && pin.ownedFileURL?.path.hasPrefix(pinRoot.path) == true }
        let owned = try XCTUnwrap(pin.ownedFileURL)
        XCTAssertTrue(owned.path.hasPrefix(pinRoot.path), "应从历史文件克隆到贴图目录")
        XCTAssertNotEqual(owned.path, url.path)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0, "独立文件就绪后可释放内存原图")

        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: owned.path))

        pin.orderOut()
        XCTAssertEqual(pin.displayPixelCount, 0)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0)

        pin.showWindowIfHidden()
        let expectedDisplay = displayPixelCount(for: window)
        waitUntil(5) { pin.displayPixelCount == expectedDisplay }
        XCTAssertEqual(pin.displayPixelCount, expectedDisplay)
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0)

        let decoded = expectation(description: "历史文件删除后仍能从贴图文件解出原图")
        pin.withOriginalImage { loaded in
            XCTAssertEqual(loaded?.width, 400)
            XCTAssertEqual(loaded?.height, 300)
            decoded.fulfill()
        }
        wait(for: [decoded], timeout: 5)
    }

    func testAttachOriginalFileDropsInMemoryOriginal() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        let image = Self.makeImage(width: 200, height: 100)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-attach-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: pinRoot)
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

    func testRequestPinWithoutSelectionShowsToast() {
        XCTAssertNil(canvas.selection)
        canvas.requestPin()
        XCTAssertEqual(canvas.toastText, "请先选择区域")
    }

    func testStalePinDisplayRequestDoesNotApplyAfterNewerRebuildOrHide() throws {
        defer { PinImageBacking.testingDecodeDelay = 0 }
        let image = Self.makeImage(width: 200, height: 100)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-decode-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let backing = PinImageBacking(
            image: image,
            pointSize: CGSize(width: 100, height: 50),
            backingScale: 2,
            originalFileURL: url
        )
        XCTAssertEqual(backing.displayPixelCount, 200 * 100)

        PinImageBacking.testingDecodeDelay = 0.2
        backing.rebuildDisplay(pointSize: CGSize(width: 40, height: 20), backingScale: 1)
        let staleID = backing.displayRequestGeneration
        let newer = expectation(description: "较新的显示重建完成")
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 40), backingScale: 1) {
            newer.fulfill()
        }
        XCTAssertGreaterThan(backing.displayRequestGeneration, staleID)
        wait(for: [newer], timeout: 5)
        XCTAssertEqual(backing.displayPixelCount, 80 * 40)

        let staleAfterHide = expectation(description: "隐藏后在途重建结束但不回填")
        backing.rebuildDisplay(pointSize: CGSize(width: 20, height: 10), backingScale: 1) {
            staleAfterHide.fulfill()
        }
        backing.releaseDisplay()
        wait(for: [staleAfterHide], timeout: 5)
        XCTAssertEqual(backing.displayPixelCount, 0)
    }

    func testSaveAndCopyCompleteAfterPinWindowCloses() throws {
        let image = Self.makeImage(width: 80, height: 40)
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-save-src-\(UUID().uuidString).png")
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-save-dst-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: source, jpegQuality: 1)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: dest)
        }
        let pin = PinWindowController(
            image: image,
            frame: CGRect(x: 40, y: 40, width: 80, height: 40),
            originalText: nil,
            originalFileURL: source
        )
        pin.closePin()
        XCTAssertNotEqual(pin.window?.isVisible, true)

        let copied = expectation(description: "窗口关闭后仍能解码原图")
        pin.withOriginalImage { loaded in
            XCTAssertEqual(loaded?.width, 80)
            XCTAssertEqual(loaded?.height, 40)
            copied.fulfill()
        }
        let saved = expectation(description: "窗口关闭后仍能保存")
        pin.writeOriginal(to: dest) { error in
            XCTAssertNil(error)
            XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
            saved.fulfill()
        }
        wait(for: [copied, saved], timeout: 5)
    }

    func testPinBoardRestoresFromPersistedStore() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = PinStore(rootURL: root)
        let image = Self.makeImage(width: 60, height: 40)
        let fileURL = try store.adopt(image: image)
        let frame = CGRect(
            x: screen.visibleFrame.minX + 24,
            y: screen.visibleFrame.minY + 24,
            width: 90,
            height: 60
        )
        try store.saveRecords([
            PersistedPin(
                fileName: fileURL.lastPathComponent,
                frame: frame,
                alpha: 0.8,
                originalText: nil,
                initialDisplaySize: frame.size,
                isHidden: true
            )
        ])

        let board = PinBoard(store: store)
        defer { board.closeAll() }
        board.restoreAll()
        XCTAssertEqual(board.count, 1)
        XCTAssertTrue(board.hasHiddenPins)
        XCTAssertEqual(board.visibleCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testStaleAnnotatedCopyDoesNotOverwriteNewerCopy() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        XCTAssertEqual(canvas.annotations.count, 1)

        let generation = ExportGeneration()
        var deliveredWidths: [Int] = []
        CaptureSession.testingComposeDelay = 0.25

        let stale = makeSession(
            onCopy: { deliveredWidths.append($0.image.width) },
            exportGeneration: generation
        )
        stale.canvasRequestCopy(canvas)
        XCTAssertTrue(deliveredWidths.isEmpty, "标注合成应仍在后台")

        // 新会话立刻同步复制一块不同大小的选区
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        drag(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 80))
        let newerSelection = try XCTUnwrap(canvas.selection)
        let expected = Geometry.pixelRect(for: newerSelection, scale: 2).integral
        let fresh = makeSession(
            onCopy: { deliveredWidths.append($0.image.width) },
            exportGeneration: generation
        )
        fresh.canvasRequestCopy(canvas)
        XCTAssertEqual(deliveredWidths, [Int(expected.width)], "同步复制应立即写入")

        let settled = expectation(description: "过时合成结束且被丢弃")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            settled.fulfill()
        }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(deliveredWidths, [Int(expected.width)], "过时的标注合成不能覆盖更新的复制")
    }

    func testStaleAnnotatedCopyDoesNotOverwriteNewerFullscreenOrColor() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        XCTAssertEqual(canvas.annotations.count, 1)

        let generation = ExportGeneration()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var delivered = 0
        CaptureSession.testingComposeDelay = 0.25

        let stale = makeSession(
            onCopy: { _ in delivered += 1 },
            exportGeneration: generation
        )
        stale.canvasRequestCopy(canvas)
        XCTAssertEqual(delivered, 0)

        // 模拟全屏截图：推进同一代次并直接写剪贴板
        generation.claim()
        let full = Self.makeImage(width: 64, height: 48)
        PasteboardWriter.writeImage(full, to: pasteboard)
        guard case let .image(copied, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("剪贴板应是全屏图像")
        }
        XCTAssertEqual(copied.width, 64)

        let afterFull = expectation(description: "全屏之后过时合成结束")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { afterFull.fulfill() }
        wait(for: [afterFull], timeout: 2)
        XCTAssertEqual(delivered, 0, "过时合成不能在全屏复制之后交付")
        guard case let .image(stillFull, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("剪贴板应是全屏图像")
        }
        XCTAssertEqual(stillFull.width, 64)

        // 再开一轮：过时合成不能覆盖随后的取色写入
        CaptureSession.testingComposeDelay = 0.25
        delivered = 0
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        let staleColor = makeSession(onCopy: { _ in delivered += 1 }, exportGeneration: generation)
        staleColor.canvasRequestCopy(canvas)
        staleColor.claimClipboardWrite()
        PasteboardWriter.writeText("#AABBCC", to: pasteboard)
        let afterColor = expectation(description: "取色之后过时合成结束")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { afterColor.fulfill() }
        wait(for: [afterColor], timeout: 2)
        XCTAssertEqual(delivered, 0, "过时合成不能覆盖更新的取色结果")
        if case let .text(text)? = PasteboardReader.read(from: pasteboard) {
            XCTAssertEqual(text, "#AABBCC")
        } else {
            XCTFail("剪贴板应仍是颜色文本")
        }
    }

    func testActivateEnablesMouseMovedOnlyOnActiveCanvas() throws {
        let generation = ExportGeneration()
        let session = CaptureSession(
            capturedScreens: [],
            mode: .edit,
            callbacks: CaptureSession.Callbacks(
                onCopy: { _ in },
                onPin: { _ in },
                onSaved: { _, _ in },
                onSaveFailed: { _ in },
                onCancel: {},
                onColorPicked: { _ in },
                onClosed: {}
            ),
            exportGeneration: generation
        )
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let first = SelectionCanvasView(
            captured: CapturedScreen(screen: screen, image: Self.makeImage(width: 80, height: 60), scale: 2),
            mode: .edit
        )
        let second = SelectionCanvasView(
            captured: CapturedScreen(screen: screen, image: Self.makeImage(width: 80, height: 60), scale: 2),
            mode: .edit
        )
        let windowA = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let windowB = NSWindow(
            contentRect: NSRect(x: 100, y: 0, width: 80, height: 60),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        windowA.isReleasedWhenClosed = false
        windowB.isReleasedWhenClosed = false
        windowA.contentView = first
        windowB.contentView = second
        windowA.acceptsMouseMovedEvents = true
        windowB.acceptsMouseMovedEvents = true
        defer {
            windowA.close()
            windowB.close()
        }
        session.addCanvasForTests(first)
        session.addCanvasForTests(second)
        session.activate(canvas: first)
        XCTAssertTrue(windowA.acceptsMouseMovedEvents)
        XCTAssertFalse(windowB.acceptsMouseMovedEvents)
        session.activate(canvas: second)
        XCTAssertFalse(windowA.acceptsMouseMovedEvents)
        XCTAssertTrue(windowB.acceptsMouseMovedEvents)
    }


    func testClosingPinDuringAdoptDeletesLateFile() throws {
        defer { PinBoard.testingAdoptDelay = 0 }
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        defer { try? FileManager.default.removeItem(at: pinRoot) }
        PinBoard.testingAdoptDelay = 0.2
        let pin = board.present(
            image: Self.makeImage(width: 40, height: 30),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 40, height: 30)
        )
        pin.closePin()
        XCTAssertEqual(board.count, 0)
        let settled = expectation(description: "迟到的 adopt 文件被清理")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            settled.fulfill()
        }
        wait(for: [settled], timeout: 2)
        let leftovers = try FileManager.default.contentsOfDirectory(at: pinRoot, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "png" }
        XCTAssertTrue(leftovers.isEmpty, "关闭后不应留下孤儿 PNG: \(leftovers)")
    }

    func testDeleteFailureKeepsManifestRecord() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-delete-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let board = PinBoard(store: store)
        let image = Self.makeImage(width: 32, height: 24)
        let pin = board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 32, height: 24)
        )
        waitUntil(5) { pin.ownedFileURL != nil }
        let url = try XCTUnwrap(pin.ownedFileURL)
        store.testingDeleteShouldFail = true
        pin.closePin()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let records = store.loadRecords()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].fileName, url.lastPathComponent)
    }

    func testInFlightCopySurvivesPinCloseThenFileIsDeleted() throws {
        defer { PinImageBacking.testingDecodeDelay = 0 }
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: pinRoot)
        }
        let image = Self.makeImage(width: 48, height: 32)
        let pin = board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 48, height: 32)
        )
        waitUntil(5) { pin.ownedFileURL != nil }
        let url = try XCTUnwrap(pin.ownedFileURL)
        PinImageBacking.testingDecodeDelay = 0.25
        let copied = expectation(description: "关闭后复制仍完成")
        pin.withOriginalImage { loaded in
            XCTAssertEqual(loaded?.width, 48)
            XCTAssertEqual(loaded?.height, 32)
            copied.fulfill()
        }
        pin.closePin()
        wait(for: [copied], timeout: 5)
        waitUntil(2) { !FileManager.default.fileExists(atPath: url.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "复制完成后应删除贴图文件")
        XCTAssertNil(pin.onOwnedFileDeleted, "延迟删除完成后应断开回调，避免引用环")
    }

    func testRestoreHonorsInitialDisplaySizeAndSkipsCorruptOverwrite() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-restore-size-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let image = Self.makeImage(width: 80, height: 40)
        let fileURL = try store.adopt(image: image)
        let frame = CGRect(
            x: screen.visibleFrame.minX + 30,
            y: screen.visibleFrame.minY + 30,
            width: 160,
            height: 80
        )
        try store.saveRecords([
            PersistedPin(
                fileName: fileURL.lastPathComponent,
                frame: frame,
                initialDisplaySize: CGSize(width: 80, height: 40),
                isHidden: false
            )
        ])
        let board = PinBoard(store: store)
        defer { board.closeAll() }
        board.restoreAll()
        XCTAssertEqual(board.count, 1)
        let pin = try XCTUnwrap(board.controllers.first)
        XCTAssertEqual(pin.initialDisplaySize.width, 80, accuracy: 0.5)
        XCTAssertEqual(pin.initialDisplaySize.height, 40, accuracy: 0.5)
        XCTAssertEqual(pin.window?.frame.size.width ?? 0, 160, accuracy: 1)

        let corruptRoot = root.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptRoot, withIntermediateDirectories: true)
        let corruptStore = PinStore(rootURL: corruptRoot)
        let original = Data("{ broken".utf8)
        try original.write(to: corruptStore.manifestURL)
        let corruptBoard = PinBoard(store: corruptStore)
        corruptBoard.restoreAll()
        XCTAssertEqual(corruptBoard.count, 0)
        XCTAssertEqual(try Data(contentsOf: corruptStore.manifestURL), original)
    }

    func testGeometryPersistIsDebounced() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-debounce-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let board = PinBoard(store: store)
        board.persistDebounce = 0.25
        defer { board.closeAll() }
        let pin = board.present(
            image: Self.makeImage(width: 30, height: 20),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 30, height: 20)
        )
        waitUntil(5) { pin.ownedFileURL != nil }
        board.flushPersistForTests()
        let manifest = store.manifestURL
        let before = try Data(contentsOf: manifest)
        let original = try XCTUnwrap(pin.window?.frame)
        pin.window?.setFrame(original.offsetBy(dx: 12, dy: -8), display: false)
        pin.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: pin.window))
        // 去抖窗口内不应立刻写盘
        XCTAssertEqual(try Data(contentsOf: manifest), before)
        let written = expectation(description: "去抖后写入")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            written.fulfill()
        }
        wait(for: [written], timeout: 2)
        let after = try Data(contentsOf: manifest)
        XCTAssertNotEqual(after, before)
    }

    func testZeroByteManifestDoesNotSweepPinFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-zero-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let fileURL = try store.adopt(image: Self.makeImage(width: 20, height: 16))
        try Data().write(to: store.manifestURL)
        let board = PinBoard(store: store)
        board.restoreAll()
        XCTAssertEqual(board.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "零字节清单不得清扫贴图文件")
        XCTAssertEqual(try Data(contentsOf: store.manifestURL).count, 0)
    }

    func testRestoreKeepsManifestReferencedFilesThatFailToLoad() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-unrestored-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let goodURL = try store.adopt(image: Self.makeImage(width: 24, height: 18))
        let badURL = root.appendingPathComponent("undecodable.png")
        try Data("not a png".utf8).write(to: badURL)
        let frame = CGRect(
            x: screen.visibleFrame.minX + 20,
            y: screen.visibleFrame.minY + 20,
            width: 48,
            height: 36
        )
        try store.saveRecords([
            PersistedPin(fileName: goodURL.lastPathComponent, frame: frame, initialDisplaySize: CGSize(width: 24, height: 18)),
            PersistedPin(fileName: badURL.lastPathComponent, frame: frame, initialDisplaySize: CGSize(width: 24, height: 18)),
        ])
        let board = PinBoard(store: store)
        defer { board.closeAll() }
        board.restoreAll()
        XCTAssertEqual(board.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: badURL.path), "清单引用但暂时无法解码的文件不得当孤儿删除")
        board.flushPersistForTests()
        let names = Set(store.loadRecords().map(\.fileName))
        XCTAssertTrue(names.contains(goodURL.lastPathComponent))
        XCTAssertTrue(names.contains(badURL.lastPathComponent), "回写清单应保留未能恢复的记录")
    }

    func testStaleAnnotatedCopyDoesNotOverwriteNewerHistoryOrPinCopy() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        XCTAssertEqual(canvas.annotations.count, 1)

        let generation = ExportGeneration.shared
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var delivered = 0
        CaptureSession.testingComposeDelay = 0.25

        let stale = makeSession(
            onCopy: { _ in delivered += 1 },
            exportGeneration: generation
        )
        stale.canvasRequestCopy(canvas)
        XCTAssertEqual(delivered, 0)

        let token = generation.claim()
        let pinImage = Self.makeImage(width: 36, height: 28)
        XCTAssertTrue(generation.isCurrent(token))
        PasteboardWriter.writeImage(pinImage, to: pasteboard)

        let settled = expectation(description: "过时合成不能覆盖历史或贴图复制")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(delivered, 0, "过时的区域合成不能覆盖历史/贴图复制")
        guard case let .image(copied, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("剪贴板应是贴图或历史复制的图像")
        }
        XCTAssertEqual(copied.width, 36)
        XCTAssertEqual(copied.height, 28)
    }

    func testBackgroundPinIsDeliveredAfterNewerClipboardWrite() throws {
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        XCTAssertEqual(canvas.annotations.count, 1)

        let generation = ExportGeneration()
        var pinned = 0
        CaptureSession.testingComposeDelay = 0.25
        let session = makeSession(
            onPin: { _ in pinned += 1 },
            exportGeneration: generation
        )
        session.canvasRequestPin(canvas)
        XCTAssertEqual(pinned, 0)

        generation.claim()
        let settled = expectation(description: "贴图合成在剪贴板代次更新后仍交付")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(pinned, 1, "贴图交付不应被新的剪贴板写入取消")
    }

    // MARK: - Helpers

    private func makeSession(
        onCopy: @escaping (CaptureResult) -> Void = { _ in },
        onPin: @escaping (CaptureResult) -> Void = { _ in },
        onClosed: @escaping () -> Void = {},
        exportGeneration: ExportGeneration = ExportGeneration()
    ) -> CaptureSession {
        let session = CaptureSession(
            capturedScreens: [],
            mode: .edit,
            callbacks: CaptureSession.Callbacks(
                onCopy: onCopy,
                onPin: onPin,
                onSaved: { _, _ in },
                onSaveFailed: { _ in },
                onCancel: {},
                onColorPicked: { _ in },
                onClosed: onClosed
            ),
            exportGeneration: exportGeneration
        )
        canvas.session = session
        return session
    }

    private func makeIsolatedBoard() throws -> (PinBoard, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (PinBoard(store: PinStore(rootURL: root)), root)
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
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
