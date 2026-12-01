import AppKit
import ImageIO
import MyPasteCore

/// 贴图窗口只保留当前显示尺寸的位图；原图优先引用贴图目录里的独立 PNG。
/// 隐藏时释放显示位图并作废在途解码；复制、保存或恢复显示时再按需解码原图。
/// 在写入独立文件之前，剪贴板贴图仍须在内存里保留原图。
final class PinImageBacking {
    private var originalImage: CGImage?
    private var originalFileURL: URL?
    private var displayImage: CGImage?
    private var displayRequestID: UInt64 = 0
    private var originalUses = 0
    private var deleteFileWhenIdle = false
    private var deferredFileDeleter: ((URL) -> Bool)?
    var onIdleFileDeletion: ((URL, Bool) -> Void)?
    let originalPixelSize: CGSize

    var retainedOriginalPixelCount: Int {
        originalImage.map { $0.width * $0.height } ?? 0
    }

    var displayPixelCount: Int {
        displayImage.map { $0.width * $0.height } ?? 0
    }

    var currentDisplayImage: CGImage? { displayImage }
    var ownedFileURL: URL? { originalFileURL }

    var originalPixelWidth: Int { Int(originalPixelSize.width.rounded()) }
    var originalPixelHeight: Int { Int(originalPixelSize.height.rounded()) }

    /// 测试用：已发出的显示重建请求代次
    var displayRequestGeneration: UInt64 { displayRequestID }

    /// 测试用：异步解码前睡眠，便于制造过期请求。
    static var testingDecodeDelay: TimeInterval = 0

    init(image: CGImage, pointSize: CGSize, backingScale: CGFloat, originalFileURL: URL? = nil) {
        self.originalPixelSize = CGSize(width: image.width, height: image.height)
        self.originalFileURL = originalFileURL
        if originalFileURL == nil {
            originalImage = image
        }
        rebuildDisplay(from: image, pointSize: pointSize, backingScale: backingScale)
    }

    /// 恢复路径：只读像素尺寸，不在主线程解码全分辨率原图。
    init(fileURL: URL, pixelSize: CGSize, pointSize: CGSize, backingScale: CGFloat) {
        self.originalPixelSize = pixelSize
        self.originalFileURL = fileURL
        rebuildDisplay(pointSize: pointSize, backingScale: backingScale)
    }

    func attachOriginalFile(_ url: URL) {
        originalFileURL = url
        originalImage = nil
    }

    /// 作废所有在途重建并释放显示位图。
    func releaseDisplay() {
        displayRequestID &+= 1
        displayImage = nil
    }

    func rebuildDisplay(pointSize: CGSize, backingScale: CGFloat, completion: (() -> Void)? = nil) {
        displayRequestID &+= 1
        let request = displayRequestID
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
            let delay = Self.testingDecodeDelay
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let loaded = Self.decode(url)
            DispatchQueue.main.async {
                guard let self, self.displayRequestID == request else {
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

    func writeOriginal(to url: URL, completion: @escaping (Error?) -> Void) {
        withOriginalImage { image in
            guard let image else {
                DispatchQueue.main.async { completion(ImageExporter.ExportError.decodeFailed) }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try ImageExporter.write(image, to: url, jpegQuality: AppSettings.shared.jpegQuality)
                    DispatchQueue.main.async { completion(nil) }
                } catch {
                    DispatchQueue.main.async { completion(error) }
                }
            }
        }
    }

    /// 复制 / 保存使用：不依赖窗口存活，解码结果通过回调交付。
    /// 在途期间会推迟删除原图文件。
    func withOriginalImage(_ body: @escaping (CGImage?) -> Void) {
        if let originalImage {
            body(originalImage)
            return
        }
        guard let url = originalFileURL else {
            body(displayImage)
            return
        }
        retainOriginalAccess()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let delay = Self.testingDecodeDelay
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let loaded = Self.decode(url)
            DispatchQueue.main.async {
                body(loaded)
                self?.releaseOriginalAccess()
            }
        }
    }

    func retainOriginalAccess() {
        originalUses += 1
    }

    func releaseOriginalAccess() {
        originalUses = max(0, originalUses - 1)
        if originalUses == 0, deleteFileWhenIdle, let url = originalFileURL {
            finishDeferredDeletion(url)
        }
    }

    /// 若仍有复制/保存在解码，推迟删除；返回是否已立即删除成功。
    enum FileDeletion: Equatable {
        case deleted
        case deferred
        case failed
        case none
    }

    func scheduleFileDeletion(delete: @escaping (URL) -> Bool) -> FileDeletion {
        guard let url = originalFileURL else { return .none }
        if originalUses > 0 {
            deleteFileWhenIdle = true
            deferredFileDeleter = delete
            return .deferred
        }
        return delete(url) ? .deleted : .failed
    }

    private func finishDeferredDeletion(_ url: URL) {
        deleteFileWhenIdle = false
        let ok = deferredFileDeleter?(url) ?? false
        deferredFileDeleter = nil
        let callback = onIdleFileDeletion
        onIdleFileDeletion = nil
        callback?(url, ok)
    }

    static func imagePixelSize(at url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = props[kCGImagePropertyPixelHeight] as? NSNumber
        else { return nil }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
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

    static func decode(_ url: URL) -> CGImage? {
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
