import AppKit
import ImageIO
import MyPasteCore

/// 贴图窗口只保留当前显示尺寸的位图；原图优先引用贴图目录里的独立 PNG。
/// 隐藏时释放显示位图并作废在途解码；复制、保存或恢复显示时再按需解码原图。
/// 在写入独立文件之前，剪贴板贴图仍须在内存里保留原图。
final class PinImageBacking {
    private var originalImage: CGImage?
    private var originalFileURL: URL?
    /// 贴图文件的最终落点：清单先写，文件内容随后落盘
    private(set) var plannedFileURL: URL?
    private var displayImage: CGImage?
    /// 在途重采样的目标尺寸：同尺寸的重复请求不必再排一次
    /// （init 与首次 show 会各请求一次同样的尺寸）
    private var pendingResizeSize: CGSize?
    /// 同尺寸去重时登记的 completion：在途请求落地（或被作废）时统一交付，
    /// 不在排队当下立即调用（那会破坏"completion=请求已落地"的契约）。
    /// completion 带着登记时的请求代次。旧请求落地只能交付自己的，不能把更新请求的一起清掉。
    private var pendingResizeCompletions: [(UInt64, () -> Void)] = []
    /// 离屏渲染兜底用的同步重采样结果
    private var offscreenFallbackImage: CGImage?
    private var displayRequestID: UInt64 = 0
    private var originalUses = 0
    private var deleteFileWhenIdle = false
    private var deferredFileDeleter: ((URL) -> Bool)?
    var onIdleFileDeletion: ((URL, Bool) -> Void)?
    /// 显示位图就绪回调：在主线程触发（后台重采样完成后）
    var onDisplayReady: (() -> Void)?
    let originalPixelSize: CGSize

    var retainedOriginalPixelCount: Int {
        originalImage.map { $0.width * $0.height } ?? 0
    }

    /// 显示面占用的像素数：只统计**已产出**的位图；后台重采样在途时为 0。
    /// 判断"位图是否就绪"请用 `currentDisplayImage != nil`，不要用本值。
    var displayPixelCount: Int {
        displayImage.map { $0.width * $0.height } ?? 0
    }

    /// 真正可绘制的显示位图：后台重采样完成前为 nil（视图画中性灰占位）
    var currentDisplayImage: CGImage? { displayImage }
    var ownedFileURL: URL? { originalFileURL }

    var originalPixelWidth: Int { Int(originalPixelSize.width.rounded()) }
    var originalPixelHeight: Int { Int(originalPixelSize.height.rounded()) }

    /// 测试用：已发出的显示重建请求代次
    var displayRequestGeneration: UInt64 { displayRequestID }

    /// 测试用：异步解码前睡眠，便于制造过期请求。
    static var testingDecodeDelay: TimeInterval = 0

    /// 测试用：主线程核对请求代次之前调用。
    /// 在这里插入更新的重建，才能稳定复现「旧请求落地时清掉了新请求的 completion」。
    static var testingBeforeApply: (() -> Void)?

    private static let probeLock = NSLock()
    private static var lastThumbnailMaxPixelSize = 0

    /// 测试用：最近一次显示位图解码请求的目标边长（像素）。
    /// 它等于显示尺寸而不是原图尺寸，才能证明没有整图解码。
    static var testingLastThumbnailMaxPixelSize: Int {
        probeLock.lock()
        defer { probeLock.unlock() }
        return lastThumbnailMaxPixelSize
    }

    /// 测试用：显示位图解码次数。隐藏贴图恢复后应为 0。
    static var testingDisplayDecodeCount: Int {
        probeLock.lock()
        defer { probeLock.unlock() }
        return displayDecodeCount
    }

    static func testingResetDisplayDecodeCount() {
        probeLock.lock()
        displayDecodeCount = 0
        lastThumbnailMaxPixelSize = 0
        probeLock.unlock()
    }

    private static var displayDecodeCount = 0

