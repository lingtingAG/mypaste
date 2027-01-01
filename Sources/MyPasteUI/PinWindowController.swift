import AppKit
import MyPasteCore
import UniformTypeIdentifiers

private enum PinCorner {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

private enum PinDragState {
    case none
    case moving(initialMouse: CGPoint, initialOrigin: CGPoint)
    case resizing(corner: PinCorner, initialMouse: CGPoint, initialFrame: CGRect)
}

private let pinMaxWidth: CGFloat = 8000

private final class PinWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// internal：回归测试需要读取右键菜单项（隐藏 / 删除 的区分）
final class PinContentView: NSView {
    let backing: PinImageBacking
    var originalText: String?
    var onClose: (() -> Void)?
    var onHide: (() -> Void)?
    weak var controller: PinWindowController?

    private var isHovering = false
    private var dragState: PinDragState = .none
    private var trackingAreaRef: NSTrackingArea?
    /// HUD 文案：画在已隐藏的视图上等于没有反馈
    private(set) var hudText: String? {
        didSet { syncHUDOverlay() }
    }
    private var hudOwner: UInt64?
    private var hudWorkItem: DispatchWorkItem?
    // 连续缩放期间不重绘整图，由 WindowServer 拉伸已有 backing store
    fileprivate var isInteractivelyResizing = false
    private var highQualityRedraw: DispatchWorkItem?
    private(set) var alwaysOnTop = true
    /// 动画过渡期间记录目标不透明度，避免持久化写入过渡中间值
    private(set) var targetAlpha: CGFloat?
    /// 隐藏贴图的可见反馈：默认走应用级提示条，测试可替换
    var hideFeedback: ((String, String) -> Void)?

    private let handleSize: CGFloat = 7
    private let handleHitSlop: CGFloat = 9
    private let hudOverlayView = PinHUDOverlayView()
    private var hudPanel: NSView?
    private var hudMaterialMounted: Bool?
    private var hudSettingsObserver: NSObjectProtocol?
    private var hudAccessibilityObserver: NSObjectProtocol?

    init(backing: PinImageBacking, originalText: String?) {
        self.backing = backing
        self.originalText = originalText
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = UITheme.pinCornerRadius
        layer?.masksToBounds = false
        hudSettingsObserver = NotificationCenter.default.addObserver(
            forName: .myPasteSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHUDMaterial()
        }
        hudAccessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHUDMaterial()
        }
        refreshHUDMaterial()
        // 后台重采样完成后位图才可用：收到通知就重画（回调在主线程）
        backing.onDisplayReady = { [weak self] in
            self?.needsDisplay = true
        }
        if backing.currentDisplayImage != nil {
            needsDisplay = true
        }
        hideFeedback = { title, detail in
            AppNotice.show(title: title, detail: detail, duration: 2.5, dedupe: false)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    deinit {
        if let hudSettingsObserver {
            NotificationCenter.default.removeObserver(hudSettingsObserver)
        }
        if let hudAccessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(hudAccessibilityObserver)
        }
    }

    override func layout() {
        super.layout()
        syncHUDOverlay()
    }

    static func hudOverlayRect(for text: String, in size: CGSize) -> CGRect {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        return CGRect(
            x: (size.width - textSize.width - 22) / 2,
            y: size.height - 34,
            width: textSize.width + 22,
            height: 24
        )
    }

    private func refreshHUDMaterial() {
        let useMaterial = Material.usesGlass
        if hudMaterialMounted == useMaterial, hudPanel != nil {
            syncHUDOverlay()
            return
        }
        hudPanel?.removeFromSuperview()
        let panel = Material.panel(
            content: hudOverlayView,
            cornerRadius: UITheme.pinHUDCornerRadius,
            usesMaterial: useMaterial,
            blendingMode: .withinWindow,
            drawsShadow: false,
            passesMouseThrough: true
        )
        hudPanel = panel
        hudMaterialMounted = useMaterial
        addSubview(panel)
        syncHUDOverlay()
    }

