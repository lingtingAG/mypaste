import CoreGraphics
import Vision

/// Vision 识别出的一行文字。
public struct RecognizedLine {
    public let text: String
    /// 左上原点的像素坐标：归一化框只在这里换算一次。
    public let pixelRect: CGRect
}

/// 系统 Vision 文字识别封装：无 UI、无第三方依赖。
public enum TextRecognition {
    public enum Failure: Error {
        /// Vision 报错或图片不可用
        case visionFailed(String)
        /// 图里没有可识别的文字
        case empty
    }

    /// 同步阻塞：调用方必须放后台队列（首次调用要编译模型，实测 27s）。
    public static func recognize(_ image: CGImage) -> Result<[RecognizedLine], Failure> {
        let failure = FailureBox()
        let request = VNRecognizeTextRequest { _, error in failure.error = error }
        // .fast 不支持中文，且静默返回拉丁乱码
        request.recognitionLevel = .accurate
        // 语言列表首项会主导模型：英文在前中文整段乱码，中文在前代码标点全角化。
        // 自动检测是实测唯一两种场景都正确的配置。
        request.automaticallyDetectsLanguage = true
        // 默认 1/32 会吃掉小字
        request.minimumTextHeight = 0

        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return .failure(.visionFailed(error.localizedDescription))
        }
        // perform 不抛错也可能失败：completion handler 的 error 必须单独检查
        if let error = failure.error {
            return .failure(.visionFailed(error.localizedDescription))
        }

        let lines = (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return RecognizedLine(
                text: candidate.string,
                pixelRect: pixelRect(of: observation.boundingBox, in: image)
            )
        }
        guard !lines.isEmpty else { return .failure(.empty) }
        return .success(readingOrder(lines))
    }

    /// 归一化（左下原点）→ 像素（左上原点）。整条链路只此一处换算。
    static func pixelRect(of normalized: CGRect, in image: CGImage) -> CGRect {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        return CGRect(
            x: normalized.minX * width,
            y: (1 - normalized.maxY) * height,
            width: normalized.width * width,
            height: normalized.height * height
        )
    }

    /// Vision 不保证返回顺序：先按行分组，再行内自左而右。
    ///
    /// 容差不能写进 `sorted` 的比较器：`a≈b`、`b≈c` 但 `a<c` 会构成环，
    /// 破坏严格弱序后 `sorted` 的结果未定义（实测同行三段会排成 B A C）。
    /// 因此先按 minY 全序排，再顺序扫描分组，容差只与组首行比。
    static func readingOrder(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        var ordered: [RecognizedLine] = []
        var band: [RecognizedLine] = []
        for line in lines.sorted(by: { $0.pixelRect.minY < $1.pixelRect.minY }) {
            if let anchor = band.first, !isSameLine(anchor, line) {
                ordered.append(contentsOf: band.sorted { $0.pixelRect.minX < $1.pixelRect.minX })
                band.removeAll(keepingCapacity: true)
            }
            band.append(line)
        }
        ordered.append(contentsOf: band.sorted { $0.pixelRect.minX < $1.pixelRect.minX })
        return ordered
    }

    /// 同行判定按中线距离与行高，而不是固定像素：字号变了容差要跟着变。
    private static func isSameLine(_ lhs: RecognizedLine, _ rhs: RecognizedLine) -> Bool {
        let distance = abs(lhs.pixelRect.midY - rhs.pixelRect.midY)
        return distance < min(lhs.pixelRect.height, rhs.pixelRect.height) / 2
    }
}

private final class FailureBox: @unchecked Sendable {
    var error: Error?
}