    init(
        image: CGImage,
        pointSize: CGSize,
        backingScale: CGFloat,
        originalFileURL: URL? = nil,
        plannedFileURL: URL? = nil
    ) {
        self.originalPixelSize = CGSize(width: image.width, height: image.height)
        self.originalFileURL = originalFileURL
        self.plannedFileURL = plannedFileURL ?? originalFileURL
        if originalFileURL == nil {
            originalImage = image
        }
        // 首帧必须立即可用。尺寸相等时直接引用原图；需要缩放时也同步重采样。
        // 之后的窗口缩放重建走 rebuildDisplay 的后台路径，不挡这次出现。
        rebuildDisplay(from: image, pointSize: pointSize, backingScale: backingScale)
    }

    /// 恢复路径：只读像素尺寸，不在主线程解码全分辨率原图。
    /// `prepareDisplay == false` 用于隐藏贴图：只保留元数据，首次显示再解码。
    init(
        fileURL: URL,
        pixelSize: CGSize,
        pointSize: CGSize,
        backingScale: CGFloat,
        prepareDisplay: Bool = true
    ) {
        self.originalPixelSize = pixelSize
        self.originalFileURL = fileURL
        self.plannedFileURL = fileURL
        if prepareDisplay {
            rebuildDisplay(pointSize: pointSize, backingScale: backingScale)
        }
    }

    func attachOriginalFile(_ url: URL) {
        originalFileURL = url
        originalImage = nil
    }

    /// 贴图文件没写成：撤掉尚未落盘的文件意向。贴图仍可显示，但不再被清单引用，
    /// 否则它会一直被算作「未保存文件」，退出误报、下次启动误报缺失。
    func discardPlannedFile(_ url: URL) {
        if plannedFileURL == url { plannedFileURL = nil }
        if originalFileURL == url { originalFileURL = nil }
    }

    /// 作废所有在途重建并释放显示位图。
    func releaseDisplay() {
        displayRequestID &+= 1
        displayImage = nil
        pendingResizeSize = nil
        offscreenFallbackImage = nil
        flushPendingResizeCompletions()
    }

    /// request 为 nil 时交付全部（隐藏作废、同步命中已有尺寸）。
    /// 指定代次时只交付那一次请求登记的 completion。
    private func flushPendingResizeCompletions(matching request: UInt64? = nil) {
        let pending: [(UInt64, () -> Void)]
        if let request {
            pending = pendingResizeCompletions.filter { $0.0 == request }
            pendingResizeCompletions.removeAll { $0.0 == request }
        } else {
            pending = pendingResizeCompletions
            pendingResizeCompletions = []
        }
        for item in pending { item.1() }
    }

