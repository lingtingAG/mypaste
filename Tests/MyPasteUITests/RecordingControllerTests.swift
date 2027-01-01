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
    var startError: Error?
    var suspendsStart = false
    var failsDuringStart = false
    private var resumeRequested = false

    func start(on screen: NSScreen, to url: URL, resolution: RecordingResolution) async throws {
        startCount += 1
        lastURL = url
        lastResolution = resolution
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

    func testRecordingPageWritesResolutionDelayAndHotkey() throws {
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView(pageIndex: 4))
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
    }

    // MARK: - 辅助

    private func makeController(
        recorder: FakeRecorder,
        countdown: @escaping (Int, NSScreen) async -> Bool,
        phases: @escaping (RecordingController.Phase) -> Void = { _ in }
    ) -> RecordingController {
        let controller = RecordingController(
            settings: settings,
            recorder: recorder,
            countdown: countdown,
            notify: { _, _, _ in }
        )
        controller.onPhaseChange = phases
        return controller
    }

    private func waitUntil(_ description: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "等待超时：\(description)")
    }
}
