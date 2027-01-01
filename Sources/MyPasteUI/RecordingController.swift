import AppKit
import MyPasteCore

/// 录屏流程：倒计时 → 启动 → 录制 → 结束。
/// 阶段是显式状态机：倒计时与启动期间再按一次快捷键不会开出第二条流。
@MainActor
final class RecordingController {
    enum Phase: Equatable {
        case idle
        case countingDown
        case starting
        case recording
    }

    private(set) var phase: Phase = .idle {
        didSet {
            guard phase != oldValue else { return }
            onPhaseChange?(phase)
        }
    }
    /// 阶段变化回调：菜单栏计时提示与菜单标题靠它刷新。
    var onPhaseChange: ((Phase) -> Void)?

    private let settings: AppSettings
    private let recorder: ScreenRecording
    private let countdown: (Int, NSScreen) async -> Bool
    private let notify: (String, String?, TimeInterval) -> Void
    private var countdownTask: Task<Void, Never>?

    init(
        settings: AppSettings = .shared,
        recorder: ScreenRecording? = nil,
        countdown: @escaping (Int, NSScreen) async -> Bool = { seconds, screen in
            await CountdownOverlay.run(seconds: seconds, screen: screen)
        },
        notify: ((String, String?, TimeInterval) -> Void)? = nil
    ) {
        let recorder = recorder ?? ScreenRecorder()
        self.settings = settings
        self.recorder = recorder
        self.countdown = countdown
        self.notify = notify ?? { title, detail, duration in
            AppNotice.show(title: title, detail: detail, duration: duration, dedupe: false)
        }
        recorder.onFinished = { [weak self] result in self?.finish(result) }
    }

    /// 快捷键与菜单项共用：空闲时开始，倒计时中取消，录制中停止。
    func toggle() {
        switch phase {
        case .idle: start()
        case .countingDown: cancelCountdown()
        case .starting: break
        case .recording: recorder.stop()
        }
    }

    /// 退出前收尾：倒计时直接取消，录制中交给系统把文件写完。
    func stop() {
        switch phase {
        case .idle: break
        case .countingDown: cancelCountdown()
        case .starting, .recording: recorder.stop()
        }
    }

    private func start() {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let delay = settings.recordDelaySeconds
        guard delay > 0 else {
            phase = .starting
            Task { [weak self] in await self?.beginRecording(on: screen) }
            return
        }
        phase = .countingDown
        countdownTask = Task { [weak self] in
            guard let self else { return }
            let shouldStart = await self.countdown(delay, screen)
            self.countdownTask = nil
            guard shouldStart, !Task.isCancelled else {
                // 用户按 Esc / 点击取消：必须回到空闲，否则快捷键再也开不了下一次录屏
                if self.phase == .countingDown { self.phase = .idle }
                return
            }
            self.phase = .starting
            await self.beginRecording(on: screen)
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        phase = .idle
    }

    private func beginRecording(on screen: NSScreen) async {
        let directory = settings.saveDirectory
        let url = directory.appendingPathComponent(ImageExporter.displayFileName(fileExtension: "mp4"))
        do {
            try SecureFileWriter.ensureDirectory(at: directory)
            try await recorder.start(on: screen, to: url, resolution: settings.recordingResolution)
            // 启动途中录制器可能已经报失败并回调 finish：那时阶段已回到 idle，不能再标成录制中
            guard phase == .starting else { return }
            phase = .recording
            notify("开始录屏", url.lastPathComponent, 2)
        } catch {
            phase = .idle
            notify("录屏启动失败", error.localizedDescription, 4)
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        phase = .idle
        switch result {
        case let .success(file):
            notify("录屏已保存", file.lastPathComponent, 2.5)
        case let .failure(error):
            notify("录屏失败", error.localizedDescription, 4)
        }
    }
}

/// 菜单栏里的录制提示：红点 + 已录时长。
enum RecordingIndicator {
    static func attributedTitle(elapsedSeconds: Int) -> NSAttributedString {
        let dot = NSAttributedString(
            string: " ● ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                .foregroundColor: NSColor.systemRed,
            ]
        )
        let time = NSAttributedString(
            string: RecordingDuration.text(seconds: elapsedSeconds),
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        let title = NSMutableAttributedString(attributedString: dot)
        title.append(time)
        return title
    }
}
