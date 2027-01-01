import AppKit
import MyPasteCore
import UniformTypeIdentifiers

/// 保存路径已编码的落盘数据：历史库可直接复用同一份 PNG，避免整图二次编码
public struct EncodedCapture: Sendable {
    public let data: Data
    public let fileExtension: String

    public init(data: Data, fileExtension: String) {
        self.data = data
        self.fileExtension = fileExtension
    }
}

public struct CaptureResult {
    public let image: CGImage
    public let screen: NSScreen
    public let screenRect: CGRect
    public let scale: CGFloat
    public let createdAt: Date
    /// 已编码的落盘数据（保存路径填充）：与 image 同源，供历史库复用
    public var encoded: EncodedCapture?

    public init(
        image: CGImage,
        screen: NSScreen,
        screenRect: CGRect,
        scale: CGFloat,
        createdAt: Date = Date(),
        encoded: EncodedCapture? = nil
    ) {
        self.image = image
        self.screen = screen
        self.screenRect = screenRect
        self.scale = scale
        self.createdAt = createdAt
        self.encoded = encoded
    }

    /// 可直接作为历史库 PNG 复用的数据（仅 PNG 格式内容一致）。
    /// 除扩展名外再校验 PNG 文件签名：扩展名与内容不符的数据不能当作原图入库。
    public var reusablePNGData: Data? {
        guard let encoded, encoded.fileExtension.lowercased() == "png" else { return nil }
        guard encoded.data.starts(with: pngSignature) else { return nil }
        return encoded.data
    }
}

/// PNG 文件签名（8 字节）
private let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

/// 跨会话共享的导出代次：旧的后台合成不能覆盖更新一次复制 / 贴图。
public final class ExportGeneration: @unchecked Sendable {
    public static let shared = ExportGeneration()

    private let lock = NSLock()
    private var value: UInt64 = 0

    public init() {}

    @discardableResult
    public func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }

    public func isCurrent(_ token: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return token == value
    }

    /// 全屏复制、取色等同步写剪贴板也要推进代次，让在途的区域合成失效。
    @discardableResult
    public func claim() -> UInt64 { next() }
}

public final class CaptureSession {
    public struct Callbacks {
        public var onCopy: (CaptureResult) -> Void
        /// 仅复制到剪贴板：不写历史、不自动保存。
        public var onCopyOnly: (CaptureResult) -> Void
        public var onPin: (CaptureResult) -> Void
        public var onSaved: (CaptureResult, URL) -> Void
        /// 保存写盘失败：会话已结束，宿主必须在此复位自身状态（不能只依赖 onSaved/onCancel）
        public var onSaveFailed: (Error) -> Void
        public var onCancel: () -> Void
        public var onColorPicked: (String) -> Void
        /// 取字结果：写剪贴板与提示由宿主负责（会话本身不碰剪贴板）。
        public var onTextRecognized: (Result<[RecognizedLine], TextRecognition.Failure>) -> Void
        /// 会话已结束（覆盖层已关闭）：宿主必须在此立即释放会话引用。
        /// 写盘等异步收尾可能滞后于会话结束，引用不释放会让后续截图被"会话存在"的判断拦下
        public var onClosed: () -> Void

        public init(
            onCopy: @escaping (CaptureResult) -> Void,
            onCopyOnly: @escaping (CaptureResult) -> Void = { _ in },
            onPin: @escaping (CaptureResult) -> Void,
            onSaved: @escaping (CaptureResult, URL) -> Void,
            onSaveFailed: @escaping (Error) -> Void,
            onCancel: @escaping () -> Void,
            onColorPicked: @escaping (String) -> Void,
            onTextRecognized: @escaping (Result<[RecognizedLine], TextRecognition.Failure>) -> Void = { _ in },
            onClosed: @escaping () -> Void
        ) {
            self.onCopy = onCopy
            self.onCopyOnly = onCopyOnly
            self.onPin = onPin
            self.onSaved = onSaved
            self.onSaveFailed = onSaveFailed
            self.onCancel = onCancel
            self.onColorPicked = onColorPicked
            self.onTextRecognized = onTextRecognized
            self.onClosed = onClosed
        }
    }

    public let mode: CaptureInteractionMode
    private let capturedScreens: [CapturedScreen]
    private let callbacks: Callbacks
    private let previousApplication = NSWorkspace.shared.frontmostApplication

    private var windows: [OverlayWindow] = []
    private var canvases: [SelectionCanvasView] = []
    private weak var activeCanvas: SelectionCanvasView?
    private var resignObserver: NSObjectProtocol?
    private var isPresentingPanel = false
    private var isClosed = false
    private var savePanel: NSSavePanel?
    private let exportGeneration: ExportGeneration
    /// 取字交付前用来确认剪贴板没被外部写入动过
    private let pasteboardChangeCount: () -> Int
    /// 测试用：后台合成前额外等待，验证旧结果会被更新的导出丢弃
    static var testingComposeDelay: TimeInterval = 0

