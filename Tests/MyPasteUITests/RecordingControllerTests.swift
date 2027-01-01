import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

private enum TestRecordingError: Error { case boom }

/// 录屏替身：记录调用，可挂起启动、可在启动途中回调失败。
@MainActor
private final class FakeRecorder: ScreenRecording {
    private(set) var isRecording = false
    var onFinished: (@MainActor (Result<URL, Error>) -> Void)?

    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var lastURL: URL?
    private(set) var lastResolution: RecordingResolution?
    private(set) var lastIncludeMenuBar: Bool?
    private(set) var lastSourceRect: CGRect?
    private(set) var lastScreen: NSScreen?
    var startError: Error?
    var suspendsStart = false
    var failsDuringStart = false
    /// 模拟真实 ScreenRecorder 的 guard isRecording：还没开录时 stop 不生效
    var ignoresStopUntilStarted = false
    /// 模拟 stopCapture 异步完成后才回调 didFinishRecording 的定稿耗时；nil 表示 stop 后永不回调
    var finishDelayOnStop: TimeInterval? = nil
    var neverFinishesStop = false
    private var resumeRequested = false

    func start(on screen: NSScreen, sourceRect: CGRect?, to url: URL, resolution: RecordingResolution, includeMenuBar: Bool) async throws {
        startCount += 1
        lastURL = url
        lastResolution = resolution
        lastIncludeMenuBar = includeMenuBar
        lastSourceRect = sourceRect
        lastScreen = screen
        while suspendsStart, !resumeRequested {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if failsDuringStart {
            onFinished?(.failure(TestRecordingError.boom))
            return
        }
        if let startError { throw startError }
        isRecording = true
    }

    func stop() {
        stopCount += 1
        if ignoresStopUntilStarted, !isRecording { return }
        if neverFinishesStop { return }
        if let finishDelayOnStop {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(finishDelayOnStop * 1_000_000_000))
                guard let self else { return }
                self.isRecording = false
                self.onFinished?(.success(URL(fileURLWithPath: "/tmp/MyPaste-fake.mp4")))
            }
            return
        }
        isRecording = false
        onFinished?(.success(URL(fileURLWithPath: "/tmp/MyPaste-fake.mp4")))
    }

    func resumeStart() { resumeRequested = true }
}

