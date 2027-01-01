import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 破坏性删除必须先确认：贴图「删除贴图」、历史「删除」。
/// 这两组用例在两种回归下都会失败：没问就删、问了但取消仍然删。
@MainActor
final class DestructiveActionConfirmationTests: XCTestCase {
    private var pins: [PinWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    override func tearDown() {
        for pin in pins { pin.closePin() }
        pins.removeAll()
        super.tearDown()
    }

    // MARK: - 贴图菜单公布的键位必须与 keyDown 一致

    func testPinMenuPublishesOnlyKeysThatKeyDownHandles() throws {
        let pin = makePin()
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        let items = view.makeContextMenu().items
        let hide = try XCTUnwrap(items.first { $0.title.hasPrefix("隐藏贴图") })
        let delete = try XCTUnwrap(items.first { $0.title == "删除贴图" })

        XCTAssertEqual(hide.keyEquivalent, "", "隐藏不得公布 ⌘H：与系统「隐藏应用」冲突，keyDown 也不处理 h")
        XCTAssertFalse(items.contains { $0.keyEquivalent.lowercased() == "h" }, "菜单里不能出现 h 键位")
        XCTAssertEqual(delete.keyEquivalent, "w", "删除公布 ⌘W，与 keyDown 的 ⌘W 分支一致")
        XCTAssertEqual(delete.keyEquivalentModifierMask, [.command])
        XCTAssertFalse(
            items.contains { $0.keyEquivalent == "\u{8}" },
            "旧写法公布的 ⌘⌫ 没有对应分支，不能再出现在菜单里"
        )
        XCTAssertTrue(delete.toolTip?.contains("Delete") == true, "裸 Delete 由 keyDown 处理，tooltip 必须写出来")
        XCTAssertTrue(hide.toolTip?.contains("Esc") == true, "Esc 由 keyDown 处理并触发隐藏，tooltip 必须写出来")
    }

    /// keyDown 真的按菜单公布的键位走：⌘W 与裸 Delete 都要先确认，⌘H 不做任何事
    func testPinKeyDownDeletePathsAskConfirmationAndCommandHDoesNothing() throws {
        let pin = makePin()
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        var confirmCount = 0
        var hideCount = 0
        var closeCount = 0
        pin.confirmDelete = { confirmCount += 1; return false }
        pin.onCloseRequested = { _ in closeCount += 1 }
        view.onHide = { hideCount += 1 }

        view.keyDown(with: try keyEvent(keyCode: 51, characters: "\u{8}"))
        view.keyDown(with: try keyEvent(keyCode: 13, characters: "w", modifiers: [.command]))
        view.keyDown(with: try keyEvent(keyCode: 4, characters: "h", modifiers: [.command]))

        XCTAssertEqual(confirmCount, 2, "裸 Delete 与 ⌘W 两条删除路径都必须先确认")
        XCTAssertEqual(closeCount, 0, "取消后贴图不得被关闭")
        XCTAssertEqual(hideCount, 0, "⌘H 不再是贴图的隐藏键位")
    }

    // MARK: - 贴图删除确认

    func testCancellingPinDeleteKeepsPinAndManifestRecord() throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-confirm-pin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = PinStore(rootURL: root)
        let board = PinBoard(store: store)
        defer {
            board.closeAll()
            try? FileManager.default.removeItem(at: root)
        }
        let pin = try XCTUnwrap(board.present(
            image: Self.makeImage(width: 40, height: 30),
            at: nil,
            screen: screen,
            scale: 2,
            preferredSize: CGSize(width: 40, height: 30)
        ))
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        var confirmCount = 0
        pin.confirmDelete = { confirmCount += 1; return false }

        view.deletePin()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        XCTAssertEqual(confirmCount, 1, "删除贴图前必须先确认")
        XCTAssertEqual(board.count, 1, "取消后贴图必须仍在贴图板里")
        XCTAssertEqual(store.loadRecords().count, 1, "取消后清单记录不得被移除")
    }

    func testConfirmedPinDeleteRemovesPin() throws {
        let pin = makePin()
        let view = try XCTUnwrap(pin.window?.contentView as? PinContentView)
        var closeCount = 0
        pin.confirmDelete = { true }
        pin.onCloseRequested = { _ in closeCount += 1 }

        view.deletePin()

        XCTAssertEqual(closeCount, 1, "确认后删除才真正执行")
    }

    // MARK: - 历史删除确认

