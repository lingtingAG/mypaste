import AppKit

/// 贴图窗口只保留当前显示尺寸的位图；原图优先引用已归档的历史 PNG。
/// 隐藏时释放显示位图；复制、保存或恢复显示时再按需解码原图。
/// 剪贴板贴图没有历史文件，隐藏后仍须在内存里保留原图。
final class PinImageBacking {
    private var originalImage: CGImage?
    private var originalFileURL: URL?
    private var displayImage: CGImage?
    let originalPixelSize: CGSize

    var retainedOriginalPixelCount: Int {
        originalImage.map { $0.width * $0.height } ?? 0
    }

    var displayPixelCount: Int {
        displayImage.map { $0.width * $0.height } ?? 0
    }

    var currentDisplayImage: CGImage? { displayImage }

    var originalPixelWidth: Int { Int(originalPixelSize.width.rounded()) }
    var originalPixelHeight: Int { Int(originalPixelSize.height.rounded()) }

    init(image: CGImage, pointSize: CGSize, backingScale: CGFloat, originalFileURL: URL? = nil) {
        self.originalPixelSize = CGSize(width: image.width, height: image.height)
        self.originalFileURL = originalFileURL
        if originalFileURL == nil {
            originalImage = image
        }
        rebuildDisplay(from: image, pointSize: pointSize, backingScale: backingScale)
    }

    func attachOriginalFile(_ url: URL) {
        originalFileURL = url
        originalImage = nil
    }

    func releaseDisplay() {
        displayImage = nil
    }

    func rebuildDisplay(pointSize: CGSize, backingScale: CGFloat, completion: (() -> Void)? = nil) {
        if let source = originalImage {
            rebuildDisplay(from: source, pointSize: pointSize, backingScale: backingScale)
            completion?()
            return
        }
        let width = Self.pixelDimension(pointSize.width, scale: backingScale)
        let height = Self.pixelDimension(pointSize.height, scale: backingScale)
        if let displayImage, displayImage.width == width, displayImage.height == height {
            completion?()
            return
        }
        guard let url = originalFileURL else {
            if let displayImage {
                rebuildDisplay(from: displayImage, pointSize: pointSize, backingScale: backingScale)
            }
            completion?()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = Self.decode(url)
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }
                if let loaded {
                    self.rebuildDisplay(from: loaded, pointSize: pointSize, backingScale: backingScale)
                }
                completion?()
            }
        }
    }

    func withOriginalImage(_ body: @escaping (CGImage?) -> Void) {
        if let originalImage {
            body(originalImage)
            return
        }
        guard let url = originalFileURL else {
            body(displayImage)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Self.decode(url)
            DispatchQueue.main.async {
                body(loaded)
            }
        }
    }

    private func rebuildDisplay(from source: CGImage, pointSize: CGSize, backingScale: CGFloat) {
        let width = Self.pixelDimension(pointSize.width, scale: backingScale)
        let height = Self.pixelDimension(pointSize.height, scale: backingScale)
        if source.width == width, source.height == height {
            displayImage = source
            return
        }
        displayImage = Self.resized(source, width: width, height: height) ?? source
    }

    private static func pixelDimension(_ points: CGFloat, scale: CGFloat) -> Int {
        max(1, Int((points * max(1, scale)).rounded()))
    }

    private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
