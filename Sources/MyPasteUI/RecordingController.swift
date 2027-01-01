import AppKit
import MyPasteCore

@MainActor
protocol RegionSelecting: AnyObject {
    var onSelected: ((NSScreen, CGRect) -> Void)? { get set }
    var onCancelled: (() -> Void)? { get set }
    /// 外部主动取消：只关闭选区资源，不触发 onCancelled，由调用方收尾状态。
    func cancel()
    func start() async throws
}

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
    private var generation: UInt64 = 0
    private var stopRequested = false
    private let makeRegionSelector: @MainActor () -> RegionSelecting
    private var regionSelector: RegionSelecting?
    private var regionTask: Task<Void, Never>?
    var isSelectingRegion: Bool { regionSelector != nil }

    init(
        settings: AppSettings = .shared,
        recorder: ScreenRecording? = nil,
        countdown: ((Int, NSScreen) async -> Bool)? = nil,
        makeRegionSelector: @escaping @MainActor () -> RegionSelecting = { RegionSelectionSession() },
        notify: ((String, String?, TimeInterval) -> Void)? = nil
    ) {
        let recorder = recorder ?? ScreenRecorder()
        self.settings = settings
        self.recorder = recorder
        self.makeRegionSelector = makeRegionSelector
        // 默认倒计时要写明「再按录屏快捷键取消」，快捷键取当前设置
        self.countdown = countdown ?? { [settings] seconds, screen in
            await CountdownOverlay.run(
                seconds: seconds,
                screen: screen,
                cancelHint: CountdownOverlay.recordingCancelHint(shortcut: settings.recordShortcut)
            )
        }
        self.notify = notify ?? { title, detail, duration in
            AppNotice.show(title: title, detail: detail, duration: duration, dedupe: false)
        }
        recorder.onFinished = { [weak self] result in self?.finish(result) }
    }

    /// 快捷键与菜单项共用：空闲时开始，倒计时中取消，录制中停止。
    func toggle() {
        if regionSelector != nil {
            cancelRegionSelection()
            start()
            return
        }
        switch phase {
        case .idle: start()
        case .countingDown: cancelCountdown()
        case .starting: break
        case .recording: recorder.stop()
        }
    }

    /// 框选录屏入口：空闲时先选区；选区中再按取消选区；倒计时中按取消倒计时；录制中按停止录屏。
    func toggleRegion() {
        if regionSelector != nil {
            cancelRegionSelection()
            return
        }
        switch phase {
        case .idle: beginRegionSelection()
        case .countingDown: cancelCountdown()
        case .starting: break
        case .recording: recorder.stop()
        }
    }

    /// 请求停止：选区中取消选区；倒计时直接取消；启动途中等 startCapture 落地后立刻停流；录制中交给录制器写完文件。
    func stop() {
        if regionSelector != nil {
            cancelRegionSelection()
            return
        }
        switch phase {
        case .idle: break
        case .countingDown: cancelCountdown()
        case .starting: stopRequested = true
        case .recording: recorder.stop()
        }
    }

    /// 供退出流程等待录制真正定稿（回到 idle），超时返回 false 由调用方决定是否强退。
    func stopForTermination(timeout: TimeInterval = 5) async -> Bool {
        stop()
        let deadline = Date().addingTimeInterval(timeout)
        while phase != .idle, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return phase == .idle
    }

    private func start(sourceRect: CGRect? = nil, on explicitScreen: NSScreen? = nil) {
        guard phase == .idle else { return }
        guard let screen = explicitScreen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main ?? NSScreen.screens.first else { return }
        generation &+= 1
        let gen = generation
        stopRequested = false
        let delay = settings.recordDelaySeconds
        guard delay > 0 else {
            phase = .starting
            Task { [weak self] in await self?.beginRecording(on: screen, sourceRect: sourceRect, generation: gen) }
            return
        }
        phase = .countingDown
        countdownTask = Task { [weak self] in
            guard let self else { return }
            let shouldStart = await self.countdown(delay, screen)
            // 旧倒计时被取消后的迟到收尾不得清掉新倒计时句柄或改写新阶段
            guard self.generation == gen, self.phase == .countingDown else { return }
            self.countdownTask = nil
            guard shouldStart, !Task.isCancelled else {
                self.phase = .idle
                return
            }
            self.phase = .starting
            await self.beginRecording(on: screen, sourceRect: sourceRect, generation: gen)
        }
    }

    private func cancelRegionSelection() {
        guard let selector = regionSelector else { return }
        generation &+= 1
        regionTask?.cancel()
        regionTask = nil
        regionSelector = nil
        selector.cancel()
    }

    private func beginRegionSelection() {
        guard phase == .idle, regionSelector == nil else { return }
        generation &+= 1
        let gen = generation
        stopRequested = false
        let selector = makeRegionSelector()
        regionSelector = selector
        selector.onSelected = { [weak self, weak selector] screen, rect in
            guard let self, let selector, self.regionSelector === selector, self.generation == gen else { return }
            self.regionSelector = nil
            self.regionTask?.cancel()
            self.regionTask = nil
            guard rect.width >= 2, rect.height >= 2 else { return }
            self.start(sourceRect: rect, on: screen)
        }
        selector.onCancelled = { [weak self, weak selector] in
            guard let self, let selector, self.regionSelector === selector, self.generation == gen else { return }
            self.regionSelector = nil
            self.regionTask?.cancel()
            self.regionTask = nil
            self.phase = .idle
        }
        regionTask = Task { [weak self, weak selector] in
            guard let self else { return }
            do {
                try await selector?.start()
            } catch is CancellationError {
                return
            } catch {
                guard let selector, self.regionSelector === selector, self.generation == gen else { return }
                self.regionSelector = nil
                self.regionTask = nil
                self.phase = .idle
                self.notify("无法框选录制区域", error.localizedDescription, 4)
            }
        }
    }

    private func cancelCountdown() {
        generation &+= 1
        countdownTask?.cancel()
        countdownTask = nil
        phase = .idle
    }

    private func beginRecording(on screen: NSScreen, sourceRect: CGRect?, generation gen: UInt64) async {
        guard self.generation == gen, phase == .starting, !stopRequested else { return }
        let directory = settings.recordSaveDirectory
        let url = directory.appendingPathComponent(ImageExporter.displayFileName(fileExtension: "mp4"))
        do {
            try SecureFileWriter.ensureDirectory(at: directory)
            try await recorder.start(
                on: screen, sourceRect: sourceRect, to: url,
                resolution: settings.recordingResolution,
                includeMenuBar: settings.recordIncludeMenuBar
            )
            if stopRequested, generation == gen {
                recorder.stop()
                return
            }
            // 启动途中录制器可能已经报失败并回调 finish：那时阶段已回到 idle，不能再标成录制中
            guard generation == gen, phase == .starting else { return }
            phase = .recording
            notify("开始录屏", url.lastPathComponent, 2)
        } catch {
            guard generation == gen else { return }
            let cancelledByUser = stopRequested
            stopRequested = false
            phase = .idle
            if !cancelledByUser {
                notify("录屏启动失败", error.localizedDescription, 4)
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        stopRequested = false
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