    public init(
        capturedScreens: [CapturedScreen],
        mode: CaptureInteractionMode,
        callbacks: Callbacks,
        exportGeneration: ExportGeneration = .shared,
        pasteboardChangeCount: @escaping () -> Int = { NSPasteboard.general.changeCount }
    ) {
        self.capturedScreens = capturedScreens
        self.mode = mode
        self.callbacks = callbacks
        self.exportGeneration = exportGeneration
        self.pasteboardChangeCount = pasteboardChangeCount
    }

    /// 测试用：不经过 start() 也能验证多画布之间的鼠标移动事件切换
    func addCanvasForTests(_ canvas: SelectionCanvasView) {
        canvases.append(canvas)
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }

    /// 覆盖层入场：只动窗口透明度。
    /// 内容图层淡入会透出不透明窗口的黑色背景。模型终态是完全不透明，调用前先把 alpha 设为 0。
    static func playOverlayAppearanceAnimation(_ window: NSWindow) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = UITheme.Motion.control
            context.timingFunction = UITheme.Motion.easeOut
            window.animator().alphaValue = 1
        }
    }

    public func start() {
        guard !isClosed, !capturedScreens.isEmpty else { return }

        for captured in capturedScreens {
            let window = OverlayWindow(
                contentRect: captured.screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: captured.screen
            )
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.acceptsMouseMovedEvents = false
            window.appearance = NSAppearance(named: .darkAqua)

            let container = NSView(frame: NSRect(origin: .zero, size: captured.frame.size))
            container.autoresizingMask = [.width, .height]
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor.black.cgColor

            let baseView = BaseImageView(frame: container.bounds)
            baseView.image = captured.image
            baseView.autoresizingMask = [.width, .height]
            container.addSubview(baseView)

            let canvas = SelectionCanvasView(captured: captured, mode: mode)
            canvas.session = self
            canvas.frame = container.bounds
            canvas.autoresizingMask = [.width, .height]
            container.addSubview(canvas)

            window.contentView = container

            windows.append(window)
            canvases.append(canvas)
        }

        NSApp.activate()
        for window in windows {
            // 淡窗口透明度，不淡内容图层。窗口是不透明黑底，
            // 内容图层从 0 淡到 1 会先黑一下再露出截图。
            // 退出不加淡出：close() 必须同步完成。
            window.alphaValue = 0
            window.orderFrontRegardless()
            Self.playOverlayAppearanceAnimation(window)
        }
        let mousePoint = NSEvent.mouseLocation
        let initial = canvases.first(where: { $0.captured.screen.frame.contains(mousePoint) }) ?? canvases.first
        if let initial, let window = initial.window {
            activeCanvas = initial
            applyMouseMovedEvents(active: initial)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(initial)
            initial.updatePointerFromSystem()
        }
        NSCursor.crosshair.set()

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, !self.isClosed, !self.isPresentingPanel else { return }
            self.cancel()
        }
    }

    public func activate(canvas: SelectionCanvasView) {
        guard !isClosed else { return }
        activeCanvas = canvas
        applyMouseMovedEvents(active: canvas)
        guard let window = canvas.window else { return }
        if !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            // 程序化创建的覆盖窗没有 initialFirstResponder：不显式指定，键盘事件不会进入画布
            window.makeFirstResponder(canvas)
        }
        // 跨屏时第一帧 mouseMoved 可能还没到，按系统指针补一次，避免光标残影或空白
        canvas.updatePointerFromSystem()
    }

    private func applyMouseMovedEvents(active: SelectionCanvasView) {
        for canvas in canvases {
            canvas.window?.acceptsMouseMovedEvents = (canvas === active)
        }
        // 测试里画布可能尚未登记，仍要打开当前窗口
        active.window?.acceptsMouseMovedEvents = true
    }

    public func claimClipboardWrite() {
        exportGeneration.claim()
    }

    public func canvasRequestCopy(_ canvas: SelectionCanvasView) {
        finishExport(from: canvas, then: callbacks.onCopy, joinsClipboardGeneration: true)
    }

    public func canvasRequestCopyOnly(_ canvas: SelectionCanvasView) {
        finishExport(from: canvas, then: callbacks.onCopyOnly, joinsClipboardGeneration: true)
    }

    public func canvasRequestPin(_ canvas: SelectionCanvasView) {
        finishExport(from: canvas, then: callbacks.onPin, joinsClipboardGeneration: false)
    }

    /// 取字：与复制同一份合成图（含标注），会话保持打开——取字不结束截图。
    public func canvasRequestExtractText(_ canvas: SelectionCanvasView) {
        guard !isClosed else { return }
        guard let export = snapshotExport(from: canvas) else {
            canvas.showToast("合成截图失败，请调整选区后重试")
            return
        }
        // 与复制共用剪贴板代次：更新的写入会让在途识别结果作废
        let token = exportGeneration.next()
        let generation = exportGeneration
        // 冷启动识别可达数十秒：期间用户自己复制的内容不能被回写覆盖
        let changeCountAtStart = pasteboardChangeCount()
        // 常驻提示按 token 认领：首次识别要编译模型（实测 27s），定时消失会让界面看着像卡死
        canvas.showToast("正在识别文字…", duration: nil, owner: token)
        Self.composeQueue.async { [weak canvas] in
            if Self.testingComposeDelay > 0 {
                Thread.sleep(forTimeInterval: Self.testingComposeDelay)
            }
            guard let image = ImageComposer.compose(
                baseImage: export.baseImage,
                selectionRect: export.selection,
                screenScale: export.scale,
                annotations: export.annotations
            ) else {
                DispatchQueue.main.async {
                    canvas?.dismissToast(owner: token)
                    guard !self.isClosed, generation.isCurrent(token) else { return }
                    self.callbacks.onTextRecognized(.failure(.visionFailed("合成截图失败")))
                }
                return
            }
            TextExtraction.recognize(image) { result in
                // 每条终止路径都撤自己的提示（含过期）：按 token 认领，撤不掉更新的那次取字的
                canvas?.dismissToast(owner: token)
                // 会话已结束（用户按了 Esc）、已被更新的写入取代、或剪贴板被外部改过：都不写剪贴板
                guard !self.isClosed,
                      generation.isCurrent(token),
                      self.pasteboardChangeCount() == changeCountAtStart else { return }
                self.callbacks.onTextRecognized(result)
            }
        }
    }

    public func canvasRequestSave(_ canvas: SelectionCanvasView) {
        guard !isClosed, !isPresentingPanel, let window = canvas.window else { return }
        guard let export = snapshotExport(from: canvas) else {
            canvas.showToast("合成截图失败，请调整选区后重试")
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = ImageExporter.displayFileName(
            fileExtension: AppSettings.shared.saveFormat.fileExtension
        )
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = false
        panel.title = "保存截图"
        panel.prompt = "保存"
        let directory = AppSettings.shared.saveDirectory
        try? SecureFileWriter.ensureDirectory(at: directory)
        panel.directoryURL = directory

        savePanel = panel
        isPresentingPanel = true
        // 闭包强捕获 panel：实测 NSSavePanel 在 sheet 结束后会释放 completionHandler，
        // panel → handler → panel 不构成保留环（v1.3 台账曾误判，已更正）。
        // 强捕获是必要的：会话若在 sheet 期间提前关闭，savePanel 会被置空，
        // 此时只有闭包里的 panel 还能给出 URL，否则保存会静默失效。
        panel.beginSheetModal(for: window) { [weak self, weak canvas, weak window] response in
            guard let self else { return }
            self.isPresentingPanel = false
            guard let canvas, let window else {
                self.savePanel = nil
                return
            }
            if response == .OK, let url = panel.url {
                // 先结束会话再合成/写盘：面板只需要选区快照，不必先在主线程合成整图
                let callbacks = self.callbacks
                let jpegQuality = AppSettings.shared.jpegQuality
                ConfirmedWriteTracker.shared.begin()
                self.close()
                Self.composeQueue.async {
                    guard let image = ImageComposer.compose(
                        baseImage: export.baseImage,
                        selectionRect: export.selection,
                        screenScale: export.scale,
                        annotations: export.annotations
                    ) else {
                        DispatchQueue.main.async {
                            ConfirmedWriteTracker.shared.end(failed: true)
                            callbacks.onSaveFailed(ImageExporter.ExportError.composeFailed)
                        }
                        return
                    }
                    do {
                        // write 返回已编码数据：历史库复用同一份 PNG，不再二次编码整图
                        let data = try ImageExporter.write(image, to: url, jpegQuality: jpegQuality)
                        DispatchQueue.main.async {
                            ConfirmedWriteTracker.shared.end()
                            var saved = CaptureResult(
                                image: image,
                                screen: export.screen,
                                screenRect: export.screenRect,
                                scale: export.scale
                            )
                            saved.encoded = EncodedCapture(data: data, fileExtension: url.pathExtension)
                            callbacks.onSaved(saved, url)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            ConfirmedWriteTracker.shared.end(failed: true)
                            callbacks.onSaveFailed(error)
                        }
                    }
                }
            } else {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(canvas)
            }
            self.savePanel = nil
        }
    }

    public func canvas(_ canvas: SelectionCanvasView, didPickColor hex: String) {
        guard !isClosed else { return }
        close()
        callbacks.onColorPicked(hex)
    }

    public func cancel() {
        guard !isClosed else { return }
        close()
        callbacks.onCancel()
    }

    /// 有标注的合成会分配整张选区位图，放到串行后台队列，避免挡住覆盖窗关闭；
    /// 同时不与预览共用调用线程，降低和主线程 CIContext 抢用的窗口。
    private static let composeQueue = DispatchQueue(label: "com.mypaste.compose", qos: .userInitiated)

    private struct ExportSnapshot {
        let baseImage: CGImage
        let selection: CGRect
        let annotations: [Annotation]
        let screen: NSScreen
        let screenRect: CGRect
        let scale: CGFloat
    }

    private func snapshotExport(from canvas: SelectionCanvasView) -> ExportSnapshot? {
        guard let prepared = canvas.prepareForExport() else { return nil }
        let screen = canvas.captured.screen
        let cocoaRect = CGRect(
            x: screen.frame.minX + prepared.selection.minX,
            y: screen.frame.maxY - prepared.selection.maxY,
            width: prepared.selection.width,
            height: prepared.selection.height
        )
        return ExportSnapshot(
            baseImage: canvas.captured.image,
            selection: prepared.selection,
            annotations: prepared.annotations,
            screen: screen,
            screenRect: cocoaRect,
            scale: canvas.captured.scale
        )
    }

    private func finishExport(
        from canvas: SelectionCanvasView,
        then deliver: @escaping (CaptureResult) -> Void,
        joinsClipboardGeneration: Bool
    ) {
        guard !isClosed else { return }
        guard let export = snapshotExport(from: canvas) else {
            canvas.showToast("合成截图失败，请调整选区后重试")
            return
        }
        let token = joinsClipboardGeneration ? exportGeneration.next() : nil
        let generation = exportGeneration
        if export.annotations.isEmpty {
            guard let result = Self.makeResult(from: export) else {
                canvas.showToast("合成截图失败，请调整选区后重试")
                return
            }
            close()
            if let token, !generation.isCurrent(token) { return }
            deliver(result)
            return
        }
        // close() 会释放画布；合成只使用上面拍下的图像和标注，回调里不能再碰 canvas
        // 贴图合成 → PNG 编码 → 文件写入在主线程交接，下一阶段登记后才能结束上一阶段。
        if !joinsClipboardGeneration { ConfirmedWriteTracker.shared.begin() }
        close()
        Self.composeQueue.async {
            if Self.testingComposeDelay > 0 {
                Thread.sleep(forTimeInterval: Self.testingComposeDelay)
            }
            let image = ImageComposer.compose(
                baseImage: export.baseImage,
                selectionRect: export.selection,
                screenScale: export.scale,
                annotations: export.annotations
            )
            DispatchQueue.main.async {
                defer {
                    if !joinsClipboardGeneration { ConfirmedWriteTracker.shared.end(failed: image == nil) }
                }
                // 复制可被更新的剪贴板写入取消；贴图交付不走剪贴板代次
                if let token, !generation.isCurrent(token) { return }
                // CaptureResult 持有 NSScreen，在主线程组装
                guard let image else {
                    AppNotice.show(
                        title: "合成截图失败",
                        detail: "请重新截图后再试。",
                        duration: 2.5,
                        dedupe: false
                    )
                    return
                }
                deliver(CaptureResult(
                    image: image,
                    screen: export.screen,
                    screenRect: export.screenRect,
                    scale: export.scale
                ))
            }
        }
    }

    private static func makeResult(from export: ExportSnapshot) -> CaptureResult? {
        guard let image = ImageComposer.compose(
            baseImage: export.baseImage,
            selectionRect: export.selection,
            screenScale: export.scale,
            annotations: export.annotations
        ) else { return nil }
        return CaptureResult(
            image: image,
            screen: export.screen,
            screenRect: export.screenRect,
            scale: export.scale
        )
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        // 只有真正显示过覆盖窗才需要把焦点还给原应用
        let hadOverlay = !windows.isEmpty
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        for canvas in canvases {
            canvas.stopEditing()
            canvas.session = nil
        }
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        canvases.removeAll()
        activeCanvas = nil
        savePanel = nil

        if hadOverlay,
           let previousApplication,
           previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            NSApp.yieldActivation(to: previousApplication)
        }
        // 宿主会在此释放对会话的引用；自持一份，避免 close() 执行期间会话被提前释放
        withExtendedLifetime(self) {
            callbacks.onClosed()
        }
    }
}