    private func syncHUDOverlay() {
        guard let panel = hudPanel else { return }
        guard let hudText else {
            if !panel.isHidden { panel.isHidden = true }
            return
        }
        hudOverlayView.text = hudText
        let rect = Self.hudOverlayRect(for: hudText, in: bounds.size)
        if !panel.frame.equalTo(rect) {
            panel.frame = rect
        }
        if panel.isHidden { panel.isHidden = false }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(
            on: self,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: UITheme.pinCornerRadius, yRadius: UITheme.pinCornerRadius)
        let display = backing.currentDisplayImage
        // 未上屏的离屏渲染（快照 / 预览）：后台重采样还没回来，按旧路径同步重采样一份，
        // 结果与上屏终态一致；已上屏时用中性灰占位，避免主线程同步整图缩放
        let offscreenFallback = display == nil && window?.isVisible != true
            ? backing.offscreenDisplayImage(
                pointSize: bounds.size,
                backingScale: window?.backingScaleFactor ?? 2
            )
            : nil
        if display == nil, offscreenFallback == nil {
            // 显示位图还在后台重采样：中性灰占位，看起来像"图像加载中"而不是"渲染出错"
            NSColor(calibratedWhite: 0.18, alpha: 1).setFill()
        } else {
            NSColor.black.setFill()
        }
        path.fill()
        context.saveGState()
        path.addClip()
        context.interpolationQuality = isInteractivelyResizing ? .none : .high
        if let display {
            AnnotationRenderer.drawImageTopLeft(display, in: bounds, in: context)
        } else if let offscreenFallback {
            AnnotationRenderer.drawImageTopLeft(offscreenFallback, in: bounds, in: context)
        }
        context.restoreGState()

        NSColor.white.withAlphaComponent(isHovering ? 0.55 : 0.22).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: UITheme.pinCornerRadius, yRadius: UITheme.pinCornerRadius)
        border.lineWidth = 1
        border.stroke()

