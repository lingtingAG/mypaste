import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class TextExtractionTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SelectionCanvasView!
    private var captured: CapturedScreen!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
    }

    override func tearDown() {
        CaptureSession.testingComposeDelay = 0
        PinImageBacking.testingDecodeDelay = 0
        window?.close()
        window = nil
        canvas = nil
        captured = nil
        super.tearDown()
    }

    func testExtractTextCommandUsesShiftCommandT() throws {
        let entry = try XCTUnwrap(
            SelectionCanvasView.commandShortcuts.first { $0.command == .extractText }
        )
        XCTAssertEqual(entry.key, "t")
        XCTAssertEqual(entry.modifiers, [.command, .shift])
    }

    func testToolbarExposesExtractTextButtonWithCommandTableHint() throws {
        let toolbar = EditorToolbarView()
        toolbar.frame = NSRect(origin: .zero, size: toolbar.intrinsicContentSize)
        toolbar.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(
            toolbar.descendants(of: ToolbarButton.self).first { $0.accessibilityLabel() == "提取文字" }
        )
        XCTAssertNotNil(button.image, "提取文字按钮必须有可用符号")
        let label = SelectionCanvasView.shortcutLabel(key: "t", modifiers: [.command, .shift])
        XCTAssertTrue(
            toolbar.buttonTooltips.contains("提取文字 (\(label))"),
            "提示必须来自命令表：\(toolbar.buttonTooltips)"
        )
    }

    func testPinContextMenuOffersExtractText() throws {
        let pin = PinWindowController(
            image: try XCTUnwrap(Self.makeImage(width: 40, height: 30, lines: [])),
            frame: NSRect(x: 0, y: 0, width: 40, height: 30),
            originalText: nil
        )
        defer { pin.closePin() }
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        XCTAssertTrue(view.makeContextMenu().items.map(\.title).contains("提取文字"))
    }

    /// 端到端：走真实入口 → 合成 → Vision → 写注入的剪贴板
    func testExtractTextWritesRecognizedTextToPasteboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try prepareCanvas(lines: ["MyPaste 取字验收 ALPHA", "第二行 OCR 2027"])

        let delivered = expectation(description: "取字结果交付")
        var outcome: Result<[RecognizedLine], TextRecognition.Failure>?
        let session = makeSession(board: board) { result in
            outcome = result
            delivered.fulfill()
        }
        withExtendedLifetime(session) {
            canvas.requestSelectWholeScreen()
            canvas.requestExtractText()
            // 首次识别要编译模型，实测冷启动可达 27s
            wait(for: [delivered], timeout: 60)
        }

        guard case let .success(lines)? = outcome else {
            return XCTFail("应识别出文字，实际：\(String(describing: outcome))")
        }
        XCTAssertFalse(lines.isEmpty)
        guard case let .text(text)? = PasteboardReader.read(from: board) else {
            return XCTFail("剪贴板应是识别出的文本")
        }
        XCTAssertTrue(text.contains("ALPHA"), "识别文本缺已知标记：\(text)")
        XCTAssertTrue(text.contains("2027"), "第二行也应写入：\(text)")
    }

    /// 无文字与识别失败必须分开：无文字不能覆盖剪贴板里已有的内容
    func testExtractTextOnBlankSelectionReportsEmptyAndKeepsPasteboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        PasteboardWriter.writeText("原有内容", to: board)
        let before = board.changeCount
        try prepareCanvas(lines: [])

        let delivered = expectation(description: "空结果交付")
        var outcome: Result<[RecognizedLine], TextRecognition.Failure>?
        let session = makeSession(board: board) { result in
            outcome = result
            delivered.fulfill()
        }
        withExtendedLifetime(session) {
            canvas.requestSelectWholeScreen()
            canvas.requestExtractText()
            wait(for: [delivered], timeout: 60)
        }

        guard case .failure(.empty)? = outcome else {
            return XCTFail("空白图应返回 .empty，实际：\(String(describing: outcome))")
        }
        XCTAssertEqual(board.changeCount, before, "未识别到文字不得写剪贴板")
        guard case let .text(text)? = PasteboardReader.read(from: board) else {
            return XCTFail("剪贴板应仍是原有文本")
        }
        XCTAssertEqual(text, "原有内容")
    }

    /// 规则 10：在途识别被更新的剪贴板写入取代后不得交付
    func testStaleExtractTextDoesNotOverwriteNewerClipboardWrite() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try prepareCanvas(lines: ["ALPHA 这次识别应被丢弃"])
        CaptureSession.testingComposeDelay = 0.25

        var delivered = 0
        let generation = ExportGeneration()
        let session = makeSession(board: board, generation: generation) { _ in delivered += 1 }
        withExtendedLifetime(session) {
            canvas.requestSelectWholeScreen()
            canvas.requestExtractText()
            XCTAssertEqual(delivered, 0, "识别应仍在后台")

            // 模拟更新的复制 / 取色：推进同一代次并直接写剪贴板
            generation.claim()
            PasteboardWriter.writeText("更新的写入", to: board)
            // 轮询到识别真的结束（提示被自己撤掉）再断言：固定 sleep 在冷机上会空跑
            waitUntil("过时识别结束") { canvas.currentToastText == nil }
        }

        XCTAssertEqual(delivered, 0, "过时识别不能交付")
        guard case let .text(text)? = PasteboardReader.read(from: board) else {
            return XCTFail("剪贴板应仍是更新的写入")
        }
        XCTAssertEqual(text, "更新的写入")
    }

    /// 识别在途时用户自己复制了别的内容：结果回来也不得覆盖剪贴板
    func testExternalClipboardWriteDuringRecognitionIsNotOverwritten() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        PasteboardWriter.writeText("识别前的内容", to: board)
        try prepareCanvas(lines: ["ALPHA 外部写入应先赢"])
        CaptureSession.testingComposeDelay = 0.25

        var delivered = 0
        let session = makeSession(board: board) { _ in delivered += 1 }
        withExtendedLifetime(session) {
            canvas.requestSelectWholeScreen()
            canvas.requestExtractText()
            XCTAssertEqual(delivered, 0, "识别应仍在后台")

            // 用户手动复制了别的文本：外部写入，不推进导出代次
            PasteboardWriter.writeText("用户手动复制", to: board)
            waitUntil("过时识别结束") { canvas.currentToastText == nil }
        }

        XCTAssertEqual(delivered, 0, "剪贴板被外部改过后识别结果不得交付")
        guard case let .text(text)? = PasteboardReader.read(from: board) else {
            return XCTFail("剪贴板应仍是用户手动复制的内容")
        }
        XCTAssertEqual(text, "用户手动复制")
    }

    /// 冷启动可达 27s：进行中提示必须常驻到结果到达，不能 1.5s 就消失
    func testProgressToastPersistsUntilResultArrives() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try prepareCanvas(lines: ["ALPHA 常驻提示"])
        // 让识别在途超过默认提示时长（1.5s）
        CaptureSession.testingComposeDelay = 2.5

        let delivered = expectation(description: "取字结果交付")
        let session = makeSession(board: board) { _ in delivered.fulfill() }
        withExtendedLifetime(session) {
            canvas.requestSelectWholeScreen()
            canvas.requestExtractText()
            XCTAssertEqual(canvas.currentToastText, "正在识别文字…")

            RunLoop.main.run(until: Date().addingTimeInterval(1.8))
            XCTAssertEqual(
                canvas.currentToastText, "正在识别文字…",
                "识别仍在途，提示不能按默认时长消失"
            )

            wait(for: [delivered], timeout: 60)
        }
        XCTAssertNil(canvas.currentToastText, "结果到达后应撤掉进行中提示")
    }

    /// 按 token 认领：别人的 token 撤不掉我的提示，我的 token 才撤得掉
    func testDismissToastOnlyClearsItsOwnHint() throws {
        try prepareCanvas(lines: [])
        canvas.showToast("正在识别文字…", duration: nil, owner: 1)
        canvas.dismissToast(owner: 2)
        XCTAssertEqual(canvas.currentToastText, "正在识别文字…", "别人的 token 不得撤掉我的提示")
        canvas.dismissToast(owner: 1)
        XCTAssertNil(canvas.currentToastText)
    }

    /// 被外部更新的写入取代：结果不交付，进行中提示也不能永久残留
    func testSupersededProgressHintIsCleared() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try prepareCanvas(lines: ["ALPHA"])
        CaptureSession.testingComposeDelay = 0.25

        var delivered = 0
        let generation = ExportGeneration()
        let session = makeSession(board: board, generation: generation) { _ in delivered += 1 }
        withExtendedLifetime(session) {
            canvas.requestSelectWholeScreen()
            canvas.requestExtractText()
            XCTAssertEqual(canvas.currentToastText, "正在识别文字…")

            // 别的贴图 / 窗口 claim 了同一代次：这次识别作废
            generation.claim()
            waitUntil("被取代后进行中提示不得残留") { canvas.currentToastText == nil }
        }

        XCTAssertEqual(delivered, 0, "过时识别不能交付")
        XCTAssertNil(canvas.currentToastText, "被取代后不得留下进行中提示")
    }

    func testDismissFlashOnlyClearsItsOwnHint() throws {
        let pin = PinWindowController(
            image: try XCTUnwrap(Self.makeImage(width: 40, height: 30, lines: [])),
            frame: NSRect(x: 0, y: 0, width: 40, height: 30),
            originalText: nil
        )
        defer { pin.closePin() }
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        view.flash("正在识别文字…", duration: nil, owner: 1)
        view.dismissFlash(owner: 2)
        XCTAssertEqual(view.hudText, "正在识别文字…", "别人的 token 不得撤掉我的 HUD")
        view.dismissFlash(owner: 1)
        XCTAssertNil(view.hudText)
    }

    /// 残留 bug 本身在贴图侧：别的贴图 claim 代次后，本贴图必须自己撤掉 HUD。
    /// 只测 dismissFlash 的机制不够——那测不到 extractText 的过期分支有没有真的去撤。
    func testSupersededPinProgressHintIsCleared() throws {
        let pin = PinWindowController(
            image: try XCTUnwrap(Self.makeImage(width: 600, height: 300, lines: ["ALPHA 贴图取字"])),
            frame: NSRect(x: 0, y: 0, width: 300, height: 150),
            originalText: nil
        )
        defer { pin.closePin() }
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)

        view.extractText()
        XCTAssertEqual(view.hudText, "正在识别文字…")

        // 别的贴图 / 窗口 claim 了同一代次：这次识别作废
        ExportGeneration.shared.claim()
        waitUntil("被取代后贴图 HUD 不得残留") { view.hudText == nil }
    }

    /// 上一条走的是识别回调的过期分支（原图已缓存，withOriginalImage 同步回调）。
    /// 这一条让原图仍在后台解码：claim 发生在解码回调之前，覆盖 withOriginalImage 的过期分支。
    func testSupersededPinProgressHintIsClearedWhileOriginalStillDecoding() throws {
        let image = try XCTUnwrap(Self.makeImage(width: 600, height: 300, lines: ["ALPHA 解码在途"]))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-ocr-pin-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        PinImageBacking.testingDecodeDelay = 0.4

        // 传了 originalFileURL，backing 就不缓存原图，取字必须等后台解码
        let pin = PinWindowController(
            image: image,
            frame: NSRect(x: 0, y: 0, width: 300, height: 150),
            originalText: nil,
            originalFileURL: url
        )
        defer { pin.closePin() }
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)

        view.extractText()
        XCTAssertEqual(view.hudText, "正在识别文字…")

        ExportGeneration.shared.claim()
        waitUntil("解码回来时已过期，HUD 同样不得残留") { view.hudText == nil }
    }

    /// `[weak canvas]` 必须在最外层闭包上：写在嵌套闭包上时外层仍隐式强持有画布，
    /// 后台识别（冷启动实测 27s）期间会拖住整屏截图不释放。
    func testCanvasIsNotRetainedWhileRecognitionIsInFlight() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let screen = NSScreen.main ?? NSScreen.screens[0]
        captured = CapturedScreen(
            screen: screen,
            image: try XCTUnwrap(Self.makeImage(width: 1600, height: 1200, lines: ["ALPHA 生命周期"])),
            scale: 2
        )
        // 合成延迟制造「识别在途」的窗口
        CaptureSession.testingComposeDelay = 0.8

        let delivered = expectation(description: "识别完成")
        weak var weakCanvas: SelectionCanvasView?
        var session: CaptureSession?
        autoreleasepool {
            // 故意不挂到 window 上：contentView 会强持有画布，就测不出释放了
            let temporary = SelectionCanvasView(captured: captured, mode: .edit)
            temporary.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            canvas = temporary
            weakCanvas = temporary
            session = makeSession(board: board) { _ in delivered.fulfill() }
            temporary.requestSelectWholeScreen()
            temporary.requestExtractText()
            XCTAssertEqual(temporary.currentToastText, "正在识别文字…")
        }
        canvas = nil

        XCTAssertNil(weakCanvas, "后台识别期间不得强持有画布")

        // 必须等识别真的结束：否则回调会在 board 释放后写剪贴板
        withExtendedLifetime(session) {
            wait(for: [delivered], timeout: 60)
        }
    }

    // MARK: - Helpers

    /// 轮询等条件成立。冷启动可达 27s，固定 sleep 会在冷机上误判成「提示没撤」。
    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 60,
        condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(condition(), description)
    }

    private func prepareCanvas(lines: [String]) throws {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        captured = CapturedScreen(
            screen: screen,
            image: try XCTUnwrap(Self.makeImage(width: 1600, height: 1200, lines: lines)),
            scale: 2
        )
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
    }

    private func makeSession(
        board: NSPasteboard,
        generation: ExportGeneration = ExportGeneration(),
        onResult: @escaping (Result<[RecognizedLine], TextRecognition.Failure>) -> Void
    ) -> CaptureSession {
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
                onTextRecognized: { result in
                    // 与 CaptureController 的真实回调一致
                    TextExtraction.deliver(result, to: board)
                    onResult(result)
                },
                onClosed: {}
            ),
            exportGeneration: generation,
            pasteboardChangeCount: { board.changeCount }
        )
        canvas.session = session
        return session
    }

    private static func makeImage(width: Int, height: Int, lines: [String]) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = BitmapContext.make(width: width, height: height, colorSpace: colorSpace)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard !lines.isEmpty else { return context.makeImage() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let fontSize: CGFloat = 48
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.black,
        ]
        for (index, line) in lines.enumerated() {
            let top = 80 + CGFloat(index) * (fontSize + 40)
            (line as NSString).draw(
                at: CGPoint(x: 60, y: CGFloat(height) - top - fontSize),
                withAttributes: attributes
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}