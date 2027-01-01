import AppKit
import MyPasteCore

/// 框选录屏的选区覆盖层：只负责框出一块屏幕矩形并回调，不进入标注编辑器。
@MainActor
final class RegionSelectionSession: RegionSelecting {
    var onSelected: ((NSScreen, CGRect) -> Void)?
    var onCancelled: (() -> Void)?
    private(set) var isClosed = false

    private let service: ScreenCaptureProviding
    private var windows: [OverlayWindow] = []
    private var resignObserver: NSObjectProtocol?
    private var closedExternally = false
    /// 覆盖层出现前的活跃应用：结束时把焦点还回去，和 CaptureSession 同一约定
    private var previousApplication: NSRunningApplication?

    init(service: ScreenCaptureProviding = ScreenCaptureService()) {
        self.service = service
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }

    func start() async throws {
        guard !isClosed else { return }
        let batch = try await service.captureAllScreens()
        try Task.checkCancellation()
        guard !isClosed, !closedExternally else { return }
        present(screens: batch.screens)
    }

    /// 外部主动取消：只关窗与清理，不回调 onCancelled，宿主已自行收尾状态。
    func cancel() {
        closedExternally = true
        closeWindows()
    }

    func finishSelection(screen: NSScreen, rect: CGRect) {
        guard !isClosed,
              rect.width >= RegionSelectionView.minimumSelectionSide,
              rect.height >= RegionSelectionView.minimumSelectionSide else { return }
        closeWindows()
        onSelected?(screen, rect)
    }

    func userCancel() {
        guard !isClosed else { return }
        closeWindows()
        onCancelled?()
    }

    private func present(screens: [CapturedScreen]) {
        guard !screens.isEmpty, !isClosed else { return }
        var createdViews: [RegionSelectionView] = []
        for captured in screens {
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
            window.acceptsMouseMovedEvents = true

            let container = NSView(frame: NSRect(origin: .zero, size: captured.frame.size))
            container.autoresizingMask = [.width, .height]

            let baseView = BaseImageView(frame: container.bounds)
            baseView.image = captured.image
            baseView.autoresizingMask = [.width, .height]
            container.addSubview(baseView)

            let view = RegionSelectionView(captured: captured)
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            view.onConfirm = { [weak self] view in
                self?.finishSelection(screen: view.captured.screen, rect: view.selection ?? .zero)
            }
            view.onCancelRequested = { [weak self] in self?.userCancel() }
            view.onActivate = { [weak self] view in self?.activate(view: view) }
            container.addSubview(view)

            window.contentView = container
            windows.append(window)
            createdViews.append(view)
        }

        previousApplication = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        for window in windows {
            window.alphaValue = 1
            window.orderFrontRegardless()
        }
        let mousePoint = NSEvent.mouseLocation
        let initial = createdViews.first(where: { $0.captured.screen.frame.contains(mousePoint) }) ?? createdViews.first
        if let initial {
            activate(view: initial)
        }
        NSCursor.crosshair.set()

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.userCancel() }
        }
    }

    private func activate(view: RegionSelectionView) {
        guard let window = view.window else { return }
        if !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
        }
        window.makeFirstResponder(view)
    }

    private func closeWindows() {
        guard !isClosed else { return }
        isClosed = true
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        NSCursor.arrow.set()
        if let previousApplication,
           previousApplication.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            NSApp.yieldActivation(to: previousApplication)
        }
        previousApplication = nil
    }
}

/// 区域录屏选区画布：左上原点翻转坐标，坐标值就是屏幕本地逻辑点（与 SCStream sourceRect 同口径）。
class RegionSelectionView: NSView {
    static let minimumSelectionSide: CGFloat = 16

    let captured: CapturedScreen
    var onConfirm: ((RegionSelectionView) -> Void)?
    var onCancelRequested: (() -> Void)?
    var onActivate: ((RegionSelectionView) -> Void)?
    private(set) var selection: CGRect?

    private let windowProvider: (CGPoint) -> DetectedWindow?
    private var hoveredWindow: DetectedWindow?
    private var cursorPoint: CGPoint?
    private var trackingAreaRef: NSTrackingArea?

    private enum DragState {
        case none
        case creating(start: CGPoint, window: DetectedWindow?)
        case moving(start: CGPoint, initial: CGRect)
        case resizing(handle: ResizeHandle, initial: CGRect)
    }

    private var dragState: DragState = .none

    private let badgeLabel: NSTextField
    private let actionBar: NSView
    private let confirmButton: NSButton
    private let cancelButton: NSButton
    private let hintLabel: NSTextField

