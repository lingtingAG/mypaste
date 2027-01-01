import AppKit
import MyPasteCore

/// 取字的统一交付：识别在串行后台队列，剪贴板与提示回主线程。
enum TextExtraction {
    /// Vision 首次调用要编译模型（实测 27s）：串行队列避免并发触发多次编译。
    private static let queue = DispatchQueue(label: "com.mypaste.ocr", qos: .userInitiated)

    /// 结果回主线程；调用方负责在写剪贴板前比对代次。
    static func recognize(
        _ image: CGImage,
        completion: @escaping @MainActor (Result<[RecognizedLine], TextRecognition.Failure>) -> Void
    ) {
        queue.async {
            let result = TextRecognition.recognize(image)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 写剪贴板 + 应用级提示。两个入口共用，避免两套文案。
    @MainActor
    static func deliver(
        _ result: Result<[RecognizedLine], TextRecognition.Failure>,
        to pasteboard: NSPasteboard
    ) {
        switch result {
        case let .success(lines):
            PasteboardWriter.writeText(lines.map(\.text).joined(separator: "\n"), to: pasteboard)
            AppNotice.show(
                title: "已提取 \(lines.count) 行文字",
                detail: lines.first?.text,
                duration: 2.5,
                dedupe: false
            )
        case .failure(.empty):
            AppNotice.show(title: "未识别到文字", duration: 2.5, dedupe: false)
        case let .failure(.visionFailed(message)):
            AppNotice.show(title: "文字识别失败", detail: message, duration: 2.5, dedupe: false)
        }
    }
}