    func testCancellingHistoryDeleteKeepsFileOnDisk() throws {
        let context = try makeHistoryController()
        defer { context.tearDown() }

        context.controller.select(index: 0)
        var confirmCount = 0
        context.controller.confirmDelete = { confirmCount += 1; return false }

        context.controller.deleteSelected()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        XCTAssertEqual(confirmCount, 1, "删除历史记录前必须先确认")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: context.entry.url.path),
            "取消后历史原图不得被删除"
        )
        XCTAssertEqual(context.store.entries().count, 1)
    }

    func testConfirmedHistoryDeleteRemovesFile() throws {
        let context = try makeHistoryController()
        defer { context.tearDown() }

        context.controller.select(index: 0)
        context.controller.confirmDelete = { true }

        context.controller.deleteSelected()
        waitUntil(3) { !FileManager.default.fileExists(atPath: context.entry.url.path) }

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: context.entry.url.path),
            "确认后历史原图应被删除"
        )
    }

    // MARK: - 倒计时提示写出真实快捷键

    func testRecordingCountdownHintNamesConfiguredRecordShortcut() throws {
        let suite = "com.mypaste.tests.destructive-confirm"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.recordDelaySeconds = 5
        let custom = Shortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey))
        settings.recordShortcut = custom

        let controller = RecordingController(
            settings: settings,
            recorder: StubRecorder(),
            notify: { _, _, _ in }
        )
        defer {
            controller.stop()
            closeCountdownPanels()
        }

        controller.toggle()
        waitUntil(3) { self.visibleCountdownPanels().count == 1 }
        let view = try XCTUnwrap(visibleCountdownPanels().first?.contentView?.descendants(of: CountdownView.self).first)

        XCTAssertEqual(view.cancelHint, CountdownOverlay.recordingCancelHint(shortcut: custom))
        XCTAssertTrue(view.cancelHint.contains(custom.displayString), "提示必须写当前设置的录屏快捷键")
        XCTAssertTrue(view.cancelHint.contains("Esc"))
        XCTAssertTrue(view.cancelHint.contains("点击"))
    }

    /// 截图倒计时没有「再按快捷键取消」这条路径，提示保持原样
    func testCaptureCountdownHintStaysDefault() {
        XCTAssertEqual(CountdownView(frame: .zero).cancelHint, "Esc 或点击取消")
    }

    // MARK: - 辅助

    private func makePin() -> PinWindowController {
        let pin = PinWindowController(
            image: Self.makeImage(width: 80, height: 40),
            frame: CGRect(x: 60, y: 60, width: 80, height: 40),
            originalText: nil
        )
        pins.append(pin)
        return pin
    }

    private struct HistoryContext {
        let controller: HistoryWindowController
        let store: HistoryStore
        let entry: HistoryEntry
        let roots: [URL]

        @MainActor
        func tearDown() {
            if let window = NSApp.windows.first(where: { $0.delegate === controller }) {
                window.close()
            }
            for root in roots { try? FileManager.default.removeItem(at: root) }
        }
    }

    private func makeHistoryController() throws -> HistoryContext {
        let historyRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-confirm-history-\(UUID().uuidString)", isDirectory: true)
        let pinRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-confirm-history-pins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pinRoot, withIntermediateDirectories: true)
        let store = HistoryStore(rootURL: historyRoot)
        let entry = try store.recordSync(Self.makeImage(width: 60, height: 40), limit: 10)
        let controller = HistoryWindowController(
            store: store,
            pinBoard: PinBoard(store: PinStore(rootURL: pinRoot))
        )
        controller.showWindow()
        waitUntil(3) { controller.testingEntryCount == 1 }
        return HistoryContext(
            controller: controller,
            store: store,
            entry: entry,
            roots: [historyRoot, pinRoot]
        )
    }

    private func keyEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    private func visibleCountdownPanels() -> [NSPanel] {
        NSApp.windows.compactMap { window -> NSPanel? in
            guard let panel = window as? NSPanel, panel.isVisible, panel.contentView?.descendants(of: CountdownView.self).first != nil else { return nil }
            return panel
        }
    }

    private func closeCountdownPanels() {
        for window in NSApp.windows {
            guard let panel = window as? NSPanel, let view = panel.contentView?.descendants(of: CountdownView.self).first else { continue }
            view.onCancel?()
            panel.orderOut(nil)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "等待超时")
    }

    private static func makeImage(width: Int, height: Int) -> CGImage {
        let context = BitmapContext.make(
            width: width,
            height: height,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}

@MainActor
private final class StubRecorder: ScreenRecording {
    var onFinished: (@MainActor (Result<URL, Error>) -> Void)?
    private(set) var startCount = 0

    func start(
        on screen: NSScreen,
        sourceRect: CGRect?,
        to url: URL,
        resolution: RecordingResolution,
        includeMenuBar: Bool
    ) async throws {
        startCount += 1
    }

    func stop() {}
}
