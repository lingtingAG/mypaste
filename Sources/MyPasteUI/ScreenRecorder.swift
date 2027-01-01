import AppKit
import MyPasteCore
import ScreenCaptureKit

/// 录屏的注入边界：流程控制器在测试里换成替身，不需要真实屏幕与权限。
@MainActor
protocol ScreenRecording: AnyObject {
    var onFinished: (@MainActor (Result<URL, Error>) -> Void)? { get set }
    func start(on screen: NSScreen, to url: URL, resolution: RecordingResolution) async throws
    func stop()
}

/// 录屏：`SCStream` + `SCRecordingOutput`（macOS 15 起），文件由系统直接写盘。
/// 只录一块屏幕，不录音频。
@MainActor
final class ScreenRecorder: NSObject, ScreenRecording {
    private(set) var isRecording = false
    /// 录制结束（成功或失败）时在主线程回调。
    var onFinished: (@MainActor (Result<URL, Error>) -> Void)?

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var outputURL: URL?
    private var isStopping = false

    /// 开始录制 `screen`，文件写到 `url`。
    func start(on screen: NSScreen, to url: URL, resolution: RecordingResolution) async throws {
        guard ScreenPermission.isGranted else { throw ScreenCaptureError.permissionDenied }
        guard let displayID = screen.mpDisplayID else { throw ScreenCaptureError.displayNotFound }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.displayNotFound
        }

        let size = resolution.pixelSize(screenSize: screen.frame.size, scale: screen.backingScaleFactor)
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.showsCursor = true
        // 缩小档位要系统缩放画面；原始像素不缩放，逐像素对应屏幕
        configuration.scalesToFit = !size.isNative
        configuration.preservesAspectRatio = true
        configuration.captureResolution = .best

        let recordingConfiguration = SCRecordingOutputConfiguration()
        recordingConfiguration.outputURL = url

        let output = SCRecordingOutput(configuration: recordingConfiguration, delegate: self)
        let stream = SCStream(
            filter: SCContentFilter(display: display, excludingWindows: []),
            configuration: configuration,
            delegate: nil
        )
        // 必须在 startCapture 之前加入，否则第一帧不会写进文件
        try stream.addRecordingOutput(output)
        try await stream.startCapture()

        self.stream = stream
        self.recordingOutput = output
        self.outputURL = url
        self.isStopping = false
        isRecording = true
    }

    /// 停止录制。文件写完后 `onFinished` 才会回调。
    func stop() {
        guard isRecording, !isStopping, let stream else { return }
        isStopping = true
        // 不 removeRecordingOutput：stopCapture 会把文件写完，再回调 didFinishRecording
        Task { [weak self] in
            do {
                try await stream.stopCapture()
            } catch {
                // 停止失败时系统不再回调，控制器会永远停在「录制中」
                self?.finish(with: error)
            }
        }
    }

    private func finish(with error: Error?) {
        guard let url = outputURL else { return }
        outputURL = nil
        recordingOutput = nil
        stream = nil
        isRecording = false
        isStopping = false
        if let error {
            onFinished?(.failure(error))
        } else {
            onFinished?(.success(url))
        }
    }
}

extension ScreenRecorder: SCRecordingOutputDelegate {
    nonisolated func recordingOutput(
        _ recordingOutput: SCRecordingOutput,
        didFailWithError error: Error
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let stream = self.stream { try? await stream.stopCapture() }
            self.finish(with: error)
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor [weak self] in self?.finish(with: nil) }
    }
}