    private let badgeSize = CGSize(width: 92, height: 22)
    private let barSize = CGSize(width: 356, height: 40)
    private let loupeSize: CGFloat = 96
    private let loupeSourcePoints: CGFloat = 48

    init(captured: CapturedScreen, windowProvider: ((CGPoint) -> DetectedWindow?)? = nil) {
        self.captured = captured
        let screen = captured.screen
        self.windowProvider = windowProvider ?? { point in WindowDetector.shared.window(at: point, on: screen) }

        let badge = NSTextField(labelWithString: "")
        badge.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        badge.textColor = .white
        badge.alignment = .center
        badge.isBezeled = false
        badge.drawsBackground = true
        badge.backgroundColor = NSColor(white: 0.12, alpha: 0.92)
        badgeLabel = badge

        let bar = NSView(frame: .zero)
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        bar.layer?.cornerRadius = 8
        actionBar = bar

        let confirm = NSButton(title: "开始录制", target: nil, action: nil)
        confirm.bezelStyle = .rounded
        confirm.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        confirmButton = confirm

        let cancel = NSButton(title: "取消", target: nil, action: nil)
        cancel.bezelStyle = .rounded
        cancel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        cancelButton = cancel

        let hint = NSTextField(labelWithString: "")
        hint.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        hint.textColor = NSColor.white.withAlphaComponent(0.88)
        hint.lineBreakMode = .byTruncatingTail
        hint.maximumNumberOfLines = 1
        hintLabel = hint

        super.init(frame: CGRect(origin: .zero, size: captured.screen.frame.size))

        confirm.target = self
        confirm.action = #selector(confirmButtonClicked(_:))
        cancel.target = self
        cancel.action = #selector(cancelButtonClicked(_:))

        bar.addSubview(confirm)
        bar.addSubview(cancel)
        bar.addSubview(hint)
        confirm.frame = NSRect(x: 10, y: 5, width: 86, height: 30)
        cancel.frame = NSRect(x: 104, y: 5, width: 62, height: 30)
        hint.frame = NSRect(x: 176, y: 10, width: 172, height: 20)

        addSubview(badge)
        addSubview(bar)
        positionSubviews()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var hasUsableSelection: Bool {
        guard let selection else { return false }
        return selection.width >= Self.minimumSelectionSide && selection.height >= Self.minimumSelectionSide
    }

    @objc private func confirmButtonClicked(_ sender: Any?) {
        confirmIfPossible()
    }

    @objc private func cancelButtonClicked(_ sender: Any?) {
        onCancelRequested?()
    }

    private func confirmIfPossible() {
        guard hasUsableSelection else { return }
        onConfirm?(self)
    }

    private func positionSubviews() {
        confirmButton.isEnabled = hasUsableSelection
        guard let selection else {
            badgeLabel.isHidden = true
            hintLabel.stringValue = "拖框或点窗口 · Esc"
            let x = max(8, (bounds.width - barSize.width) / 2)
            let y = max(8, bounds.height - barSize.height - 36)
            actionBar.frame = NSRect(x: x, y: y, width: barSize.width, height: barSize.height)
            return
        }
        badgeLabel.isHidden = false
        badgeLabel.stringValue = "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))"
        hintLabel.stringValue = "调整 · Return 录制"

        let maxBadgeX = max(4, bounds.width - badgeSize.width - 4)
        let badgeX = min(max(4, selection.minX), maxBadgeX)
        var badgeY = selection.minY - badgeSize.height - 6
        if badgeY < 4 { badgeY = min(selection.maxY + 6, max(4, bounds.height - badgeSize.height - 4)) }
        badgeLabel.frame = NSRect(x: badgeX, y: badgeY, width: badgeSize.width, height: badgeSize.height)

        let maxBarX = max(8, bounds.width - barSize.width - 8)
        let barX = min(max(8, selection.minX), maxBarX)
        var barY = selection.maxY + 10
        if barY + barSize.height > bounds.height - 8 {
            barY = selection.minY - barSize.height - 10
        }
        if barY < 4 { barY = max(4, bounds.height - barSize.height - 24) }
        actionBar.frame = NSRect(x: barX, y: barY, width: barSize.width, height: barSize.height)
    }

    private func clampPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    private func updateSelection(_ next: CGRect?) {
        let old = selection
        let dimmingChanged = (old == nil) != (next == nil)
        selection = next
        if dimmingChanged {
            setNeedsDisplay(bounds)
        } else if let old, let next {
            for rect in SelectionCanvasView.changedBands(from: old, to: next, margin: 10) {
                setNeedsDisplay(rect)
            }
        } else {
            setNeedsDisplay(bounds)
        }
        positionSubviews()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawDimming(dirtyRect, in: context)

        if selection == nil, let hoveredWindow {
            let rect = hoveredWindow.localRect
            if dirtyRect.intersects(rect.insetBy(dx: -4, dy: -4)) {
                context.saveGState()
                context.stroke(rect.insetBy(dx: 1, dy: 1), width: 2)
                context.restoreGState()
            }
        }

        if let selection {
            drawSelectionChrome(selection, in: context)
        }

        if selection == nil, let cursorPoint {
            drawCrosshair(at: cursorPoint, in: context)
            drawLoupe(at: cursorPoint, in: context)
        }
    }

    private func drawDimming(_ dirtyRect: NSRect, in context: CGContext) {
        let color = NSColor.black.withAlphaComponent(selection == nil ? UITheme.dimmingUnselected : UITheme.dimmingSelected)
        context.saveGState()
        context.setFillColor(color.cgColor)
        if let selection {
            for band in dimmingBands(for: selection) {
                let rect = band.intersection(dirtyRect)
                if !rect.isNull, !rect.isEmpty { context.fill(rect) }
            }
        } else {
            context.fill(bounds.intersection(dirtyRect))
        }
        context.restoreGState()
    }

    private func dimmingBands(for selection: CGRect) -> [CGRect] {
        [
            CGRect(x: 0, y: 0, width: bounds.width, height: max(0, selection.minY)),
            CGRect(x: 0, y: selection.maxY, width: bounds.width, height: max(0, bounds.height - selection.maxY)),
            CGRect(x: 0, y: selection.minY, width: max(0, selection.minX), height: max(0, selection.height)),
            CGRect(x: selection.maxX, y: selection.minY, width: max(0, bounds.width - selection.maxX), height: max(0, selection.height)),
        ]
    }

    private func drawSelectionChrome(_ rect: CGRect, in context: CGContext) {
        context.saveGState()
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(2)
        context.stroke(rect)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        context.setLineWidth(0.5)
        context.stroke(rect.insetBy(dx: 1, dy: 1))

        if rect.width > 18, rect.height > 18 {
            for (_, handleRect) in Geometry.handleRects(for: rect, size: 7) {
                context.setFillColor(NSColor.white.cgColor)
                context.fill(handleRect)
                context.setStrokeColor(NSColor.black.withAlphaComponent(0.5).cgColor)
                context.stroke(handleRect, width: 0.8)
            }
        }
        context.restoreGState()
    }

    private func crosshairDirtyRects(at point: CGPoint) -> [CGRect] {
        [
            CGRect(x: 0, y: point.y - 2, width: bounds.width, height: 4),
            CGRect(x: point.x - 2, y: 0, width: 4, height: bounds.height),
            loupeFrameRect(at: point),
        ]
    }

    private func drawCrosshair(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setFillColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        context.fill(CGRect(x: 0, y: point.y - 0.5, width: bounds.width, height: 1))
        context.fill(CGRect(x: point.x - 0.5, y: 0, width: 1, height: bounds.height))
        context.restoreGState()
    }

    private func loupeFrameRect(at point: CGPoint) -> CGRect {
        let margin: CGFloat = 22
        var x = point.x + margin
        if x + loupeSize > bounds.width - 6 { x = point.x - margin - loupeSize }
        var y = point.y + margin
        if y + loupeSize > bounds.height - 6 { y = point.y - margin - loupeSize }
        x = min(max(4, x), max(4, bounds.width - loupeSize - 4))
        y = min(max(4, y), max(4, bounds.height - loupeSize - 4))
        return CGRect(x: x, y: y, width: loupeSize, height: loupeSize)
    }

    private func drawLoupe(at point: CGPoint, in context: CGContext) {
        let frame = loupeFrameRect(at: point)
        let inner = frame.insetBy(dx: 4, dy: 4)
        context.saveGState()
        let path = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
        NSColor(white: 0.1, alpha: 0.95).setFill()
        path.fill()

        let imageW = CGFloat(captured.image.width)
        let imageH = CGFloat(captured.image.height)
        let ratio = imageW / max(1, bounds.width)
        let sourceSide = floor(min(loupeSourcePoints * ratio, min(imageW, imageH)))
        if sourceSide >= 2 {
            let centerX = point.x * ratio
            let centerY = point.y * ratio
            let sx = min(max(0, centerX - sourceSide / 2), max(0, imageW - sourceSide))
            let sy = min(max(0, centerY - sourceSide / 2), max(0, imageH - sourceSide))
            let src = CGRect(x: floor(sx), y: floor(sy), width: sourceSide, height: sourceSide)
            if let crop = captured.image.cropping(to: src) {
                context.interpolationQuality = .none
                AnnotationRenderer.drawImageTopLeft(crop, in: inner, in: context)
            }
        }
        context.restoreGState()
    }

    /// 鼠标进入本屏就接管为 key window：多屏覆盖时只有 key window 收得到 mouseMoved，
    /// 没有追踪区域时拿着指针移到别的屏上永远无法切过去。
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(
            on: self,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        )
    }