    func rebuildDisplay(pointSize: CGSize, backingScale: CGFloat, completion: (() -> Void)? = nil) {
        let width = Self.pixelDimension(pointSize.width, scale: backingScale)
        let height = Self.pixelDimension(pointSize.height, scale: backingScale)
        if pendingResizeSize == CGSize(width: width, height: height) {
            // 同尺寸的重采样已经在途：不重复排队（整图缩放在 5K 上很贵）。
            // completion 登记到在途请求落地时交付，而不是现在立即调用。
            if let completion { pendingResizeCompletions.append((displayRequestID, completion)) }
            return
        }
        if let source = originalImage {
            if source.width == width, source.height == height {
                displayRequestID &+= 1
                pendingResizeSize = nil
                displayImage = source
                flushPendingResizeCompletions()
                completion?()
                return
            }
            // 内存原图整图重采样很贵（5K 约 30~80ms）：放后台，别卡住主线程
            displayRequestID &+= 1
            let request = displayRequestID
            pendingResizeSize = CGSize(width: width, height: height)
            scheduleResize(of: source, width: width, height: height, request: request, completion: completion)
            return
        }
        displayRequestID &+= 1
        let request = displayRequestID
        if let displayImage, displayImage.width == width, displayImage.height == height {
            pendingResizeSize = nil
            // 作废在途请求并命中已有显示位图时，也要交付先前去重登记的 completion
            flushPendingResizeCompletions()
            completion?()
            return
        }
        guard let url = originalFileURL else {
            pendingResizeSize = nil
            if let displayImage {
                rebuildDisplay(from: displayImage, pointSize: pointSize, backingScale: backingScale)
            }
            completion?()
            return
        }
        pendingResizeSize = CGSize(width: width, height: height)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let delay = Self.testingDecodeDelay
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let loaded = Self.decodeDisplayImage(url, width: width, height: height)
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }
                Self.testingBeforeApply?()
                guard self.displayRequestID == request else {
                    self.flushPendingResizeCompletions(matching: request)
                    completion?()
                    return
                }
                if let loaded {
                    self.displayImage = loaded
                }
                self.pendingResizeSize = nil
                self.flushPendingResizeCompletions(matching: request)
                completion?()
            }
        }
    }

    /// 离屏渲染兜底：显示位图还没就绪时，按旧路径同步重采样一份（原图 → 显示尺寸）。
    /// 只给离屏渲染用（快照 / 预览）：上屏时走中性灰占位，
    /// 那条路不能同步整图缩放（5K 要 30~80ms）。
    func offscreenDisplayImage(pointSize: CGSize, backingScale: CGFloat) -> CGImage? {
        if let displayImage { return displayImage }
        guard let source = originalImage else { return nil }
        let width = Self.pixelDimension(pointSize.width, scale: backingScale)
        let height = Self.pixelDimension(pointSize.height, scale: backingScale)
        if let cached = offscreenFallbackImage, cached.width == width, cached.height == height {
            return cached
        }
        let resized = Self.resized(source, width: width, height: height) ?? source
        offscreenFallbackImage = resized
        return resized
    }

    /// 后台整图重采样：缩放在后台队列完成，主线程回填显示位图。
    /// 代次不匹配（贴图已隐藏 / 已有更新的请求）就丢弃结果。
    private func scheduleResize(
        of source: CGImage,
        width: Int,
        height: Int,
        request: UInt64,
        completion: (() -> Void)? = nil
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let delay = Self.testingDecodeDelay
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let resized = Self.resized(source, width: width, height: height) ?? source
            DispatchQueue.main.async {
                guard let self else {
                    completion?()
                    return
                }
                Self.testingBeforeApply?()
                guard self.displayRequestID == request else {
                    self.flushPendingResizeCompletions(matching: request)
                    completion?()
                    return
                }
                self.displayImage = resized
                self.pendingResizeSize = nil
                self.flushPendingResizeCompletions(matching: request)
                self.onDisplayReady?()
                completion?()
            }
        }
    }

    func writeOriginal(to url: URL, completion: @escaping (Error?) -> Void) {
        ConfirmedWriteTracker.shared.begin()
        withOriginalImage { image in
            guard let image else {
                DispatchQueue.main.async {
                    ConfirmedWriteTracker.shared.end(failed: true)
                    completion(ImageExporter.ExportError.decodeFailed)
                }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try ImageExporter.write(image, to: url, jpegQuality: AppSettings.shared.jpegQuality)
                    DispatchQueue.main.async {
                        ConfirmedWriteTracker.shared.end()
                        completion(nil)
                    }
                } catch {
                    DispatchQueue.main.async {
                        ConfirmedWriteTracker.shared.end(failed: true)
                        completion(error)
                    }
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
        // 强持有自身：贴图先析构时延迟删除就永远触发不了，文件会残留到下次启动清扫
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let delay = Self.testingDecodeDelay
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let loaded = Self.decode(url)
            DispatchQueue.main.async { [self] in
                body(loaded)
                self.releaseOriginalAccess()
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
        // 保存和剪贴板可能在贴图文件删除后才读取像素。让 ImageIO 持有原始字节，
        // 不依赖稍后重新打开路径；可映射时也无需提前展开整张位图。
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// 显示位图直接按目标像素解出来：整图解码在 5K 截图上要几十 MB，
    /// 恢复多张贴图时内存尖峰明显。
    private static func decodeDisplayImage(_ url: URL, width: Int, height: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        probeLock.lock()
        displayDecodeCount += 1
        probeLock.unlock()
        guard let thumbnail = decodeThumbnail(source, maxPixel: max(width, height)) else {
            return nil
        }
        // 缩略图按原比例缩放，尺寸与目标不一致时再对齐到显示尺寸
        if thumbnail.width == width, thumbnail.height == height { return thumbnail }
        return resized(thumbnail, width: width, height: height) ?? thumbnail
    }

    /// 按目标边长解缩略图：目标边长写入测试探针，用来证明没有整图解码
    private static func decodeThumbnail(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        probeLock.lock()
        lastThumbnailMaxPixelSize = maxPixel
        probeLock.unlock()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = BitmapContext.make(width: width, height: height, colorSpace: colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