/// 录屏流程回归：倒计时 → 启动 → 录制 → 结束，以及连按、取消、启动失败时不会卡在录制中。
@MainActor
final class RecordingControllerTests: XCTestCase {
    private let suite = "com.mypaste.tests.recording-controller"
    private var defaults: UserDefaults!
    private var settings: AppSettings!
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        settings = AppSettings(defaults: defaults)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteRecording-\(UUID().uuidString)", isDirectory: true)
        settings.saveDirectory = directory
        settings.recordSaveDirectory = directory
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        defaults = nil
        settings = nil
        directory = nil
        try await super.tearDown()
    }

    func testCountdownRunsBeforeRecordingAndWritesIntoSaveDirectory() throws {
        settings.recordDelaySeconds = 3
        settings.recordingResolution = .p1080
        let recorder = FakeRecorder()
        var countdownSeconds: Int?
        var phases: [RecordingController.Phase] = []
        let controller = makeController(recorder: recorder, countdown: { seconds, _ in
            countdownSeconds = seconds
            return true
        }, phases: { phases.append($0) })

        controller.toggle()
        waitUntil("进入录制") { controller.phase == .recording }

        XCTAssertEqual(countdownSeconds, 3, "倒计时秒数取自设置")
        XCTAssertEqual(recorder.startCount, 1)
        XCTAssertEqual(recorder.lastResolution, .p1080)
        let url = try XCTUnwrap(recorder.lastURL)
        XCTAssertEqual(url.deletingLastPathComponent(), directory)
        XCTAssertEqual(url.pathExtension, "mp4")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path), "保存目录应被创建")
        XCTAssertEqual(phases, [.countingDown, .starting, .recording])
    }

    func testCancelledCountdownDoesNotStartRecording() {
        settings.recordDelaySeconds = 5
        let recorder = FakeRecorder()
        var phases: [RecordingController.Phase] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in false }, phases: { phases.append($0) })

        controller.toggle()
        waitUntil("倒计时取消后回到空闲") { controller.phase == .idle }

        XCTAssertEqual(recorder.startCount, 0)
        XCTAssertEqual(phases, [.countingDown, .idle])
    }

    func testSecondToggleDuringCountdownCancelsWithoutStarting() {
        settings.recordDelaySeconds = 5
        let recorder = FakeRecorder()
        var countdownStarted = false
        var countdownFinished = false
        let controller = makeController(recorder: recorder, countdown: { _, _ in
            countdownStarted = true
            // 真实倒计时在任务取消后立刻返回 false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            countdownFinished = true
            return false
        })

        controller.toggle()
        waitUntil("倒计时开始") { countdownStarted }
        controller.toggle()
        waitUntil("倒计时任务结束") { countdownFinished }

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0)
    }

    func testStopDuringCountdownCancelsWithoutStarting() {
        settings.recordDelaySeconds = 5
        let recorder = FakeRecorder()
        var countdownStarted = false
        var countdownFinished = false
        let controller = makeController(recorder: recorder, countdown: { _, _ in
            countdownStarted = true
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            countdownFinished = true
            return false
        })

        controller.toggle()
        waitUntil("倒计时开始") { countdownStarted }
        controller.stop()
        waitUntil("倒计时任务结束") { countdownFinished }

        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0)
    }

    func testToggleWhileRecordingStopsAndReturnsToIdle() {
        let recorder = FakeRecorder()
        var countdownCount = 0
        var phases: [RecordingController.Phase] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in
            countdownCount += 1
            return true
        }, phases: { phases.append($0) })

        controller.toggle()
        waitUntil("进入录制") { controller.phase == .recording }
        controller.toggle()

        XCTAssertEqual(countdownCount, 0, "倒计时设为立即时不应弹倒计时")
        XCTAssertEqual(recorder.stopCount, 1)
        XCTAssertEqual(controller.phase, .idle, "录制器回调结束后应回到空闲")
        XCTAssertEqual(phases, [.starting, .recording, .idle])
    }

    func testSecondToggleWhileStartingDoesNotStartTwice() {
        let recorder = FakeRecorder()
        recorder.suspendsStart = true
        let controller = makeController(recorder: recorder, countdown: { _, _ in true })

        controller.toggle()
        waitUntil("启动调用") { recorder.startCount == 1 }
        controller.toggle()
        recorder.resumeStart()
        waitUntil("进入录制") { controller.phase == .recording }

        XCTAssertEqual(recorder.startCount, 1)
        XCTAssertEqual(recorder.stopCount, 0)
    }

    func testStartFailureReturnsToIdle() {
        let recorder = FakeRecorder()
        recorder.startError = ScreenCaptureError.permissionDenied
        var phases: [RecordingController.Phase] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in true }, phases: { phases.append($0) })

        controller.toggle()
        waitUntil("启动失败后回到空闲") { controller.phase == .idle }

        XCTAssertEqual(phases, [.starting, .idle])
        XCTAssertEqual(recorder.stopCount, 0)
    }

    func testFailureDuringStartDoesNotLeaveControllerRecording() {
        let recorder = FakeRecorder()
        recorder.failsDuringStart = true
        var phases: [RecordingController.Phase] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in true }, phases: { phases.append($0) })

        controller.toggle()
        waitUntil("启动调用") { recorder.startCount == 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        XCTAssertEqual(phases, [.starting, .idle], "启动途中已失败时不能再标成录制中")
        XCTAssertFalse(recorder.isRecording)
    }

    func testCountdownOverlayReturnsFalseWhenTaskIsCancelled() async {
        let task = Task { @MainActor in await CountdownOverlay.run(seconds: 5) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let shouldContinue = await task.value
        XCTAssertFalse(shouldContinue, "取消后倒计时必须报告不继续，否则会立刻开始录屏")
    }

    func testRecordingIndicatorTitleShowsRedDotAndElapsed() throws {
        let title = RecordingIndicator.attributedTitle(elapsedSeconds: 65)
        XCTAssertTrue(title.string.contains("01:05"))
        let dot = (title.string as NSString).range(of: "●")
        XCTAssertNotEqual(dot.location, NSNotFound)
        let color = try XCTUnwrap(title.attribute(.foregroundColor, at: dot.location, effectiveRange: nil) as? NSColor)
        XCTAssertEqual(color, NSColor.systemRed)
    }

    func testSidebarOrderAndTitlesPlaceRecordingBelowCapture() throws {
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 0))
        let navStack = try XCTUnwrap(
            root.descendants(of: NSStackView.self).first { stack in
                stack.arrangedSubviews.contains { String(describing: type(of: $0)) == "SettingsNavItem" }
            }
        )
        let titles: [String] = navStack.arrangedSubviews.compactMap { item in
            item.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
        }
        XCTAssertEqual(titles, ["快捷键", "截图", "录屏", "系统", "使用说明"])
        XCTAssertEqual(PreferencesPage.allCases.map(\.title), titles, "分页枚举顺序应与侧边栏顺序一致")
        XCTAssertEqual(PreferencesPage.hotkeys.rawValue, 0)
        XCTAssertEqual(PreferencesPage.capture.rawValue, 1)
        XCTAssertEqual(PreferencesPage.recording.rawValue, 2)
        XCTAssertEqual(PreferencesPage.system.rawValue, 3)
        XCTAssertEqual(PreferencesPage.usage.rawValue, 4)
    }

    func testRecordingPageWritesResolutionDelayAndHotkey() throws {
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 2))
        let page = try XCTUnwrap(root.descendants(of: NSScrollView.self).first { !$0.isHidden })
        let popups = page.descendants(of: NSPopUpButton.self)
        let resolutionPopup = try XCTUnwrap(
            popups.first { $0.itemArray.contains { ($0.representedObject as? String) == RecordingResolution.p720.rawValue } }
        )
        let delayPopup = try XCTUnwrap(popups.first { $0.itemArray.contains { $0.tag == 10 } })
        XCTAssertEqual(resolutionPopup.selectedItem?.representedObject as? String, RecordingResolution.native.rawValue)
        XCTAssertEqual(delayPopup.selectedTag(), 0)

        resolutionPopup.selectItem(at: 3)
        XCTAssertTrue(resolutionPopup.sendAction(resolutionPopup.action, to: resolutionPopup.target))
        delayPopup.selectItem(at: 3)
        XCTAssertTrue(delayPopup.sendAction(delayPopup.action, to: delayPopup.target))

        XCTAssertEqual(settings.recordingResolution, .p720)
        XCTAssertEqual(settings.recordDelaySeconds, 10)

        let custom = Shortcut(keyCode: 40, modifiers: UInt32(cmdKey))
        controller.recordRecorder?.onRecord?(custom)
        XCTAssertEqual(settings.recordShortcut, custom)
        XCTAssertEqual(controller.recordRecorder?.title, custom.displayString)

        XCTAssertEqual(Shortcut.fullRecord.displayString, "⌥F2")
        XCTAssertEqual(controller.fullRecordRecorder?.title, Shortcut.fullRecord.displayString)

        controller.fullRecordRecorder?.onRecord?(custom)
        XCTAssertEqual(settings.fullRecordShortcut, .fullRecord, "与框选录屏撞键时不得写入")

        let customFull = Shortcut(keyCode: 42, modifiers: UInt32(cmdKey))
        controller.fullRecordRecorder?.onRecord?(customFull)
        XCTAssertEqual(settings.fullRecordShortcut, customFull)
        XCTAssertEqual(controller.fullRecordRecorder?.title, customFull.displayString)
        XCTAssertEqual(settings.recordShortcut, custom, "设置全屏快捷键不影响框选快捷键")

        controller.fullRecordRecorder?.onRecord?(settings.captureShortcut)
        XCTAssertEqual(settings.fullRecordShortcut, customFull, "全屏录屏也不得与截图快捷键撞车")

        let usageRoot = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 4))
        let grids = usageRoot.descendants(of: UsageGridView.self)
        let globalGrid = try XCTUnwrap(grids.first { $0.pairs.first?.labelText == "区域截图" })
        let fullPair = try XCTUnwrap(globalGrid.pairs.first { $0.labelText == "全屏 / 停止录屏" })
        XCTAssertEqual(fullPair.keyText, customFull.displayString, "使用说明键帽应与全屏录屏设置同步")
    }

    func testRecordingPassesIncludeMenuBarSettingToRecorder() async {
        let recorder = FakeRecorder()
        let controller = makeController(recorder: recorder, countdown: { _, _ in true })
        defer { controller.stop() }

        controller.toggle()
        await waitAsyncUntil("默认不含菜单栏时进入录制") { controller.phase == .recording }
        XCTAssertEqual(recorder.lastIncludeMenuBar, false)

        controller.stop()
        await waitAsyncUntil("停止后回到空闲") { controller.phase == .idle }
        settings.recordIncludeMenuBar = true
        controller.toggle()
        await waitAsyncUntil("开启含菜单栏后再次进入录制") { controller.phase == .recording }
        XCTAssertEqual(recorder.lastIncludeMenuBar, true, "控制器应把「录制系统菜单栏」设置传给录制器")
    }

    func testRecordingPageMenuBarSwitchTogglesSetting() throws {
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 2))
        let switchView = try XCTUnwrap(
            root.descendants(of: NSView.self).first { $0.accessibilityLabel() == "录制系统菜单栏" },
            "录屏页应有「录制系统菜单栏」开关"
        )
        XCTAssertFalse(settings.recordIncludeMenuBar, "开关默认关闭")

        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: switchView.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))
        switchView.mouseDown(with: click)
        XCTAssertTrue(settings.recordIncludeMenuBar, "点击开关一次后应开启菜单栏录制")
        XCTAssertTrue(AppSettings(defaults: defaults).recordIncludeMenuBar, "开启状态应持久化")

        switchView.mouseDown(with: click)
        XCTAssertFalse(settings.recordIncludeMenuBar, "再点一次应恢复关闭")
        XCTAssertFalse(AppSettings(defaults: defaults).recordIncludeMenuBar)
    }

    func testRecordingUsesRecordSaveDirectoryInsteadOfScreenshotFolder() async throws {
        let recorder = FakeRecorder()
        let screenshotDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteShotDir-\(UUID().uuidString)", isDirectory: true)
        let recordDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteRecDir-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: screenshotDir)
            try? FileManager.default.removeItem(at: recordDir)
        }
        settings.saveDirectory = screenshotDir
        settings.recordSaveDirectory = recordDir
        let controller = makeController(recorder: recorder, countdown: { _, _ in true })
        defer { controller.stop() }

        controller.toggle()
        await waitAsyncUntil("进入录制") { controller.phase == .recording }
        let url = try XCTUnwrap(recorder.lastURL)
        XCTAssertEqual(
            url.deletingLastPathComponent().standardizedFileURL.path,
            recordDir.standardizedFileURL.path,
            "录屏应写进录屏自己的保存位置，而不是截图保存位置"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: screenshotDir.path), "不应拿截图保存目录建录屏文件")
    }

    func testRecordingWithFileAsSaveDirectoryFailsCleanly() async throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteNotDir-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }
        settings.recordSaveDirectory = blocker

        let recorder = FakeRecorder()
        var phases: [RecordingController.Phase] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in true }, phases: { phases.append($0) })
        defer { controller.stop() }

        controller.toggle()
        await waitAsyncUntil("建目录失败后回到空闲") { phases.contains(.starting) && controller.phase == .idle }
        XCTAssertEqual(recorder.startCount, 0, "保存目录不可写时不应启动录制流")
    }

    func testRecordingPageSaveLocationRowDefaultsAndReset() throws {
        let defaultPath = AppSettings.defaultRecordSaveDirectory.path
        let customURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteCustomRec-\(UUID().uuidString)", isDirectory: true)
        settings.recordSaveDirectory = customURL
        let customPath = settings.recordSaveDirectory.path

        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 2))
        let buttons = root.descendants(of: NSButton.self)
        let resetButton = try XCTUnwrap(buttons.first { $0.title == "恢复默认" }, "录屏页应有「恢复默认」按钮")
        let chooseButton = try XCTUnwrap(buttons.first { $0.title == "选择…" }, "录屏页应有「选择…」按钮")
        XCTAssertTrue(chooseButton.isEnabled)
        XCTAssertTrue(resetButton.isEnabled)
        let label = try XCTUnwrap(
            root.descendants(of: NSTextField.self).first { $0.stringValue == customPath },
            "保存位置行应显示当前自定义目录"
        )

        resetButton.performClick(nil)

        let defaultDisplay = displayPathForTest(URL(fileURLWithPath: defaultPath, isDirectory: true))
        XCTAssertEqual(settings.recordSaveDirectory.path, defaultPath)
        XCTAssertEqual(AppSettings(defaults: defaults).recordSaveDirectory.path, defaultPath, "恢复默认应持久化")
        XCTAssertEqual(label.stringValue, defaultDisplay, "恢复默认后路径文字应立即刷新")

        resetButton.performClick(nil)
        XCTAssertEqual(settings.recordSaveDirectory.path, defaultPath, "已是默认目录时再点恢复默认保持默认")
        XCTAssertEqual(label.stringValue, defaultDisplay)
    }

    func testRecordingPageSaveLocationStartsAtDefault() throws {
        settings.resetRecordSaveDirectory()
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 2))
        let defaultDisplay = displayPathForTest(AppSettings.defaultRecordSaveDirectory)
        XCTAssertNotNil(root.descendants(of: NSTextField.self).first { $0.stringValue == defaultDisplay })
    }

    private func displayPathForTest(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    func testStaleCountdownCompletionDoesNotClearNewCountdownOrStartRecording() {
        settings.recordDelaySeconds = 3
        let recorder = FakeRecorder()
        var callCount = 0
        var allowFirstToReturn = false
        let controller = makeController(recorder: recorder, countdown: { _, _ in
            callCount += 1
            if callCount == 1 {
                // 第一次倒计时被取消后旧 continuation 晚到（模拟取消唤醒排在下一次按键之后）
                while !allowFirstToReturn {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
                return false
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return false
        })
        defer {
            allowFirstToReturn = true
            controller.stop()
        }

        controller.toggle() // A 开始倒计时
        waitUntil("A 倒计时开始") { callCount == 1 }
        controller.toggle() // 取消 A
        controller.toggle() // B 开始倒计时
        waitUntil("B 倒计时开始") { callCount == 2 && controller.phase == .countingDown }

        allowFirstToReturn = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        XCTAssertEqual(controller.phase, .countingDown, "A 的迟到收尾不得把 B 的倒计时状态清掉")
        controller.toggle() // 用户按下快捷键取消 B
        waitUntil("B 取消后回到空闲") { controller.phase == .idle }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(callCount, 2, "取消 B 的那次快捷键不应被吞成第三次启动")
        XCTAssertEqual(recorder.startCount, 0)
    }

    func testRapidHotkeyTasksThenCancelLeaveNoOrphanCountdownAndStartNothing() async {
        settings.recordDelaySeconds = 3
        let recorder = FakeRecorder()
        let controller = makeController(
            recorder: recorder,
            countdown: { seconds, screen in await CountdownOverlay.run(seconds: seconds, screen: screen) }
        )
        defer { closeAllCountdownOverlays() }

        // 与 AppDelegate 录屏热键一致的每次按键新建 MainActor Task；用 await 让出 MainActor 让其执行
        Task { @MainActor in controller.toggle() }
        await waitAsyncUntil("第一次倒计时面板出现", timeout: 2) { self.visibleCountdownPanels().count == 1 }
        Task { @MainActor in controller.toggle() }
        Task { @MainActor in controller.toggle() }
        try? await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(controller.phase, .countingDown, "开始后再快速按两次，应处于新的一次倒计时中")
        XCTAssertEqual(visibleCountdownPanels().count, 1, "屏幕上只应剩一个可见倒计时面板，不允许孤儿面板")

        Task { @MainActor in controller.toggle() } // 用户看到倒计时仍在，再按一次想取消
        await waitAsyncUntil("取消后回到空闲且面板关闭", timeout: 2) {
            controller.phase == .idle && self.visibleCountdownPanels().isEmpty
        }
        try? await Task.sleep(nanoseconds: 3_200_000_000)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0, "取消倒计时后不得自动开录")
        XCTAssertTrue(visibleCountdownPanels().isEmpty)
    }

    func testClickCancelResetsPhasePromptlyAndNextToggleRestartsCountdown() async throws {
        settings.recordDelaySeconds = 10
        let recorder = FakeRecorder()
        let controller = makeController(
            recorder: recorder,
            countdown: { seconds, screen in await CountdownOverlay.run(seconds: seconds, screen: screen) }
        )
        defer { controller.stop(); closeAllCountdownOverlays() }

        controller.toggle()
        await waitAsyncUntil("倒计时面板出现", timeout: 2) { self.visibleCountdownPanels().count == 1 }
        let panel = try XCTUnwrap(visibleCountdownPanels().first)
        let view = try XCTUnwrap(panel.contentView as? CountdownView)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        ))

        let clickAt = Date()
        view.mouseDown(with: event)
        while controller.phase != .idle, Date().timeIntervalSince(clickAt) < 0.5 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let elapsed = Date().timeIntervalSince(clickAt)
        XCTAssertEqual(controller.phase, .idle, "点击取消后控制器应立即退出倒计时，不能停留到下一秒")
        XCTAssertLessThan(elapsed, 0.3, "点击取消后 \(String(format: "%.2f", elapsed))s 仍未回到 idle")

        controller.toggle() // 取消后紧接着的下一次快捷键应当开启新倒计时
        XCTAssertEqual(controller.phase, .countingDown)
        XCTAssertEqual(recorder.startCount, 0)

        controller.stop()
        await drainCountdownOverlays()
    }

    func testCountdownRegistersAndReleasesGlobalEscapeHotkey() async throws {
        // 开始前先确认系统当前没有别人占用全局 Esc
        try requireEscapeHotkeyAvailable()

        let task = Task { @MainActor in await CountdownOverlay.run(seconds: 5) }
        defer { task.cancel() }

        await waitAsyncUntil("倒计时注册全局 Esc 热键", timeout: 2) { isEscapeHotkeyHeldBySomeoneElse() }
        XCTAssertTrue(isEscapeHotkeyHeldBySomeoneElse(), "倒计时期间 Esc 应注册为全局热键，切到其他应用也能取消")

        task.cancel()
        let shouldContinue = await task.value
        XCTAssertFalse(shouldContinue)

        let deadline = Date().addingTimeInterval(1)
        while isEscapeHotkeyHeldBySomeoneElse(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(isEscapeHotkeyHeldBySomeoneElse(), "倒计时结束后必须释放全局 Esc 热键，否则后续 Esc 会被 MyPaste 吞掉")
        try requireEscapeHotkeyAvailable()
    }

    func testStopDuringStartingStopsAfterStartLandsAndReturnsToIdle() async {
        let recorder = FakeRecorder()
        recorder.suspendsStart = true
        recorder.ignoresStopUntilStarted = true
        let controller = makeController(recorder: recorder, countdown: { _, _ in true })

        controller.toggle()
        await waitAsyncUntil("启动调用已发出") { recorder.startCount == 1 && controller.phase == .starting }
        controller.stop() // 启动途中按退出或停止
        recorder.resumeStart()

        await waitAsyncUntil("启动落地后被停止并回到空闲", timeout: 1.5) {
            controller.phase == .idle && !recorder.isRecording
        }
        await Task.yield()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(recorder.stopCount, 1)
    }

    func testStopForTerminationWaitsForAsyncFinalize() async {
        let recorder = FakeRecorder()
        recorder.finishDelayOnStop = 0.25
        let controller = makeController(recorder: recorder, countdown: { _, _ in true })

        controller.toggle()
        await waitAsyncUntil("进入录制") { controller.phase == .recording }

        let startedAt = Date()
        let stopped = await controller.stopForTermination(timeout: 2)
        XCTAssertTrue(stopped, "文件正常定稿时退出等待应返回成功")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(startedAt), 0.2, "不能在文件尚未写完回调前提前报告可以退出")
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertFalse(recorder.isRecording)
    }

    func testStopForTerminationReturnsFalseWhenFinalizeStallsAndCancelsCountdown() async {
        let stalledRecorder = FakeRecorder()
        stalledRecorder.neverFinishesStop = true
        let stalledController = makeController(recorder: stalledRecorder, countdown: { _, _ in true })

        stalledController.toggle()
        await waitAsyncUntil("进入录制") { stalledController.phase == .recording }
        let stopped = await stalledController.stopForTermination(timeout: 0.25)
        XCTAssertFalse(stopped, "定稿一直不回调时应超时报告未完成，由界面提示用户选择")
        XCTAssertEqual(stalledController.phase, .recording)

        settings.recordDelaySeconds = 10
        let countdownRecorder = FakeRecorder()
        let countingController = makeController(
            recorder: countdownRecorder,
            countdown: { seconds, screen in await CountdownOverlay.run(seconds: seconds, screen: screen) }
        )
        defer { closeAllCountdownOverlays() }
        countingController.toggle()
        await waitAsyncUntil("倒计时开始") { countingController.phase == .countingDown }
        let countdownStopped = await countingController.stopForTermination(timeout: 1)
        XCTAssertTrue(countdownStopped)
        XCTAssertEqual(countingController.phase, .idle)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(countdownRecorder.startCount, 0)
        await drainCountdownOverlays()
    }

    // MARK: - 辅助

    private func drainCountdownOverlays() async {
        closeAllCountdownOverlays()
        try? await Task.sleep(nanoseconds: 200_000_000)
        closeAllCountdownOverlays()
    }

    private func waitAsyncUntil(_ description: String, timeout: TimeInterval = 2, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "等待超时：\(description)")
    }

    private func visibleCountdownPanels() -> [NSPanel] {
        NSApp.windows.compactMap { window -> NSPanel? in
            guard let panel = window as? NSPanel, panel.isVisible, panel.contentView is CountdownView else { return nil }
            return panel
        }
    }

    private func closeAllCountdownOverlays() {
        for window in NSApp.windows {
            guard let panel = window as? NSPanel, let view = panel.contentView as? CountdownView else { continue }
            view.onCancel?()
            panel.orderOut(nil)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    /// 尝试注册全局 Esc 探针：被占用返回 true，空闲则立即释放探针并返回 false
    private func isEscapeHotkeyHeldBySomeoneElse() -> Bool {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape), 0,
            EventHotKeyID(signature: OSType(0x5450_5242), id: 99),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref
        )
        if let ref { UnregisterEventHotKey(ref) }
                return status == OSStatus(eventHotKeyExistsErr)
    }

    private func requireEscapeHotkeyAvailable() throws {
        if isEscapeHotkeyHeldBySomeoneElse() {
            throw XCTSkip("当前环境已有其他程序注册全局 Esc，跳过占用/释放断言")
        }
    }

    private func makeController(
        recorder: FakeRecorder,
        countdown: @escaping (Int, NSScreen) async -> Bool,
        phases: @escaping (RecordingController.Phase) -> Void = { _ in },
        makeRegionSelector: (@MainActor () -> RegionSelecting)? = nil
    ) -> RecordingController {
        let controller = RecordingController(
            settings: settings,
            recorder: recorder,
            countdown: countdown,
            makeRegionSelector: makeRegionSelector ?? { RegionSelectionSession() },
            notify: { _, _, _ in }
        )
        controller.onPhaseChange = phases
        return controller
    }

    func testRegionSelectionThenCountdownStartsRecordingWithRegion() async throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let rect = CGRect(x: 120, y: 80, width: 640, height: 360)
        settings.recordDelaySeconds = 3
        let recorder = FakeRecorder()
        var selectors: [FakeRegionSelector] = []
        var countdownSeconds: [Int] = []
        var countdownScreens: [NSScreen] = []
        let controller = makeController(recorder: recorder, countdown: { seconds, s in
            countdownSeconds.append(seconds)
            countdownScreens.append(s)
            return true
        }, makeRegionSelector: {
            let sel = FakeRegionSelector()
            selectors.append(sel)
            return sel
        })
        defer { controller.stop() }

        controller.toggleRegion()
        await waitAsyncUntil("选区会话已启动") { selectors.count == 1 && selectors[0].startCount == 1 }
        XCTAssertTrue(controller.isSelectingRegion)
        XCTAssertEqual(recorder.startCount, 0, "框选阶段不应开录")

        let sel1 = try XCTUnwrap(selectors.first)
        sel1.onSelected?(screen, rect)
        await waitAsyncUntil("确认选区后倒计时并进入录制") { controller.phase == .recording }
        XCTAssertFalse(controller.isSelectingRegion)
        XCTAssertEqual(countdownSeconds, [3])
        XCTAssertTrue(countdownScreens.first === screen, "倒计时面板应显示在选区所在屏幕")
        XCTAssertEqual(recorder.lastSourceRect, rect)
        XCTAssertTrue(recorder.lastScreen === screen)
        XCTAssertTrue(recorder.lastURL?.deletingLastPathComponent().path == directory.path)
    }

    func testRegionSelectionCancelledByToggleIgnoresLateCallbackAndRetries() async throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let rect = CGRect(x: 10, y: 40, width: 300, height: 200)
        settings.recordDelaySeconds = 0
        let recorder = FakeRecorder()
        var selectors: [FakeRegionSelector] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in true }, makeRegionSelector: {
            let sel = FakeRegionSelector()
            selectors.append(sel)
            return sel
        })
        defer { controller.stop() }

        controller.toggleRegion()
        await waitAsyncUntil("第一次选区启动") { selectors.count == 1 && selectors[0].startCount == 1 }
        let firstSel = try XCTUnwrap(selectors.first)
        controller.toggleRegion()

        XCTAssertFalse(controller.isSelectingRegion)
        XCTAssertEqual(selectors.count, 1)
        XCTAssertEqual(firstSel.cancelCount, 1, "再按一次框选快捷键应取消选区")
        XCTAssertEqual(controller.phase, .idle)

        firstSel.onSelected?(screen, rect)
        firstSel.onCancelled?()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(recorder.startCount, 0, "取消后的迟到选区回调不能开录")
        XCTAssertEqual(controller.phase, .idle)

        controller.toggleRegion()
        await waitAsyncUntil("第二次选区启动") { selectors.count == 2 && selectors[1].startCount == 1 }
        try XCTUnwrap(selectors.dropFirst().first).onCancelled?()
        XCTAssertFalse(controller.isSelectingRegion)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0)

        controller.toggleRegion()
        await waitAsyncUntil("第三次选区仍可开启") { selectors.count == 3 && selectors[2].startCount == 1 }
        let thirdSel = selectors.dropFirst(2).first
        controller.stop()
        XCTAssertFalse(controller.isSelectingRegion, "stop 应取消进行中的选区")
        XCTAssertEqual(thirdSel?.cancelCount, 1)
    }

    func testRegionCountdownCancelLeavesControllerReadyForNextSelection() async throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let rect = CGRect(x: 50, y: 60, width: 400, height: 300)
        settings.recordDelaySeconds = 5
        let recorder = FakeRecorder()
        var selectors: [FakeRegionSelector] = []
        let controller = makeController(recorder: recorder, countdown: { seconds, _ in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            return true
        }, makeRegionSelector: {
            let sel = FakeRegionSelector()
            selectors.append(sel)
            return sel
        })
        defer { controller.stop() }

        controller.toggleRegion()
        await waitAsyncUntil("选区启动") { selectors.count == 1 && selectors[0].startCount == 1 }
        try XCTUnwrap(selectors.first).onSelected?(screen, rect)
        await waitAsyncUntil("进入选区后的倒计时") { controller.phase == .countingDown }
        controller.stop()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(recorder.startCount, 0)

        settings.recordDelaySeconds = 0
        controller.toggleRegion()
        await waitAsyncUntil("倒计时取消后再次进入选区") { selectors.count == 2 && selectors[1].startCount == 1 }
    }

    func testFullScreenToggleDuringRegionSelectionCancelsSelectionAndRecordsFullScreen() async throws {
        settings.recordDelaySeconds = 0
        let recorder = FakeRecorder()
        var selectors: [FakeRegionSelector] = []
        let controller = makeController(recorder: recorder, countdown: { _, _ in true }, makeRegionSelector: {
            let sel = FakeRegionSelector()
            selectors.append(sel)
            return sel
        })
        defer { controller.stop() }

        controller.toggleRegion()
        await waitAsyncUntil("选区启动") { selectors.count == 1 && selectors[0].startCount == 1 }
        let sel = selectors.first
        controller.toggle()

        XCTAssertFalse(controller.isSelectingRegion)
        XCTAssertEqual(sel?.cancelCount, 1)
        await waitAsyncUntil("全屏录制启动") { controller.phase == .recording }
        XCTAssertNil(recorder.lastSourceRect, "全屏录屏不应设置 sourceRect")
    }

    func testRegionSelectorStartFailureReturnsToIdleAndAllowsRetry() async throws {
        var selectors: [FakeRegionSelector] = []
        var notices: [String] = []
        let recorder = FakeRecorder()
        let controller = RecordingController(
            settings: settings,
            recorder: recorder,
            countdown: { _, _ in true },
            makeRegionSelector: {
                let sel = FakeRegionSelector()
                if selectors.isEmpty {
                    sel.errorToThrow = ScreenCaptureError.permissionDenied
                }
                selectors.append(sel)
                return sel
            },
            notify: { title, _, _ in notices.append(title) }
        )
        defer { controller.stop() }

        controller.toggleRegion()
        await waitAsyncUntil("选区启动失败回到空闲") {
            !controller.isSelectingRegion && controller.phase == .idle && notices.contains("无法框选录制区域")
        }
        XCTAssertEqual(recorder.startCount, 0)

        controller.toggleRegion()
        await waitAsyncUntil("第二次选区正常启动") { selectors.count == 2 && selectors[1].startCount == 1 }
        XCTAssertTrue(controller.isSelectingRegion)
    }

    private func waitUntil(_ description: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "等待超时：\(description)")
    }
}


private final class FakeRegionSelector: RegionSelecting {
    var onSelected: ((NSScreen, CGRect) -> Void)?
    var onCancelled: (() -> Void)?
    private(set) var startCount = 0
    private(set) var cancelCount = 0
    var errorToThrow: Error?

    func cancel() { cancelCount += 1 }

    func start() async throws {
        startCount += 1
        if let errorToThrow { throw errorToThrow }
    }
}