        if isHovering {
            for rect in cornerRects().values {
                let handlePath = NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5)
                NSColor.white.setFill()
                handlePath.fill()
                NSColor.black.withAlphaComponent(0.4).setStroke()
                handlePath.lineWidth = 1
                handlePath.stroke()
            }
        }

    }

    /// 贴图出现：轻微上移 + 淡入。模型终态先设好，动画只负责过程表现。
    /// 只动 opacity / transform，不碰 borderWidth（不可 GPU 合成，会触发布局）。
    func playAppearAnimation() {
        guard let layer else { return }
        layer.opacity = 1
        UITheme.Motion.fadeIn(layer, duration: UITheme.Motion.panel, distance: 8)
    }

    /// 拖拽 / 滚轮连续缩放时只改窗口 frame：`display: false` 跳过立即绘制，
    /// `layerContentsRedrawPolicy = .never` 阻止 AppKit 在 resize 时标脏重绘 layer contents
    /// （默认 `.duringViewResize` 仍会在下一 runloop 触发 draw）。
    /// 停止 120ms 或松手后恢复策略并补一次 `.high` 高质量重绘，静止画面不失真。
    fileprivate func setInteractiveFrame(_ frame: CGRect) {
        isInteractivelyResizing = true
        layerContentsRedrawPolicy = .never
        window?.setFrame(frame, display: false)
        highQualityRedraw?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.finishInteractiveResize()
        }
        highQualityRedraw = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func finishInteractiveResize() {
        highQualityRedraw?.cancel()
        highQualityRedraw = nil
        isInteractivelyResizing = false
        layerContentsRedrawPolicy = .duringViewResize
        guard window?.isVisible != false else { return }
        rebuildDisplayForCurrentWindow()
    }

    fileprivate func rebuildDisplayForCurrentWindow() {
        let scale = window?.backingScaleFactor ?? 2
        backing.rebuildDisplay(pointSize: bounds.size, backingScale: scale) { [weak self] in
            self?.needsDisplay = true
        }
    }

    fileprivate func cancelPendingDisplayWork() {
        highQualityRedraw?.cancel()
        highQualityRedraw = nil
        isInteractivelyResizing = false
        backing.releaseDisplay()
    }

    private func applySettledFrame(_ frame: CGRect) {
        window?.setFrame(frame, display: false)
        rebuildDisplayForCurrentWindow()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        if event.clickCount >= 2 {
            closePin()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let mouse = NSEvent.mouseLocation
        if let corner = cornerHit(point), let frame = window?.frame {
            dragState = .resizing(corner: corner, initialMouse: mouse, initialFrame: frame)
        } else if let frame = window?.frame {
            dragState = .moving(initialMouse: mouse, initialOrigin: frame.origin)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        switch dragState {
        case let .moving(initialMouse, initialOrigin):
            let origin = CGPoint(
                x: initialOrigin.x + (mouse.x - initialMouse.x),
                y: initialOrigin.y + (mouse.y - initialMouse.y)
            )
            window?.setFrameOrigin(origin)

        case let .resizing(corner, initialMouse, initialFrame):
            let aspect = max(0.05, initialFrame.width / max(1, initialFrame.height))
            let dx = mouse.x - initialMouse.x
            let dy = mouse.y - initialMouse.y
            let horizontalDelta: CGFloat = (corner == .topRight || corner == .bottomRight) ? dx : -dx
            let verticalDelta: CGFloat = (corner == .topLeft || corner == .topRight) ? dy * aspect : -dy * aspect
            let useHorizontal = abs(horizontalDelta) >= abs(verticalDelta)
            let targetWidth = initialFrame.width + (useHorizontal ? horizontalDelta : verticalDelta)
            let size = clampedResizeSize(width: targetWidth, aspect: aspect)
            let newWidth = size.width
            let newHeight = size.height

            var origin = initialFrame.origin
            switch corner {
            case .bottomRight:
                origin = CGPoint(x: initialFrame.minX, y: initialFrame.maxY - newHeight)
            case .bottomLeft:
                origin = CGPoint(x: initialFrame.maxX - newWidth, y: initialFrame.maxY - newHeight)
            case .topRight:
                origin = CGPoint(x: initialFrame.minX, y: initialFrame.minY)
            case .topLeft:
                origin = CGPoint(x: initialFrame.maxX - newWidth, y: initialFrame.minY)
            }
            setInteractiveFrame(CGRect(x: origin.x, y: origin.y, width: newWidth, height: newHeight))

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragState = .none
        if isInteractivelyResizing { finishInteractiveResize() }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let window else { return }
        if event.modifierFlags.contains(.option) {
            let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.05)
            let newAlpha = min(1, max(0.15, window.alphaValue + step))
            targetAlpha = newAlpha
            window.alphaValue = newAlpha
            flash("不透明度 \(Int((newAlpha * 100).rounded()))%")
            if let controller { controller.onGeometryChanged?(controller) }
            return
        }

        let raw = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.012 : 0.08)
        let factor = min(1.35, max(0.7, exp(raw)))
        let frame = window.frame
        let mouse = NSEvent.mouseLocation
        let anchorX = (mouse.x - frame.minX) / max(1, frame.width)
        let anchorY = (mouse.y - frame.minY) / max(1, frame.height)
        let aspect = max(0.05, frame.width / max(1, frame.height))
        let size = clampedResizeSize(width: frame.width * factor, aspect: aspect)
        let origin = CGPoint(
            x: mouse.x - anchorX * size.width,
            y: mouse.y - anchorY * size.height
        )
        setInteractiveFrame(CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height))
    }

    /// 拖角缩放与滚轮缩放共用的钳位：宽度限制在 [40, pinMaxWidth]，高度按当前宽高比推导。
    private func clampedResizeSize(width: CGFloat, aspect: CGFloat) -> CGSize {
        let newWidth = min(max(40, width), pinMaxWidth)
        return CGSize(width: newWidth, height: newWidth / aspect)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let menu = makeContextMenu()
        let point = convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: point, in: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            // Esc：收起贴图（可从菜单栏恢复），不误删
            hidePin()
            return
        }
        if event.keyCode == 51 {
            deletePin()
            return
        }
        if event.modifierFlags.contains(.command) {
            switch (event.charactersIgnoringModifiers ?? "").lowercased() {
            case "c":
                copyForUser()
                return
            case "s":
                saveImage()
                return
            case "w":
                deletePin()
                return
            default:
                break
            }
        }
        if [123, 124, 125, 126].contains(Int(event.keyCode)) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var origin = window?.frame.origin ?? .zero
            switch event.keyCode {
            case 123: origin.x -= step
            case 124: origin.x += step
            case 125: origin.y -= step
            case 126: origin.y += step
            default: break
            }
            window?.setFrameOrigin(origin)
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - Cursor / corners

    private func cornerRects() -> [PinCorner: CGRect] {
        let size = handleSize
        return [
            .topLeft: CGRect(x: 1, y: 1, width: size, height: size),
            .topRight: CGRect(x: bounds.width - size - 1, y: 1, width: size, height: size),
            .bottomLeft: CGRect(x: 1, y: bounds.height - size - 1, width: size, height: size),
            .bottomRight: CGRect(x: bounds.width - size - 1, y: bounds.height - size - 1, width: size, height: size),
        ]
    }

    private func cornerHit(_ point: CGPoint) -> PinCorner? {
        for (corner, rect) in cornerRects() {
            if rect.insetBy(dx: -handleHitSlop, dy: -handleHitSlop).contains(point) {
                return corner
            }
        }
        return nil
    }

    private func updateCursor(at point: CGPoint) {
        if cornerHit(point) != nil {
            NSCursor.crosshair.set()
        } else {
            NSCursor.openHand.set()
        }
    }

    // MARK: - Actions

    /// 贴图右键菜单（internal 便于回归测试断言菜单项）
    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        let copy = NSMenuItem(title: originalText == nil ? "复制图片" : "复制文本", action: #selector(copyForUser), keyEquivalent: "c")
        copy.target = self
        menu.addItem(copy)
        if originalText != nil {
            let copyImage = NSMenuItem(title: "复制图片", action: #selector(copyImageOnly), keyEquivalent: "")
            copyImage.target = self
            menu.addItem(copyImage)
        }
        let save = NSMenuItem(title: "保存图片…", action: #selector(saveImage), keyEquivalent: "s")
        save.target = self
        menu.addItem(save)
        let extract = NSMenuItem(title: "提取文字", action: #selector(extractText), keyEquivalent: "")
        extract.target = self
        menu.addItem(extract)
        menu.addItem(.separator())

        let zoomMenu = NSMenu()
        let actualSize = NSMenuItem(title: "实际大小", action: #selector(resetZoom), keyEquivalent: "")
        actualSize.target = self
        zoomMenu.addItem(actualSize)
        for percent in [50, 200] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(zoomPercent(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            zoomMenu.addItem(item)
        }
        let fit = NSMenuItem(title: "适应屏幕", action: #selector(fitToScreen), keyEquivalent: "")
        fit.target = self
        zoomMenu.addItem(fit)
        let zoomItem = NSMenuItem(title: "缩放", action: nil, keyEquivalent: "")
        zoomItem.submenu = zoomMenu
        menu.addItem(zoomItem)

        let opacityMenu = NSMenu()
        for percent in [100, 80, 60, 40, 20] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            item.state = abs((window?.alphaValue ?? 1) * 100 - CGFloat(percent)) < 1 ? .on : .off
            opacityMenu.addItem(item)
        }
        let opacityItem = NSMenuItem(title: "不透明度", action: nil, keyEquivalent: "")
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)

        let onTop = NSMenuItem(title: "始终置顶", action: #selector(toggleAlwaysOnTop), keyEquivalent: "")
        onTop.target = self
        onTop.state = alwaysOnTop ? .on : .off
        menu.addItem(onTop)
        menu.addItem(.separator())

        let info = NSMenuItem(
            title: "\(backing.originalPixelWidth) × \(backing.originalPixelHeight) px",
            action: nil,
            keyEquivalent: ""
        )
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())

        // 隐藏与删除是两件事：隐藏只是收起来，可从菜单栏「显示全部贴图」恢复；
        // 删除是彻底移除该贴图，不可恢复
        // 键位必须与 keyDown 实际处理的分支一致：隐藏只认 Esc（不占 ⌘H，那是系统的「隐藏应用」），
        // 删除认 ⌘W 与裸 Delete，菜单只公布 ⌘W，裸 Delete 写在 tooltip 里
        let hide = NSMenuItem(
            title: "隐藏贴图（可从菜单栏恢复）",
            action: #selector(hidePin),
            keyEquivalent: ""
        )
        hide.target = self
        hide.toolTip = "暂时收起这张贴图，之后可从菜单栏「显示全部贴图」恢复；也可按 Esc"
        menu.addItem(hide)
        let delete = NSMenuItem(
            title: "删除贴图",
            action: #selector(deletePin),
            keyEquivalent: "w"
        )
        delete.keyEquivalentModifierMask = [.command]
        delete.target = self
        delete.toolTip = "彻底移除这张贴图（会先确认），无法恢复；也可按 Delete"
        menu.addItem(delete)
        return menu
    }

    /// 删除贴图：先确认，再关闭窗口并从贴图板移除，不可恢复（与「隐藏贴图」不同）
    @objc func deletePin() {
        // 确认不通过就什么都不删：窗口、清单、文件都保持原样
        guard controller?.confirmDelete() == true else { return }
        closePin()
    }

    @objc func copy(_ sender: Any?) {
        copyForUser()
    }

    @objc func copyForUser() {
        if let originalText {
            ExportGeneration.shared.claim()
            PasteboardWriter.writeText(originalText)
            flash("已复制文本")
            playSound()
            return
        }
        copyOriginalImage()
    }

    @objc private func copyImageOnly() {
        copyOriginalImage()
    }

    /// 取字：识别在后台串行队列，写剪贴板前比对代次（与复制原图同一条规则）。
    @objc func extractText() {
        let token = ExportGeneration.shared.claim()
        flash("正在识别文字…", duration: nil, owner: token)
        backing.withOriginalImage { [weak self] image in
            // 每条终止路径都撤自己的提示：过期也要撤，否则别的贴图 claim 代次后会留下永久 HUD
            guard ExportGeneration.shared.isCurrent(token) else {
                self?.dismissFlash(owner: token)
                return
            }
            guard let image else {
                self?.dismissFlash(owner: token)
                AppNotice.show(title: "文字识别失败", detail: "贴图原图不可用", duration: 2.5, dedupe: false)
                return
            }
            TextExtraction.recognize(image) { result in
                self?.dismissFlash(owner: token)
                guard ExportGeneration.shared.isCurrent(token) else { return }
                TextExtraction.deliver(result, to: .general)
            }
        }
    }

    private func copyOriginalImage() {
        let token = ExportGeneration.shared.claim()
        let backing = self.backing
        backing.withOriginalImage { [weak self] image in
            guard ExportGeneration.shared.isCurrent(token) else { return }
            guard let image else {
                if let self {
                    self.flash("复制失败")
                } else {
                    AppNotice.show(title: "复制失败", duration: 2, dedupe: false)
                }
                return
            }
            PasteboardWriter.writeImage(image)
            if let self {
                self.flash("已复制图片")
                self.playSound()
            } else {
                AppNotice.show(title: "已复制图片", duration: 1.8, dedupe: false)
            }
        }
    }

    @objc func saveImage() {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = ImageExporter.displayFileName(
            fileExtension: AppSettings.shared.saveFormat.fileExtension
        )
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.directoryURL = AppSettings.shared.saveDirectory
        try? SecureFileWriter.ensureDirectory(
            at: AppSettings.shared.saveDirectory
        )
        NSApp.activate()
        // 面板确认后只依赖 backing，窗口随后关闭也不能取消已确认的保存
        let backing = self.backing
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            backing.writeOriginal(to: url) { [weak self] error in
                if let error {
                    Self.presentSaveError(error, window: self?.window)
                } else if let self, self.window?.isVisible == true {
                    self.flash("已保存")
                    self.playSound()
                } else {
                    AppNotice.show(title: "已保存", detail: url.lastPathComponent, duration: 1.8, dedupe: false)
                }
            }
            self?.window?.makeKey()
            if let self {
                self.window?.makeFirstResponder(self)
            }
        }
    }

    // 写盘期间贴图窗口可能已关闭：挂不可见窗口的 sheet 等于静默失败，退回独立弹窗
    private static func presentSaveError(_ error: Error, window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "保存失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        if let window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func resetZoom() {
        guard let window else { return }
        guard let controller else { return }
        let size = controller.initialDisplaySize
        applySettledFrame(CGRect(origin: window.frame.origin, size: size))
    }

    @objc private func zoomPercent(_ sender: NSMenuItem) {
        guard let window, let controller else { return }
        let initial = controller.initialDisplaySize
        // 与拖拽/滚轮路径一致，百分比缩放同样受宽度上限约束
        let factor = min(CGFloat(sender.tag) / 100, pinMaxWidth / max(1, initial.width))
        let size = CGSize(width: initial.width * factor, height: initial.height * factor)
        var frame = CGRect(origin: window.frame.origin, size: size)
        frame.origin.y = window.frame.maxY - size.height
        applySettledFrame(frame)
    }

    @objc private func fitToScreen() {
        guard let window else { return }
        guard let screen = window.screen ?? NSScreen.main else { return }
        let available = screen.visibleFrame.insetBy(dx: 40, dy: 40)
        let aspect = window.frame.width / max(1, window.frame.height)
        var width = available.width
        var height = width / aspect
        if height > available.height {
            height = available.height
            width = height * aspect
        }
        let origin = CGPoint(
            x: available.midX - width / 2,
            y: available.midY - height / 2
        )
        applySettledFrame(CGRect(x: origin.x, y: origin.y, width: width, height: height))
    }

    /// 右键菜单设置不透明度：离散跳变走一段过渡（internal 便于回归测试断言终态）
    @objc func setOpacity(_ sender: NSMenuItem) {
        let target = CGFloat(sender.tag) / 100
        targetAlpha = target
        if let window {
            // 窗口级透明度过渡用 animator：NSWindow.alphaValue 与 layer.opacity 是两套
            NSAnimationContext.runAnimationGroup { context in
                context.duration = UITheme.Motion.micro
                context.timingFunction = UITheme.Motion.easeOut
                window.animator().alphaValue = target
            }
        }
        flash("不透明度 \(sender.tag)%")
        if let controller { controller.onGeometryChanged?(controller) }
    }

    @objc private func toggleAlwaysOnTop() {
        alwaysOnTop.toggle()
        window?.level = alwaysOnTop ? .floating : .normal
        flash(alwaysOnTop ? "已置顶" : "已取消置顶")
        if let controller { controller.onGeometryChanged?(controller) }
    }

    @objc func hidePin() {
        // 窗口随即 orderOut，画在视图上的 HUD 用户看不到：反馈走应用级提示条
        hideFeedback?("贴图已隐藏", "可从菜单栏「显示全部贴图」恢复。")
        onHide?()
    }

    @objc func closePin() {
        dragState = .none
        if let onClose {
            onClose()
        } else {
            controller?.closePin()
        }
    }

    /// `duration` 传 nil 表示常驻，必须由 `dismissFlash(owner:)` 撤掉（取字冷启动可达 27s）。
    func flash(_ message: String, duration: TimeInterval? = 1.3, owner: UInt64? = nil) {
        hudText = message
        hudOwner = owner
        needsDisplay = true
        hudWorkItem?.cancel()
        hudWorkItem = nil
        guard let duration else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.hudText = nil
            self?.hudOwner = nil
            self?.needsDisplay = true
        }
        hudWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// 只撤掉仍归 `owner` 的那条提示：文案相同分不清「更新的那次取字还占着」和「它其实是我的」，
    /// 过期路径一旦不撤就会永久残留。
    func dismissFlash(owner: UInt64) {
        guard hudOwner == owner else { return }
        hudWorkItem?.cancel()
        hudWorkItem = nil
        hudText = nil
        hudOwner = nil
        needsDisplay = true
    }

    private func playSound() {
        guard AppSettings.shared.playSound else { return }
        NSSound(named: "Tink")?.play()
    }

    func writeOriginal(to url: URL, completion: @escaping (Error?) -> Void) {
        backing.writeOriginal(to: url, completion: completion)
    }

    func updateAlwaysOnTop(_ value: Bool) {
        alwaysOnTop = value
        window?.level = value ? .floating : .normal
    }
}

public final class PinWindowController: NSWindowController, NSWindowDelegate {
    public let initialDisplaySize: CGSize
    public let originalText: String?
    let persistenceID: UUID
    var ownedFileURL: URL? { content.backing.ownedFileURL }
    /// 贴图文件的最终落点：清单先写，文件内容随后落盘
    var plannedFileURL: URL? { content.backing.plannedFileURL }
    var isAlwaysOnTop: Bool { content.alwaysOnTop }
    var persistedAlpha: CGFloat { content.targetAlpha ?? window?.alphaValue ?? 1 }
    /// 调试 / 测试用：连续缩放期间不做高质量整图重绘
    var isInteractivelyResizing: Bool { content.isInteractivelyResizing }
    /// 测试用：贴图内容视图（出现动效作用在它的图层上）
    var contentView: PinContentView { content }
    var retainedOriginalPixelCount: Int { content.backing.retainedOriginalPixelCount }
    var displayPixelCount: Int { content.backing.displayPixelCount }
    /// 显示位图是否**已经真的产出**：后台重采样完成前 `displayPixelCount` 为 0，
    /// 断言「位图就绪」要用这个，不能只看像素数
    var hasDisplayImage: Bool { content.backing.currentDisplayImage != nil }
    var originalPixelCount: Int { content.backing.originalPixelWidth * content.backing.originalPixelHeight }

    /// 调试 / 测试用：走与滚轮 / 拖拽缩放相同的帧更新路径
    func resizeInteractively(to frame: CGRect) {
        content.setInteractiveFrame(frame)
    }

    func attachOriginalFile(_ url: URL) {
        content.backing.attachOriginalFile(url)
    }

    func discardPlannedFile(_ url: URL) {
        content.backing.discardPlannedFile(url)
    }

    func withOriginalImage(_ body: @escaping (CGImage?) -> Void) {
        content.backing.withOriginalImage(body)
    }

    func writeOriginal(to url: URL, completion: @escaping (Error?) -> Void) {
        content.writeOriginal(to: url, completion: completion)
    }

    var onCloseRequested: ((PinWindowController) -> Void)?
    var onHideRequested: ((PinWindowController) -> Void)?
    var onGeometryChanged: ((PinWindowController) -> Void)?
    private var didRequestClose = false

    private let content: PinContentView

    var onOwnedFileDeleted: ((URL, Bool) -> Void)?

    /// 删除贴图前的确认入口：返回 true 才真正删除。默认弹确认框，测试可注入结果。
    var confirmDelete: () -> Bool = PinWindowController.askDeleteConfirmation

    convenience init(
        image: CGImage,
        frame: CGRect,
        originalText: String?,
        originalFileURL: URL? = nil,
        plannedFileURL: URL? = nil,
        persistenceID: UUID = UUID(),
        initialDisplaySize: CGSize? = nil
    ) {
        let panel = Self.makePanel(frame: frame)
        let backing = PinImageBacking(
            image: image,
            pointSize: frame.size,
            backingScale: panel.backingScaleFactor,
            originalFileURL: originalFileURL,
            plannedFileURL: plannedFileURL
        )
        self.init(
            panel: panel,
            backing: backing,
            frame: frame,
            originalText: originalText,
            persistenceID: persistenceID,
            initialDisplaySize: initialDisplaySize
        )
    }

    convenience init(
        fileURL: URL,
        pixelSize: CGSize,
        frame: CGRect,
        originalText: String?,
        persistenceID: UUID,
        initialDisplaySize: CGSize? = nil,
        prepareDisplay: Bool = true
    ) {
        let panel = Self.makePanel(frame: frame)
        let backing = PinImageBacking(
            fileURL: fileURL,
            pixelSize: pixelSize,
            pointSize: frame.size,
            backingScale: panel.backingScaleFactor,
            prepareDisplay: prepareDisplay
        )
        self.init(
            panel: panel,
            backing: backing,
            frame: frame,
            originalText: originalText,
            persistenceID: persistenceID,
            initialDisplaySize: initialDisplaySize
        )
    }

    private init(
        panel: PinWindow,
        backing: PinImageBacking,
        frame: CGRect,
        originalText: String?,
        persistenceID: UUID,
        initialDisplaySize: CGSize?
    ) {
        self.initialDisplaySize = Self.resolvedBaseline(initialDisplaySize, frame: frame)
        self.originalText = originalText
        self.persistenceID = persistenceID
        let view = PinContentView(backing: backing, originalText: originalText)
        view.frame = CGRect(origin: .zero, size: frame.size)
        view.autoresizingMask = [.width, .height]
        self.content = view
        super.init(window: panel)
        panel.contentView = view
        panel.setFrame(frame, display: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        panel.delegate = self
        view.controller = self
        view.onClose = { [weak self] in
            self?.closePin()
        }
        view.onHide = { [weak self] in
            guard let self else { return }
            self.orderOut()
            self.onHideRequested?(self)
        }
    }

    private static func makePanel(frame: CGRect) -> PinWindow {
        PinWindow(
            contentRect: CGRect(origin: .zero, size: frame.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
    }

    private static func resolvedBaseline(_ size: CGSize?, frame: CGRect) -> CGSize {
        if let size, size.width >= 1, size.height >= 1 { return size }
        return frame.size
    }

    func scheduleOwnedFileDeletion(delete: @escaping (URL) -> Bool) -> PinImageBacking.FileDeletion {
        content.backing.onIdleFileDeletion = { [weak self] url, ok in
            let callback = self?.onOwnedFileDeleted
            self?.onOwnedFileDeleted = nil
            callback?(url, ok)
        }
        return content.backing.scheduleFileDeletion(delete: delete)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func show() {
        window?.orderFrontRegardless()
        content.rebuildDisplayForCurrentWindow()
        content.playAppearAnimation()
    }

    public func showWindowIfHidden() {
        content.rebuildDisplayForCurrentWindow()
        window?.orderFrontRegardless()
    }

    public func orderOut() {
        content.cancelPendingDisplayWork()
        window?.orderOut(nil)
        onGeometryChanged?(self)
    }

    func setAlwaysOnTop(_ value: Bool) {
        content.updateAlwaysOnTop(value)
    }

    public func windowDidChangeScreen(_ notification: Notification) {
        content.rebuildDisplayForCurrentWindow()
        onGeometryChanged?(self)
    }

    public func windowDidChangeBackingProperties(_ notification: Notification) {
        content.rebuildDisplayForCurrentWindow()
    }

    public func windowDidMove(_ notification: Notification) {
        onGeometryChanged?(self)
    }

    public func windowDidResize(_ notification: Notification) {
        onGeometryChanged?(self)
    }

    /// 默认删除确认：贴图窗口是浮动面板，确认框层级必须压过它，否则会被贴图挡住
    private static func askDeleteConfirmation() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除这张贴图？"
        alert.informativeText = "贴图及其原图文件会被彻底移除，无法恢复。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    public func closePin() {
        content.cancelPendingDisplayWork()
        // 关闭不做淡出：用户明确要求贴图立刻消失，
        // 淡出会推迟窗口关闭与文件删除，容易出现"窗口还在但记录已删"的状态不一致
        guard !didRequestClose else { return }
        didRequestClose = true
        guard let window else {
            onCloseRequested?(self)
            return
        }
        window.orderOut(nil)
        window.close()
        onCloseRequested?(self)
    }

    public func windowWillClose(_ notification: Notification) {
        guard !didRequestClose else { return }
        didRequestClose = true
        onCloseRequested?(self)
    }
}


private final class PinHUDOverlayView: NSView, MaterialPanelContent {
    var drawsPanelBackground = true {
        didSet { needsDisplay = true }
    }
    var text: String = "" {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        if drawsPanelBackground {
            UITheme.pinHUDFill.setFill()
            NSBezierPath(
                roundedRect: bounds,
                xRadius: UITheme.pinHUDCornerRadius,
                yRadius: UITheme.pinHUDCornerRadius
            ).fill()
        }
        (text as NSString).draw(
            at: CGPoint(x: 11, y: 5),
            withAttributes: [.font: font, .foregroundColor: NSColor.white]
        )
    }
}
