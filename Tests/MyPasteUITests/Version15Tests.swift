import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 对照功能与性能优化表的回归：先保护已确认输出和贴图原件，再减少不可见窗口的工作。
@MainActor
final class Version15Tests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SelectionCanvasView!
    private var captured: CapturedScreen!
    private var originalPinLimit = 20
    private var originalLastTool: Tool = .move

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        originalPinLimit = AppSettings.shared.pinLimit
        originalLastTool = AppSettings.shared.lastTool
        AppSettings.shared.lastTool = .move
        PinBoard.testingAdoptDelay = 0
        PinImageBacking.testingDecodeDelay = 0
        PinImageBacking.testingResetDisplayDecodeCount()
        HistoryWindowController.testingReloadDelay = 0
        let screen = NSScreen.main ?? NSScreen.screens[0]
        captured = CapturedScreen(screen: screen, image: Self.makeSplitImage(width: 1600, height: 1200, splitX: 200), scale: 2)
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
        AppSettings.shared.pinLimit = originalPinLimit
        AppSettings.shared.lastTool = originalLastTool
        PinBoard.testingAdoptDelay = 0
        HistoryWindowController.testingReloadDelay = 0
        window?.close()
        canvas = nil
        window = nil
        captured = nil
        super.tearDown()
    }

    // MARK: - P1 导出保留最后一笔

    func testPrepareForExportCommitsInProgressMosaicStroke() throws {
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 420))
        press("d", keyCode: 2, modifiers: .command)
        sendMouse(.leftMouseDown, at: CGPoint(x: 140, y: 160))
        sendMouse(.leftMouseDragged, at: CGPoint(x: 260, y: 200))
        XCTAssertGreaterThan(canvas.inProgressStrokePointCount, 0)
        XCTAssertTrue(canvas.annotations.isEmpty)

        let prepared = try XCTUnwrap(canvas.prepareForExport())
        XCTAssertEqual(prepared.annotations.count, 1, "尚未松手的马赛克必须进入导出列表")
        guard case .mosaic = prepared.annotations[0].kind else {
            return XCTFail("导出应包含正在涂抹的马赛克")
        }
        XCTAssertEqual(canvas.inProgressStrokePointCount, 0)
    }

    func testPrepareForExportCommitsMovedAnnotation() throws {
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 420))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 140, y: 140), to: CGPoint(x: 240, y: 220))
        canvas.tool = .move
        let original = canvas.annotations[0]
        // 未填充矩形只有描边可命中，点中心会落到选区上
        sendMouse(.leftMouseDown, at: CGPoint(x: 140, y: 180))
        sendMouse(.leftMouseDragged, at: CGPoint(x: 200, y: 210))
        XCTAssertNotNil(canvas.movingAnnotationOverlay)

        let prepared = try XCTUnwrap(canvas.prepareForExport())
        XCTAssertEqual(prepared.annotations.count, 1)
        XCTAssertNotEqual(prepared.annotations[0], original, "导出应使用拖动中的新位置")
        XCTAssertNil(canvas.movingAnnotationOverlay)
    }

    // MARK: - P1 退出前完成已确认写入

    func testConfirmedPinWriteFinishesBeforeIdle() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, root) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        PinBoard.testingAdoptDelay = 0.25
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 40, height: 30),
            at: nil,
            screen: screen,
            scale: 2
        ))
        XCTAssertTrue(ConfirmedWriteTracker.shared.hasPending, "贴图原图还在后台写盘")
        let finished = expectation(description: "已确认写入完成")
        Task {
            let idle = await ConfirmedWriteTracker.shared.waitUntilIdle(timeout: 3)
            XCTAssertTrue(idle)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 4)
        XCTAssertNotNil(pin.ownedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(pin.ownedFileURL).path))
        XCTAssertFalse(ConfirmedWriteTracker.shared.hasPending)
    }

    // MARK: - P1 历史复制不依赖原文件存活

    func testTruncatedHistoryPNGDoesNotReplaceClipboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.writeText("保留原内容", to: pasteboard)
        PasteboardWriter.writePNGData(Data([137, 80, 78, 71, 13, 10, 26, 10]), to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "保留原内容")
    }

    func testHistoryCopyKeepsPNGAndTIFFAfterSourceDeleted() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-history-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = Self.makeImage(width: 48, height: 32)
        let recorded = expectation(description: "历史写入")
        var entry: HistoryEntry?
        store.record(image, completion: { recordedEntry in
            entry = recordedEntry
            recorded.fulfill()
        })
        wait(for: [recorded], timeout: 5)
        let historyEntry = try XCTUnwrap(entry)
        let png = try Data(contentsOf: historyEntry.url, options: .mappedIfSafe)
        XCTAssertTrue(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.mypaste.tests.history-copy.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        PasteboardWriter.writePNGData(png, to: pasteboard)
        try FileManager.default.removeItem(at: historyEntry.url)

        let pastedPNG = try XCTUnwrap(pasteboard.data(forType: .png))
        let pastedTIFF = try XCTUnwrap(pasteboard.data(forType: .tiff))
        let pngRep = try XCTUnwrap(NSBitmapImageRep(data: pastedPNG))
        let tiffRep = try XCTUnwrap(NSBitmapImageRep(data: pastedTIFF))
        XCTAssertEqual(pngRep.pixelsWide, 48)
        XCTAssertEqual(pngRep.pixelsHigh, 32)
        XCTAssertEqual(tiffRep.pixelsWide, 48)
        XCTAssertEqual(tiffRep.pixelsHigh, 32)
        XCTAssertEqual(pastedPNG, png)
    }

    // MARK: - P1 贴图超限

    func testPinLimitCancelLeavesPinsAndFilesUnchanged() throws {
        AppSettings.shared.pinLimit = 5
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, root) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let image = Self.makeImage(width: 32, height: 24)
        for _ in 0..<5 {
            XCTAssertNotNil(board.present(image: image, at: nil, screen: screen, scale: 2))
        }
        waitUntil(5) { board.controllers.allSatisfy { $0.ownedFileURL != nil } }
        let filesBefore = try pinFiles(in: root)
        let idsBefore = board.controllers.map(\.persistenceID)
        board.onPinLimitReached = { _ in nil }
        XCTAssertNil(board.present(image: image, at: nil, screen: screen, scale: 2))
        XCTAssertEqual(board.count, 5)
        XCTAssertEqual(board.controllers.map(\.persistenceID), idsBefore)
        XCTAssertEqual(try pinFiles(in: root), filesBefore)
    }

    func testRestoreKeepsOverLimitPinsAndFiles() throws {
        AppSettings.shared.pinLimit = 5
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-over-limit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        var records: [PersistedPin] = []
        for index in 0..<6 {
            let fileURL = try store.adopt(image: Self.makeImage(width: 20, height: 16))
            records.append(PersistedPin(
                fileName: fileURL.lastPathComponent,
                frame: CGRect(x: screen.visibleFrame.minX + 20 + CGFloat(index) * 8, y: screen.visibleFrame.minY + 20, width: 40, height: 30),
                originalText: nil,
                initialDisplaySize: CGSize(width: 40, height: 30),
                isHidden: index >= 5
            ))
        }
        try store.saveRecords(records)
        let board = PinBoard(store: store)
        defer { board.closeAll() }
        board.restoreAll()
        XCTAssertEqual(board.count, 6, "重启恢复超限清单时应保留全部记录")
        XCTAssertEqual(try pinFiles(in: root).count, 6)
    }

    func testAbandoningPendingPinClearsUnsavedStateAndManifestRecord() throws {
        let (board, root) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 80, height: 60),
            at: CGRect(x: 100, y: 100, width: 80, height: 60),
            screen: screen,
            scale: 2,
            waitsForHostPNG: true
        ))
        XCTAssertTrue(board.hasUnsavedPins, "等宿主回填 PNG 期间应算作有未保存文件")
        XCTAssertEqual(PinStore(rootURL: root).loadRecords().count, 1, "清单应已写入这条记录")

        board.abandonPendingFile(for: pin)
        XCTAssertFalse(board.hasUnsavedPins, "作废计划后不能再算作未保存文件")
        XCTAssertTrue(PinStore(rootURL: root).loadRecords().isEmpty, "清单不应保留未落盘的记录")
        XCTAssertEqual(board.count, 1, "贴图窗口仍可使用")
        XCTAssertNil(pin.plannedFileURL)
    }

    // MARK: - P2 模糊边缘与导出一致

    func testBlurNearSelectionEdgeMatchesExport() throws {
        let selection = CGRect(x: 100, y: 80, width: 240, height: 180)
        let blur = Annotation(
            kind: .blur(CGRect(x: 0, y: 0, width: 80, height: 60)),
            color: .red,
            lineWidth: 4
        )
        canvas.configureForSnapshot(
            selection: selection,
            annotations: [blur],
            tool: .move,
            color: .red,
            lineWidth: 4,
            withToolbar: false
        )
        let layer = try XCTUnwrap(canvas.committedAnnotationLayer(for: selection, visibleAnnotations: [blur]))
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: captured.image,
            selectionRect: selection,
            screenScale: captured.scale,
            annotations: [blur]
        ))
        XCTAssertEqual(layer.width, composed.width)
        XCTAssertEqual(layer.height, composed.height)
        let layerSampler = PixelSampler(image: layer)
        let exportSampler = PixelSampler(image: composed)
        // 选区内侧靠近边缘：画布不得混入选区外的底色
        for point in [CGPoint(x: 4, y: 4), CGPoint(x: 20, y: 8), CGPoint(x: 8, y: 24)] {
            let a = try XCTUnwrap(layerSampler.color(at: point))
            let b = try XCTUnwrap(exportSampler.color(at: point))
            XCTAssertEqual(a.red, b.red, accuracy: 0.04)
            XCTAssertEqual(a.green, b.green, accuracy: 0.04)
            XCTAssertEqual(a.blue, b.blue, accuracy: 0.04)
        }
    }

    // MARK: - P2 隐藏手柄不抢拖动

    func testHorizontalStrokeCenterDragMovesInsteadOfResizing() throws {
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 420))
        press("b", keyCode: 11, modifiers: .command)
        drag(from: CGPoint(x: 140, y: 200), to: CGPoint(x: 360, y: 200))
        canvas.tool = .move
        let stroke = try XCTUnwrap(canvas.annotations.first)
        XCTAssertFalse(canvas.annotationSelectionBox(stroke).showsHandles, "水平笔迹选中框不应显示手柄")
        let center = CGPoint(
            x: 80 + stroke.contentBounds.midX,
            y: 80 + stroke.contentBounds.midY
        )
        sendMouse(.leftMouseDown, at: center)
        guard case .movingAnnotation = canvas.dragState else {
            return XCTFail("点水平笔迹中心应开始移动，而不是缩放")
        }
        sendMouse(.leftMouseUp, at: center)
    }

    func testRectangleStillResizesFromHandle() throws {
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 420))
        press("r", keyCode: 15, modifiers: .command)
        drag(from: CGPoint(x: 140, y: 140), to: CGPoint(x: 280, y: 240))
        canvas.tool = .move
        let rect = try XCTUnwrap(canvas.annotations.first)
        XCTAssertTrue(canvas.annotationSelectionBox(rect).showsHandles)
        let handle = CGPoint(x: 80 + rect.contentBounds.maxX, y: 80 + rect.contentBounds.maxY)
        sendMouse(.leftMouseDown, at: handle)
        guard case .resizingAnnotation = canvas.dragState else {
            return XCTFail("正常矩形仍应从手柄缩放")
        }
        sendMouse(.leftMouseUp, at: handle)
    }

    // MARK: - P2 关历史窗口停止后台工作

    func testClosingHistoryWindowDropsLateScanAndThumbnails() throws {
        let historyRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-history-close-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
        let (board, pinRoot) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: historyRoot)
            try? FileManager.default.removeItem(at: pinRoot)
        }
        let store = HistoryStore(rootURL: historyRoot)
        let recorded = expectation(description: "写入历史")
        store.record(Self.makeImage(width: 60, height: 40), completion: { _ in recorded.fulfill() })
        wait(for: [recorded], timeout: 5)

        let controller = HistoryWindowController(store: store, pinBoard: board)
        HistoryWindowController.testingReloadDelay = 0.35
        controller.showWindow()
        let historyWindow = try XCTUnwrap(NSApp.windows.first { $0.title == "历史记录" && $0.isVisible })
        historyWindow.close()
        let settled = expectation(description: "晚到扫描结束")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(controller.testingEntryCount, 0, "关窗后晚到的扫描不得重新填列表")
        XCTAssertEqual(controller.testingThumbnailCount, 0)
        XCTAssertEqual(controller.testingThumbnailDecodeCount, 0, "关窗后不应再启动缩略图解码")
    }

    func testRapidHistoryScrollingDoesNotRefillOffscreenCards() throws {
        let (board, root) = try makeIsolatedBoard()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root.appendingPathComponent("History"))
        let image = Self.makeImage(width: 80, height: 60)
        for _ in 0..<48 { try store.recordSync(image, limit: 50) }
        let controller = HistoryWindowController(store: store, pinBoard: board)
        controller.showWindow()
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        defer { window.close() }
        let scroll = try XCTUnwrap(window.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let grid = try XCTUnwrap(scroll.documentView as? HistoryGridView)
        waitUntil(3) { grid.cards.first?.thumbnail != nil }
        XCTAssertNotNil(grid.cards.first?.thumbnail)
        XCTAssertNil(grid.cards.last?.thumbnail)

        let bottom = grid.bounds.height - scroll.contentSize.height
        for offset in 0..<8 {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom - CGFloat(offset)))
        }
        waitUntil(3) { grid.cards.last?.thumbnail != nil }
        XCTAssertNotNil(grid.cards.last?.thumbnail)
        scroll.contentView.scroll(to: .zero)
        let settled = expectation(description: "滚动期间发出的请求返回")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settled.fulfill() }
        wait(for: [settled], timeout: 3)
        XCTAssertNotNil(grid.cards.first?.thumbnail)
        XCTAssertNil(grid.cards.last?.thumbnail, "过期请求不能给离屏卡片回填图片")
        XCTAssertLessThan(controller.testingThumbnailDecodeCount, grid.cards.count, "不应重复解码同一批图片")
    }

    // MARK: - P2 隐藏贴图按需解码

    func testHiddenPinsDoNotDecodeDisplayOnRestore() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-hidden-decode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        var records: [PersistedPin] = []
        for index in 0..<3 {
            let fileURL = try store.adopt(image: Self.makeImage(width: 40, height: 30))
            records.append(PersistedPin(
                fileName: fileURL.lastPathComponent,
                frame: CGRect(x: screen.visibleFrame.minX + 24, y: screen.visibleFrame.minY + 24, width: 80, height: 60),
                originalText: nil,
                initialDisplaySize: CGSize(width: 80, height: 60),
                isHidden: true
            ))
            _ = index
        }
        try store.saveRecords(records)
        PinImageBacking.testingResetDisplayDecodeCount()
        let board = PinBoard(store: store)
        defer { board.closeAll() }
        board.restoreAll()
        XCTAssertEqual(board.count, 3)
        XCTAssertEqual(board.visibleCount, 0)
        let settled = expectation(description: "确认没有后台显示解码")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertEqual(PinImageBacking.testingDisplayDecodeCount, 0, "隐藏贴图恢复时不应解码显示位图")

        board.showAll()
        waitUntil(5) { PinImageBacking.testingDisplayDecodeCount > 0 }
        waitUntil(5) { board.controllers.allSatisfy(\.hasDisplayImage) }
        XCTAssertEqual(board.controllers.first?.displayPixelCount ?? 0 > 0, true)
    }

    // MARK: - P2 共享 PNG 编码

    func testSharedPNGEncoderCoalescesConcurrentRequests() {
        PinEncodeCounter.reset()
        let encoder = SharedPNGEncoder(image: Self.makeImage(width: 80, height: 60))
        let group = DispatchGroup()
        var results: [Data] = []
        let lock = NSLock()
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = encoder.pngData()
                lock.lock()
                if let data { results.append(data) }
                lock.unlock()
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(results.count, 4)
        XCTAssertEqual(Set(results).count, 1)
        XCTAssertEqual(PinEncodeCounter.count("png"), 1)
        XCTAssertEqual(encoder.pngData(), results[0])
        XCTAssertEqual(PinEncodeCounter.count("png"), 1)
    }

    // MARK: - P2 清单跳过重复保存

    func testUnchangedPinManifestIsNotRewritten() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, root) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let store = PinStore(rootURL: root)
        _ = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 30, height: 20),
            at: nil,
            screen: screen,
            scale: 2
        ))
        waitUntil(5) { board.controllers.first?.ownedFileURL != nil }
        board.persist()
        let writes = board.persistWriteCount
        XCTAssertGreaterThan(writes, 0)
        board.persist()
        board.persist()
        XCTAssertEqual(board.persistWriteCount, writes, "内容不变时不应重复写清单")
        try FileManager.default.removeItem(at: store.manifestURL)
        XCTAssertTrue(board.persist())
        XCTAssertEqual(store.loadRecords().count, 1, "清单缺失时不能只根据内存快照跳过写入")
        let damaged = Data("broken".utf8)
        try damaged.write(to: store.manifestURL)
        XCTAssertFalse(board.persist(), "清单被截断时不能报告保存成功")
        XCTAssertEqual(try Data(contentsOf: store.manifestURL), damaged)
    }

    func testRapidVisibilityTogglePersistsFinalVisibleState() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, root) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let store = PinStore(rootURL: root)
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 30, height: 20),
            at: nil,
            screen: screen,
            scale: 2
        ))
        waitUntil(5) { pin.ownedFileURL != nil }
        board.flushPersistForTests()
        XCTAssertTrue(board.persist())

        board.hideAll()
        board.showAll()
        XCTAssertTrue(board.persist())

        XCTAssertTrue(pin.window?.isVisible == true)
        XCTAssertEqual(store.loadRecords().map(\.isHidden), [false])
    }

    func testCloseAfterStalePersistCallbackDoesNotLeaveMissingFileInManifest() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let (board, root) = try makeIsolatedBoard()
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let store = PinStore(rootURL: root)
        let image = Self.makeImage(width: 30, height: 20)
        let fileA = try store.writePinFile(named: "a.png", image: image)
        let fileB = try store.writePinFile(named: "b.png", image: image)
        _ = try XCTUnwrap(board.present(
            image: image,
            at: CGRect(x: 100, y: 100, width: 80, height: 60),
            screen: screen,
            scale: 2,
            originalFileURL: fileA
        ))
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(board.persist())

        // hideAll 入队异步写；用同一串行队列的同步读等它写完并入队 MainActor 回调。
        board.hideAll()
        _ = store.loadManifest()
        // 旧回调执行前同步贴上 B（内部走 persistNow），再放行旧回调。
        let pinB = try XCTUnwrap(board.present(
            image: image,
            at: CGRect(x: 250, y: 100, width: 80, height: 60),
            screen: screen,
            scale: 2,
            originalFileURL: fileB
        ))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        pinB.closePin()
        XCTAssertTrue(board.persist())
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileB.path))
        let manifest = store.loadRecords()
        XCTAssertEqual(manifest.map(\.fileName), [fileA.lastPathComponent])
        XCTAssertEqual(manifest.count, board.count)
    }

    // MARK: - P3 仅复制

    func testCopyOnlySkipsArchiveAndAutoSaveForThisCaptureOnly() throws {
        let suite = "mypaste-copy-only-\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let settings = AppSettings(defaults: defaults)
        settings.autoSave = true
        settings.playSound = false
        settings.saveDirectory = root.appendingPathComponent("Exports")
        let store = HistoryStore(rootURL: root.appendingPathComponent("History"))
        let controller = CaptureController(environment: CaptureEnvironment(
            pasteboard: pasteboard, historyStore: store, settings: settings
        ))
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 220, y: 180))
        let copyOnly = controller.makeSession(screens: [], mode: .edit)
        canvas.session = copyOnly
        press("y", keyCode: 16, modifiers: .command)
        let copied = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(NSBitmapImageRep(data: copied)?.pixelsWide, 280)
        XCTAssertTrue(store.entries().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.saveDirectory.path))

        let normal = controller.makeSession(screens: [], mode: .edit)
        canvas.session = normal
        PinEncodeCounter.reset()
        press("c", keyCode: 8, modifiers: .command)
        let png = try XCTUnwrap(pasteboard.data(forType: .png))
        waitUntil(5) { (try? self.pinFiles(in: settings.saveDirectory).count) == 1 }
        XCTAssertEqual(try pinFiles(in: settings.saveDirectory).count, 1)
        let entries = store.entries()
        XCTAssertEqual(entries.count, 1, "仅普通复制应入库")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(entries.first).url), png)
        XCTAssertEqual(PinEncodeCounter.count("png"), 1)
    }

    func testCopyOnlyShortcutIsRegisteredAndDoesNotCollideWithMenu() throws {
        XCTAssertTrue(SelectionCanvasView.commandShortcuts.contains { $0.command == .copyOnly && $0.key == "y" })
        let menu = AppDelegate.makeMainMenu(target: nil)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "y",
            charactersIgnoringModifiers: "y",
            isARepeat: false,
            keyCode: 16
        ))
        XCTAssertFalse(menu.performKeyEquivalent(with: event), "⌘Y 不能被主菜单吃掉")
    }

    func testLongStrokePreviewMatchesFullRender() throws {
        let size = CGRect(x: 0, y: 0, width: 256, height: 128)
        let context = try XCTUnwrap(BitmapContext.make(width: 256, height: 128, colorSpace: CGColorSpaceCreateDeviceRGB()))
        let source = RenderSource(image: captured.image, pixelsPerPoint: 1)
        func pixels() throws -> Data {
            try XCTUnwrap(context.makeImage()?.dataProvider?.data) as Data
        }
        for count in [100, 1_000, 5_000] {
            let cache = StrokePathCache()
            var points = (0..<count).map { CGPoint(x: 10 + ($0 % 200), y: 10 + ($0 / 200) * 3) }
            var timings: [Double] = []
            for step in 0...20 {
                points.append(CGPoint(x: 210 - step * 5, y: step.isMultiple(of: 2) ? 30 : 96))
                context.clear(size)
                let start = CFAbsoluteTimeGetCurrent()
                AnnotationRenderer.draw(annotation: Annotation(kind: .marker(points: points)),
                                        in: context, source: source, quality: .preview, strokePathCache: cache)
                if step > 0 { timings.append((CFAbsoluteTimeGetCurrent() - start) * 1000) }
            }
            print("marker preview \(count) points p95 (ms): \(timings.sorted()[18])")
            for kind in [AnnotationKind.marker(points: points), .pen(points: points), .mosaic(points: points)] {
                let annotation = Annotation(kind: kind)
                context.clear(size)
                AnnotationRenderer.draw(annotation: annotation, in: context, source: source, quality: .preview, strokePathCache: cache)
                let preview = try pixels()
                context.clear(size)
                AnnotationRenderer.draw(annotation: annotation, in: context, source: source)
                XCTAssertEqual(try pixels(), preview, "缓存不得改变笔迹像素：\(count) 点")
            }
        }
    }

    // MARK: - Helpers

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

    private func makeIsolatedBoard() throws -> (PinBoard, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (PinBoard(store: PinStore(rootURL: root)), root)
    }

    private func pinFiles(in root: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "png" }
            .map(\.lastPathComponent)
            .sorted()
    }

    private func waitUntil(_ timeout: TimeInterval, condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func makeImage(width: Int, height: Int) -> CGImage {
        let context = BitmapContext.make(width: width, height: height, colorSpace: CGColorSpaceCreateDeviceRGB())!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// 选区左侧为蓝、选区内为红：模糊若采到选区外就会混色。
    private static func makeSplitImage(width: Int, height: Int, splitX: Int) -> CGImage {
        let context = BitmapContext.make(width: width, height: height, colorSpace: CGColorSpaceCreateDeviceRGB())!
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: splitX, height: height))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: splitX, y: 0, width: width - splitX, height: height))
        return context.makeImage()!
    }
}
