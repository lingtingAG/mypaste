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

    /// 贴图显示位图的生命周期：按显示尺寸产出、独立文件就绪后释放内存原图、隐藏即释放、
    /// 归档贴图在源文件删掉后仍能解出原图、attachOriginalFile 立即丢掉内存原图。
    /// 三个阶段共用同一套断言，抽成 `assertPinDisplayLifecycle`。
    func testPinDisplayBitmapLifecycle() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)

        // ── 阶段一：内存原图 ──
        let (memoryBoard, memoryRoot) = try makeIsolatedBoard()
        defer {
            memoryBoard.closeAll()
            try? FileManager.default.removeItem(at: memoryRoot)
        }
        let memoryPin = try XCTUnwrap(memoryBoard.present(
            image: Self.makeImage(width: 400, height: 300),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 80, height: 60)
        ))
        let memoryWindow = try XCTUnwrap(memoryPin.window)
        XCTAssertEqual(memoryWindow.frame.size.width, 80, accuracy: 0.5)
        XCTAssertEqual(memoryWindow.frame.size.height, 60, accuracy: 0.5)
        XCTAssertEqual(memoryPin.originalPixelCount, 400 * 300)
        assertPinDisplayLifecycle(memoryPin, window: memoryWindow, originalPixels: 400 * 300)
        XCTAssertNotNil(memoryPin.ownedFileURL, "贴图应写入独立文件，不再依赖历史记录")
        memoryPin.orderOut()
        XCTAssertEqual(memoryPin.displayPixelCount, 0, "隐藏后应释放显示位图")
        XCTAssertEqual(memoryPin.retainedOriginalPixelCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryPin.ownedFileURL!.path))

        // ── 阶段二：带原图文件的归档贴图 ──
        let (archiveBoard, archiveRoot) = try makeIsolatedBoard()
        let source = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-\(UUID().uuidString).png")
        try ImageExporter.write(Self.makeImage(width: 400, height: 300), to: source, jpegQuality: 1)
        defer {
            archiveBoard.closeAll()
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: archiveRoot)
        }
        let archivePin = try XCTUnwrap(archiveBoard.present(
            image: Self.makeImage(width: 400, height: 300),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 80, height: 60),
            originalFileURL: source
        ))
        let archiveWindow = try XCTUnwrap(archivePin.window)
        assertPinDisplayLifecycle(archivePin, window: archiveWindow, originalPixels: 400 * 300)
        waitUntil(5) { archivePin.ownedFileURL?.path.hasPrefix(archiveRoot.path) == true }
        let owned = try XCTUnwrap(archivePin.ownedFileURL)
        XCTAssertTrue(owned.path.hasPrefix(archiveRoot.path), "应从历史文件克隆到贴图目录")
        XCTAssertNotEqual(owned.path, source.path)

        try FileManager.default.removeItem(at: source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: owned.path))

        archivePin.orderOut()
        XCTAssertEqual(archivePin.displayPixelCount, 0)
        XCTAssertEqual(archivePin.retainedOriginalPixelCount, 0)

        archivePin.showWindowIfHidden()
        let expectedDisplay = displayPixelCount(for: archiveWindow)
        waitUntil(5) { archivePin.displayPixelCount == expectedDisplay }
        XCTAssertEqual(archivePin.displayPixelCount, expectedDisplay)
        XCTAssertEqual(archivePin.retainedOriginalPixelCount, 0)

        let decoded = expectation(description: "历史文件删除后仍能从贴图文件解出原图")
        archivePin.withOriginalImage { loaded in
            XCTAssertEqual(loaded?.width, 400)
            XCTAssertEqual(loaded?.height, 300)
            decoded.fulfill()
        }
        wait(for: [decoded], timeout: 5)

        // ── 阶段三：attachOriginalFile 立即丢弃内存原图 ──
        let (attachBoard, attachRoot) = try makeIsolatedBoard()
        let attachSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-attach-\(UUID().uuidString).png")
        try ImageExporter.write(Self.makeImage(width: 200, height: 100), to: attachSource, jpegQuality: 1)
        defer {
            attachBoard.closeAll()
            try? FileManager.default.removeItem(at: attachSource)
            try? FileManager.default.removeItem(at: attachRoot)
        }
        let attachPin = try XCTUnwrap(attachBoard.present(
            image: Self.makeImage(width: 200, height: 100),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 50, height: 25)
        ))
        XCTAssertEqual(attachPin.retainedOriginalPixelCount, 200 * 100)
        attachPin.attachOriginalFile(attachSource)
        XCTAssertEqual(attachPin.retainedOriginalPixelCount, 0)
        waitUntil(5) { attachPin.hasDisplayImage }
        XCTAssertTrue(attachPin.hasDisplayImage, "后台重采样完成后应产出显示位图")
        XCTAssertGreaterThan(attachPin.displayPixelCount, 0)
    }

    /// 贴图出现后的共同断言：显示位图按显示尺寸产出、独立文件就绪后释放内存原图。
    /// 位图就绪前 displayPixelCount 为 0，不能用来判断就绪；用 hasDisplayImage。
    private func assertPinDisplayLifecycle(
        _ pin: PinWindowController,
        window: NSWindow,
        originalPixels: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        waitUntil(5) { pin.hasDisplayImage }
        XCTAssertTrue(pin.hasDisplayImage, "后台重采样完成后应产出显示位图", file: file, line: line)
        XCTAssertEqual(pin.displayPixelCount, displayPixelCount(for: window), file: file, line: line)
        XCTAssertLessThan(pin.displayPixelCount, originalPixels, file: file, line: line)
        waitUntil(5) { pin.ownedFileURL != nil }
        XCTAssertEqual(pin.retainedOriginalPixelCount, 0, "独立文件就绪后可释放内存原图", file: file, line: line)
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

    /// 过时的标注合成（后台）不得覆盖任何更新的写入：更新的复制、全屏、取色、历史与贴图。
    /// 四个阶段共用同一个 ExportGeneration 守卫，机制相同、只是"更新的写入"不同；
    /// 写成四个用例只是把同一段脚手架抄了四遍。
    func testStaleAnnotatedCopyDoesNotOverwriteNewerWrites() throws {
        // ── 阶段一：更新的会话同步复制 ──
        try prepareAnnotatedCanvas()
        let copyGeneration = ExportGeneration()
        var deliveredWidths: [Int] = []
        CaptureSession.testingComposeDelay = 0.25

        let staleCopy = makeSession(
            onCopy: { deliveredWidths.append($0.image.width) },
            exportGeneration: copyGeneration
        )
        staleCopy.canvasRequestCopy(canvas)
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
            exportGeneration: copyGeneration
        )
        fresh.canvasRequestCopy(canvas)
        XCTAssertEqual(deliveredWidths, [Int(expected.width)], "同步复制应立即写入")
        settle("过时合成结束且被丢弃")
        XCTAssertEqual(deliveredWidths, [Int(expected.width)], "过时的标注合成不能覆盖更新的复制")

        // ── 阶段二：全屏写入 ──
        try prepareAnnotatedCanvas()
        let boardGeneration = ExportGeneration()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var delivered = 0
        CaptureSession.testingComposeDelay = 0.25

        let staleFull = makeSession(onCopy: { _ in delivered += 1 }, exportGeneration: boardGeneration)
        staleFull.canvasRequestCopy(canvas)
        XCTAssertEqual(delivered, 0)

        // 模拟全屏截图：推进同一代次并直接写剪贴板
        boardGeneration.claim()
        PasteboardWriter.writeImage(Self.makeImage(width: 64, height: 48), to: pasteboard)
        guard case let .image(copied, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("剪贴板应是全屏图像")
        }
        XCTAssertEqual(copied.width, 64)
        settle("全屏之后过时合成结束")
        XCTAssertEqual(delivered, 0, "过时合成不能在全屏复制之后交付")
        guard case let .image(stillFull, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("剪贴板应是全屏图像")
        }
        XCTAssertEqual(stillFull.width, 64)

        // ── 阶段三：取色写入 ──
        try prepareAnnotatedCanvas()
        CaptureSession.testingComposeDelay = 0.25
        delivered = 0
        let staleColor = makeSession(onCopy: { _ in delivered += 1 }, exportGeneration: boardGeneration)
        staleColor.canvasRequestCopy(canvas)
        staleColor.claimClipboardWrite()
        PasteboardWriter.writeText("#AABBCC", to: pasteboard)
        settle("取色之后过时合成结束")
        XCTAssertEqual(delivered, 0, "过时合成不能覆盖更新的取色结果")
        if case let .text(text)? = PasteboardReader.read(from: pasteboard) {
            XCTAssertEqual(text, "#AABBCC")
        } else {
            XCTFail("剪贴板应仍是颜色文本")
        }

        // ── 阶段四：历史 / 贴图写入（走应用共享的那一份代次）──
        try prepareAnnotatedCanvas()
        let sharedGeneration = ExportGeneration.shared
        delivered = 0
        CaptureSession.testingComposeDelay = 0.25
        let stalePin = makeSession(onCopy: { _ in delivered += 1 }, exportGeneration: sharedGeneration)
        stalePin.canvasRequestCopy(canvas)
        XCTAssertEqual(delivered, 0)

        let token = sharedGeneration.claim()
        XCTAssertTrue(sharedGeneration.isCurrent(token))
        PasteboardWriter.writeImage(Self.makeImage(width: 36, height: 28), to: pasteboard)
        settle("过时合成不能覆盖历史或贴图复制")
        XCTAssertEqual(delivered, 0, "过时的区域合成不能覆盖历史/贴图复制")
        guard case let .image(pinned, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("剪贴板应是贴图或历史复制的图像")
        }
        XCTAssertEqual(pinned.width, 36)
        XCTAssertEqual(pinned.height, 28)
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
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 40, height: 30),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 40, height: 30)
        ))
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
        let pin = try XCTUnwrap(board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 32, height: 24)
        ))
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
        let pin = try XCTUnwrap(board.present(
            image: image,
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 48, height: 32)
        ))
        waitUntil(5) { pin.ownedFileURL != nil }
        let url = try XCTUnwrap(pin.ownedFileURL)
        PinImageBacking.testingDecodeDelay = 0.25
        let copied = expectation(description: "关闭后复制仍完成")
        var copiedImage: CGImage?
        pin.withOriginalImage { loaded in
            copiedImage = loaded
            XCTAssertEqual(loaded?.width, 48)
            XCTAssertEqual(loaded?.height, 32)
            copied.fulfill()
        }
        pin.closePin()
        wait(for: [copied], timeout: 5)
        waitUntil(2) { !FileManager.default.fileExists(atPath: url.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "复制完成后应删除贴图文件")
        let result = try XCTUnwrap(copiedImage)
        XCTAssertNotNil(ImageExporter.pngData(result), "剪贴板延迟编码时，贴图文件可能已经删除")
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
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 30, height: 20),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 30, height: 20)
        ))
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

    /// 清单的四种异常形态都必须安全恢复：零字节、引用了暂时解不开的文件、越界路径、缺字段的旧清单。
    /// 四段共用同一套脚手架（独立目录 + 写清单 + restoreAll），原来写成四个用例只是抄了四遍。
    func testPinManifestVariantsRestoreSafely() throws {
        // ── 零字节清单：不得清扫贴图文件 ──
        let (zeroStore, zeroRoot) = try makePinStore("zero-sweep")
        defer { try? FileManager.default.removeItem(at: zeroRoot) }
        let zeroFile = try zeroStore.adopt(image: Self.makeImage(width: 20, height: 16))
        try Data().write(to: zeroStore.manifestURL)
        let zeroBoard = PinBoard(store: zeroStore)
        zeroBoard.restoreAll()
        XCTAssertEqual(zeroBoard.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zeroFile.path), "零字节清单不得清扫贴图文件")
        XCTAssertEqual(try Data(contentsOf: zeroStore.manifestURL).count, 0)

        // ── 清单引用但暂时解不开的文件：不得当孤儿删除，回写时记录必须保留 ──
        let (keepStore, keepRoot) = try makePinStore("unrestored")
        defer { try? FileManager.default.removeItem(at: keepRoot) }
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let goodURL = try keepStore.adopt(image: Self.makeImage(width: 24, height: 18))
        let badURL = keepRoot.appendingPathComponent("undecodable.png")
        try Data("not a png".utf8).write(to: badURL)
        let frame = CGRect(
            x: screen.visibleFrame.minX + 20,
            y: screen.visibleFrame.minY + 20,
            width: 48,
            height: 36
        )
        try keepStore.saveRecords([
            PersistedPin(fileName: goodURL.lastPathComponent, frame: frame, initialDisplaySize: CGSize(width: 24, height: 18)),
            PersistedPin(fileName: badURL.lastPathComponent, frame: frame, initialDisplaySize: CGSize(width: 24, height: 18))
        ])
        let keepBoard = PinBoard(store: keepStore)
        defer { keepBoard.closeAll() }
        keepBoard.restoreAll()
        XCTAssertEqual(keepBoard.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: badURL.path), "清单引用但暂时无法解码的文件不得当孤儿删除")
        keepBoard.flushPersistForTests()
        let names = Set(keepStore.loadRecords().map(\.fileName))
        XCTAssertTrue(names.contains(goodURL.lastPathComponent))
        XCTAssertTrue(names.contains(badURL.lastPathComponent), "回写清单应保留未能恢复的记录")

        // ── fileName 含 ..：既不读也不删，且清单保持可写 ──
        let (escapeStore, escapeRoot) = try makePinStore("escape")
        let outside = escapeRoot.deletingLastPathComponent()
            .appendingPathComponent("mypaste-outside-\(UUID().uuidString).png")
        try ImageExporter.write(Self.makeImage(width: 20, height: 16), to: outside)
        defer {
            try? FileManager.default.removeItem(at: escapeRoot)
            try? FileManager.default.removeItem(at: outside)
        }
        try writeManifest("""
        {"schemaVersion":1,"pins":[\
        {"id":"\(UUID().uuidString)","fileName":"../\(outside.lastPathComponent)","frame":[10,20,100,80],\
        "alpha":1,"alwaysOnTop":true,"initialDisplaySize":[100,80],"isHidden":false}]}
        """, to: escapeStore)
        let escapeBoard = PinBoard(store: escapeStore)
        defer { escapeBoard.closeAll() }
        escapeBoard.restoreAll()
        XCTAssertEqual(escapeBoard.count, 0, "越界的 fileName 不得被读取")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: outside.path),
            "贴图目录之外的文件既不能被读取也不能被删除"
        )
        XCTAssertTrue(
            escapeStore.canOverwriteManifest,
            "只有坏路径的记录属于垃圾数据，不应冻结清单，否则贴图从此永久不再落盘"
        )

        // ── 缺字段的旧清单：可解码、默认值正确、清单保持可写 ──
        let (legacyStore, legacyRoot) = try makePinStore("legacy")
        defer { try? FileManager.default.removeItem(at: legacyRoot) }
        let legacyID = UUID()
        // 旧清单没有 alpha / alwaysOnTop / initialDisplaySize / isHidden
        try writeManifest("""
        {"schemaVersion":1,"pins":[\
        {"id":"\(legacyID.uuidString)","fileName":"legacy.png","frame":[10,20,100,80]}]}
        """, to: legacyStore)
        let loaded = legacyStore.loadManifest()
        guard case let .success(pins) = loaded else {
            return XCTFail("缺字段的旧清单应能解码，实际是 \(loaded)")
        }
        XCTAssertEqual(pins.count, 1)
        XCTAssertEqual(pins[0].id, legacyID)
        XCTAssertEqual(pins[0].alpha, 1)
        XCTAssertTrue(pins[0].alwaysOnTop)
        XCTAssertFalse(pins[0].isHidden)
        XCTAssertEqual(pins[0].initialDisplaySize.width, 100, accuracy: 0.5)
        XCTAssertTrue(legacyStore.canOverwriteManifest, "缺字段不能把清单永久判成损坏")
        XCTAssertNoThrow(try legacyStore.saveRecords(pins))
        XCTAssertEqual(legacyStore.loadRecords().count, 1)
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
        XCTAssertTrue(ConfirmedWriteTracker.shared.hasPending, "后台合成期间退出也要等贴图交付")

        generation.claim()
        let settled = expectation(description: "贴图合成在剪贴板代次更新后仍交付")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(pinned, 1, "贴图交付不应被新的剪贴板写入取消")
    }

    // MARK: - v1.4 贴图持久化回归

    /// 贴图与历史库必须复用同一份 PNG：整图只编码一次
    func testPinFlowEncodesPNGOnceAndSharesBytesWithHistory() throws {
        let pinRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-once-\(UUID().uuidString)", isDirectory: true)
        let historyRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-history-once-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pinRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
        let suiteName = "mypaste.tests.v14.pinOnce"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let store = PinStore(rootURL: pinRoot)
        let board = PinBoard(store: store)
        let historyStore = HistoryStore(rootURL: historyRoot)
        let settings = AppSettings(defaults: defaults)
        settings.autoSave = false
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            board.closeAll()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pinRoot)
            try? FileManager.default.removeItem(at: historyRoot)
        }
        let controller = CaptureController(
            pinBoard: board,
            environment: CaptureEnvironment(
                pasteboard: pasteboard,
                historyStore: historyStore,
                settings: settings
            )
        )
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)

        PinEncodeCounter.reset()
        controller.presentPin(
            CaptureResult(
                image: Self.makeImage(width: 120, height: 90),
                screen: screen,
                screenRect: .zero,
                scale: 2
            )
        )
        waitUntil(10) { board.count == 1 }
        waitUntil(10) { historyStore.entries().count == 1 }
        waitUntil(10) { self.pinFiles(in: pinRoot).count == 1 }

        XCTAssertEqual(PinEncodeCounter.total(), 1, "贴图与历史必须复用同一份 PNG，不能各编码一次")
        XCTAssertEqual(PinEncodeCounter.count("pinStore"), 0, "贴图文件不应再整图编码一次")

        let pinFile = try XCTUnwrap(self.pinFiles(in: pinRoot).first)
        let historyFile = try XCTUnwrap(historyStore.entries().first?.url)
        XCTAssertEqual(
            try Data(contentsOf: pinFile),
            try Data(contentsOf: historyFile),
            "贴图文件与历史原图必须是同一份字节"
        )
    }

    /// 贴图窗口不等整图编码：先出现，编码完成后再回填文件
    func testPinWindowAppearsBeforePNGEncodingCompletes() throws {
        let pinRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-immediate-\(UUID().uuidString)", isDirectory: true)
        let historyRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-history-immediate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pinRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
        let suiteName = "mypaste.tests.v14.pinImmediate"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let store = PinStore(rootURL: pinRoot)
        let board = PinBoard(store: store)
        let historyStore = HistoryStore(rootURL: historyRoot)
        let settings = AppSettings(defaults: defaults)
        settings.autoSave = false
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            board.closeAll()
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: pinRoot)
            try? FileManager.default.removeItem(at: historyRoot)
        }
        let controller = CaptureController(
            pinBoard: board,
            environment: CaptureEnvironment(
                pasteboard: pasteboard,
                historyStore: historyStore,
                settings: settings
            )
        )
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)

        controller.presentPin(
            CaptureResult(
                image: Self.makeImage(width: 120, height: 90),
                screen: screen,
                screenRect: .zero,
                scale: 2
            )
        )
        // 贴图窗口立即出现：不能等整图编码（5K 屏要 0.4~1.5s）
        XCTAssertEqual(board.count, 1, "贴图窗口应立即出现，不等整图编码")
        XCTAssertTrue(ConfirmedWriteTracker.shared.hasPending, "宿主编码 PNG 时不得提前退出")
        // 文件内容随后回填
        waitUntil(10) { !ConfirmedWriteTracker.shared.hasPending && !historyStore.entries().isEmpty }
        XCTAssertEqual(self.pinFiles(in: pinRoot).count, 1, "编码完成后应回填贴图文件")
        XCTAssertNotNil(board.controllers.first?.ownedFileURL)
    }

    /// 原图文件缺失的记录：正常清单丢弃并写回，文案说「已从清单移除」；
    /// 清单损坏（.partial）时按设计不写回，文案必须说「未写回」，否则与实际行为不符。
    func testRestoreWithMissingPinFile() throws {
        // ── 正常清单：丢弃、写回、提示移除 ──
        let (store, root) = try makePinStore("missing-pin")
        defer { try? FileManager.default.removeItem(at: root) }
        try writeManifest("""
        {"schemaVersion":1,"pins":[\
        {"id":"\(UUID().uuidString)","fileName":"gone.png","frame":[10,20,100,80],\
        "alpha":1,"alwaysOnTop":true,"initialDisplaySize":[100,80],"isHidden":false}]}
        """, to: store)
        let board = PinBoard(store: store)
        defer { board.closeAll() }
        board.restoreAll()
        XCTAssertEqual(board.count, 0, "文件已缺失的贴图不应被恢复")
        XCTAssertEqual(board.missingFileCount, 1, "缺失的贴图必须被计数并提示用户")
        XCTAssertTrue(store.loadRecords().isEmpty, "文件已缺失的记录不应写回清单")
        XCTAssertTrue(
            board.lastMissingFileNoticeDetail?.contains("已从清单移除") == true,
            "清单确实被写回时，文案应说明记录已移除"
        )

        // ── 损坏清单：缺失文件的记录仍在原清单里，原文件必须保持原样 ──
        let (partialStore, partialRoot) = try makePinStore("missing-partial")
        defer { try? FileManager.default.removeItem(at: partialRoot) }
        try writeManifest("""
        {"schemaVersion":1,"pins":[\
        {"id":"\(UUID().uuidString)","fileName":"gone.png","frame":[10,20,100,80],\
        "alpha":1,"alwaysOnTop":true,"initialDisplaySize":[100,80],"isHidden":false},\
        {"id":"not-a-uuid","fileName":"broken.png"}]}
        """, to: partialStore)
        let original = try Data(contentsOf: partialStore.manifestURL)
        let partialBoard = PinBoard(store: partialStore)
        defer { partialBoard.closeAll() }
        partialBoard.restoreAll()
        XCTAssertEqual(partialBoard.missingFileCount, 1)
        XCTAssertEqual(
            try Data(contentsOf: partialStore.manifestURL),
            original,
            "清单损坏时按设计不写回，原文件必须保持原样"
        )
        XCTAssertTrue(
            partialBoard.lastMissingFileNoticeDetail?.contains("未写回") == true,
            "清单未写回时，文案不能说记录已从清单移除"
        )
    }

    /// 显示位图必须按显示尺寸解码，不能整图解码后缩放
    func testDisplayBitmapIsDecodedAtTargetSizeInsteadOfFullResolution() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-display-\(UUID().uuidString).png")
        try ImageExporter.write(Self.makeImage(width: 800, height: 600), to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let backing = PinImageBacking(
            fileURL: url,
            pixelSize: CGSize(width: 800, height: 600),
            pointSize: CGSize(width: 100, height: 75),
            backingScale: 2
        )
        waitUntil(5) { backing.displayPixelCount > 0 }
        XCTAssertEqual(backing.displayPixelCount, 200 * 150, "显示位图尺寸必须是显示尺寸 × backingScale")
        XCTAssertLessThan(backing.displayPixelCount, 800 * 600)
        XCTAssertEqual(
            PinImageBacking.testingLastThumbnailMaxPixelSize,
            200,
            "解码目标边长必须是显示尺寸，不能是原图尺寸"
        )
        XCTAssertEqual(backing.retainedOriginalPixelCount, 0, "不应常驻全分辨率原图")
    }

    /// 内存原图还在时，显示位图重建必须放到后台，不能同步卡住主线程
    func testDisplayRebuildWithInMemoryOriginalRunsOffMainThread() throws {
        let backing = PinImageBacking(
            image: Self.makeImage(width: 400, height: 300),
            pointSize: CGSize(width: 200, height: 150),
            backingScale: 1
        )
        // 首帧同步产出。接下来这次重建必须留在后台：返回时仍是上一张位图
        waitUntil(5) { backing.currentDisplayImage != nil }
        XCTAssertNotNil(backing.currentDisplayImage, "首帧应同步产出显示位图")
        XCTAssertEqual(backing.displayPixelCount, 200 * 150)

        backing.rebuildDisplay(pointSize: CGSize(width: 100, height: 75), backingScale: 1)
        XCTAssertEqual(
            backing.displayPixelCount,
            200 * 150,
            "内存原图的整图重采样必须放到后台，不能在主线程同步完成"
        )
        waitUntil(5) { backing.displayPixelCount == 100 * 75 }
        XCTAssertEqual(backing.displayPixelCount, 100 * 75)
    }

    /// adopt 还在途时贴图记录必须已经进清单，中途退出不能丢记录
    func testPinRecordIsPersistedWhileAdoptIsStillInFlight() throws {
        defer { PinBoard.testingAdoptDelay = 0 }
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-inflight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = PinStore(rootURL: root)
        let board = PinBoard(store: store)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        PinBoard.testingAdoptDelay = 0.5
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 40, height: 30),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 40, height: 30)
        ))
        XCTAssertNil(pin.ownedFileURL, "文件还在写，不应已经有落盘文件")

        let records = store.loadRecords()
        XCTAssertEqual(records.count, 1, "贴图创建时就要写进清单")
        XCTAssertEqual(records.first?.id, pin.persistenceID)
        let fileName = try XCTUnwrap(records.first?.fileName)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent(fileName).path),
            "文件此时还没落盘"
        )
    }

    /// 隐藏贴图必须给出用户看得见的反馈，不能把提示画在已隐藏的视图上
    func testHidingPinShowsVisibleFeedbackInsteadOfHudOnHiddenView() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, pinRoot) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: pinRoot)
        }
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 40, height: 30),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 40, height: 30)
        ))
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        var feedback: String?
        view.hideFeedback = { title, _ in feedback = title }

        view.hidePin()

        XCTAssertNotNil(feedback, "隐藏贴图必须有可见反馈")
        XCTAssertNil(view.hudText, "提示不能画在已经隐藏的视图上")
        XCTAssertNotEqual(pin.window?.isVisible, true, "贴图应已隐藏")
    }

    /// 保存在途时删除贴图，原图文件必须被删除（不能残留到下次启动清扫）
    func testDeletingPinDuringInFlightSaveStillDeletesOwnedFile() throws {
        defer { PinImageBacking.testingDecodeDelay = 0 }
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-inflight-save-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let saveURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-inflight-save-out-\(UUID().uuidString).png")
        let store = PinStore(rootURL: root)
        let board = PinBoard(store: store)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: saveURL)
        }
        // 整个场景放在 autoreleasepool 里：贴图被关掉后不再有人持有它
        var owned: URL?
        let saved = expectation(description: "删除贴图后已确认的保存仍须成功")
        autoreleasepool {
            board.present(
                image: Self.makeImage(width: 48, height: 32),
                at: nil,
                screen: screen,
                scale: 2,
                preferredSize: CGSize(width: 48, height: 32)
            )
            waitUntil(5) { store.loadRecords().count == 1 }
            // 等贴图文件就绪：内存原图已释放，复制 / 保存才会走解码文件的路径
            waitUntil(5) { ownedFileURL(board: board) != nil }
            if let fileName = store.loadRecords().first?.fileName {
                owned = root.appendingPathComponent(fileName)
            }
            PinImageBacking.testingDecodeDelay = 0.3
            board.controllers.first?.writeOriginal(to: saveURL) { error in
                XCTAssertNil(error)
                saved.fulfill()
            }
            board.closeAll()
        }
        let ownedURL = try XCTUnwrap(owned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownedURL.path))

        wait(for: [saved], timeout: 5)
        XCTAssertEqual(PinImageBacking.imagePixelSize(at: saveURL), CGSize(width: 48, height: 32))
        waitUntil(5) { !FileManager.default.fileExists(atPath: ownedURL.path) }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ownedURL.path),
            "在途保存结束后贴图文件必须删除，不能残留到下次启动清扫"
        )
    }

    // MARK: - Helpers

    /// 新建一块「选区 + 一个矩形标注」的画布：过期合成的每个阶段都要从同一份初始状态起步
    private func prepareAnnotatedCanvas() throws {
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
        drag(from: CGPoint(x: 40, y: 40), to: CGPoint(x: 240, y: 160))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 140, y: 120))
        XCTAssertEqual(canvas.annotations.count, 1)
    }

    /// 等后台合成真的结束（用例里把合成延迟设成 0.25s）
    private func settle(_ description: String) {
        let settled = expectation(description: description)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
    }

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

    /// 一个独立的贴图目录 + store（各恢复用例都从这里起步）
    private func makePinStore(_ name: String) throws -> (PinStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (PinStore(rootURL: root), root)
    }

    /// 直接写一份手工清单（构造异常清单用）
    private func writeManifest(_ payload: String, to store: PinStore) throws {
        try Data(payload.utf8).write(to: store.manifestURL)
    }

    private func makeIsolatedBoard() throws -> (PinBoard, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (PinBoard(store: PinStore(rootURL: root)), root)
    }

    /// 贴图目录里的 PNG 文件
    private func pinFiles(in root: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        )) ?? []).filter { $0.pathExtension.lowercased() == "png" }
    }

    /// 贴图自己的原图文件（贴图文件就绪后才有值）
    private func ownedFileURL(board: PinBoard) -> URL? {
        board.controllers.first?.ownedFileURL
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