    override func mouseEntered(with event: NSEvent) {
        onActivate?(self)
    }

    override func mouseMoved(with event: NSEvent) {
        let previous = cursorPoint
        let point = convert(event.locationInWindow, from: nil)
        cursorPoint = point
        if selection == nil {
            let newHover = windowProvider(point)
            let oldHoverRect = hoveredWindow.map { $0.localRect.insetBy(dx: -4, dy: -4) }
            let newHoverRect = newHover.map { $0.localRect.insetBy(dx: -4, dy: -4) }
            hoveredWindow = newHover
            for rect in [oldHoverRect, newHoverRect].compactMap({ $0 }) {
                setNeedsDisplay(rect)
            }
            for rect in crosshairDirtyRects(at: point) { setNeedsDisplay(rect) }
            if let previous {
                for rect in crosshairDirtyRects(at: previous) { setNeedsDisplay(rect) }
            }
        }
        updateCursor(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        let previous = cursorPoint
        let oldHoverRect = hoveredWindow.map { $0.localRect.insetBy(dx: -4, dy: -4) }
        cursorPoint = nil
        hoveredWindow = nil
        if let previous {
            for rect in crosshairDirtyRects(at: previous) { setNeedsDisplay(rect) }
        }
        if let oldHoverRect {
            setNeedsDisplay(oldHoverRect)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onActivate?(self)
        let point = clampPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = point

        if event.clickCount == 2, let current = selection, current.contains(point) {
            dragState = .none
            confirmIfPossible()
            return
        }

        if let current = selection, current.width > 18, current.height > 18,
           let handle = Geometry.handleHit(at: point, in: current, tolerance: 8) {
            dragState = .resizing(handle: handle, initial: current)
            return
        }

        if let current = selection, current.contains(point) {
            dragState = .moving(start: point, initial: current)
            return
        }

        let targetWindow = windowProvider(point)
        hoveredWindow = nil
        updateSelection(CGRect(origin: point, size: .zero))
        dragState = .creating(start: point, window: targetWindow)
        for rect in crosshairDirtyRects(at: point) { setNeedsDisplay(rect) }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clampPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = point
        switch dragState {
        case let .creating(start, _):
            var end = point
            if event.modifierFlags.contains(.shift) {
                end = Geometry.constrainedEnd(from: start, to: end, square: true, angleSnap: false)
            }
            updateSelection(Geometry.selectionRect(from: start, to: end, in: bounds))
        case let .moving(start, initial):
            let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
            updateSelection(Geometry.movedRect(initial, by: delta, in: bounds))
        case let .resizing(handle, initial):
            updateSelection(Geometry.resizedRect(initial, handle: handle, to: point, in: bounds, minSize: Self.minimumSelectionSide))
        case .none:
            break
        }
        updateCursor(at: point)
    }

    override func mouseUp(with event: NSEvent) {
        let point = clampPoint(convert(event.locationInWindow, from: nil))
        if case let .creating(start, window) = dragState {
            let displacement = max(abs(point.x - start.x), abs(point.y - start.y))
            if displacement < 4 {
                updateSelection(window?.localRect)
            }
        }
        dragState = .none
        updateCursor(at: point)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancelRequested?()
            return
        }
        if (event.keyCode == 36 || event.keyCode == 76),
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            confirmIfPossible()
            return
        }
        if let current = selection {
            let step: CGFloat = event.modifierFlags.contains(.option) ? 10 : 1
            let delta: CGPoint?
            switch Int(event.keyCode) {
            case 123: delta = CGPoint(x: -step, y: 0)
            case 124: delta = CGPoint(x: step, y: 0)
            case 125: delta = CGPoint(x: 0, y: step)
            case 126: delta = CGPoint(x: 0, y: -step)
            default: delta = nil
            }
            if let delta {
                updateSelection(Geometry.movedRect(current, by: delta, in: bounds))
                return
            }
        }
        super.keyDown(with: event)
    }

    private func updateCursor(at point: CGPoint) {
        if let selection, selection.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }
}
