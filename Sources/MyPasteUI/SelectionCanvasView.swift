import AppKit
import MyPasteCore

public enum CaptureInteractionMode {
    case edit
    case colorPicker
}

public struct SnapshotTextEditing {
    public let origin: CGPoint
    public let text: String
    public let fontSize: CGFloat

    public init(origin: CGPoint, text: String, fontSize: CGFloat) {
        self.origin = origin
        self.text = text
        self.fontSize = fontSize
    }
}

enum CanvasDragState {
    case none
    case creating(start: CGPoint)
    /// 已有选区且「单击选区外改为全屏」关闭时在选区外按下：位移超过阈值才转成重选，单击全程无反应
    case pendingOutsidePress(start: CGPoint)
    case moving(start: CGPoint, initial: CGRect)
    case resizing(handle: ResizeHandle, initial: CGRect)
    case drawing(start: CGPoint)
    case movingAnnotation(id: UUID, start: CGPoint, initial: Annotation)
    case resizingAnnotation(id: UUID, handle: ResizeHandle, initial: Annotation, initialBounds: CGRect)
}

struct AnnotationCache {
    let image: CGImage
    let selection: CGRect
    /// 直接持有标注集合做 `==` 比较：Swift 数组在共享存储（COW 未突变）时
    /// `==` 走 O(1) 恒等快路径，鼠标移动等未突变帧不需要逐点比较。
    /// 不要换成每帧全量哈希的"指纹"——那会把 O(1) 命中变成 O(n)。
    let annotations: [Annotation]
    /// 位图内容对应的选区局部原点：整图位图为 .zero，瓦片为包围盒左上角
    let origin: CGPoint
}

public final class BaseImageView: NSView {
    public var image: CGImage? {
        didSet { needsDisplay = true }
    }

    public override var isFlipped: Bool { true }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSColor.black.setFill()
        bounds.fill()
        if let image {
            context.interpolationQuality = .high
            AnnotationRenderer.drawImageTopLeft(image, in: bounds, in: context)
        }
    }
}

public final class SelectionCanvasView: NSView, EditorToolbarDelegate {
    weak var session: CaptureSession?
    /// 取色写入目标；测试可换成命名剪贴板，避免污染系统剪贴板
    var colorPasteboard: NSPasteboard = .general

    let captured: CapturedScreen
    let mode: CaptureInteractionMode
    let windowDetector = WindowDetector.shared

    var selection: CGRect? {
        didSet { syncCanvasOverlays() }
    }
    var annotations: [Annotation] = [] {
        didSet {
            annotationCache = nil
            annotationCacheHead = nil
            annotationCacheTail = nil
        }
    }
    var annotationCache: AnnotationCache?
    // 拖动中的文字把已提交标注切成前后两段分别缓存，保证层叠顺序与提交后一致。
    // 两段按各自标注的包围盒渲染成瓦片，常驻内存与标注范围成正比而非整张选区
    var annotationCacheHead: AnnotationCache?
    var annotationCacheTail: AnnotationCache?
    // 标注位图层实际重建次数（回归测试用）：拖动文字 / 移动选区不应逐帧重建整图
    var annotationLayerRenderCount = 0
    /// 拖动期常驻瓦片的像素总数（回归测试用）：
    /// 拖字时应与标注自身范围成正比，而不是整张选区的像素数
    var cachedTilePixelCount: Int {
        let head = annotationCacheHead.map { $0.image.width * $0.image.height } ?? 0
        let tail = annotationCacheTail.map { $0.image.width * $0.image.height } ?? 0
        return head + tail
    }
    // 拖动中的标注：拖动过程不改动 annotations，避免每个鼠标事件重建标注位图
    var movingAnnotationOverlay: Annotation?
    // 会话级效果缓存：生命周期与画布/源图一致，避免跨会话串用与跨线程共享
    let effectCache = AnnotationEffectCache()
    lazy var pixelSampler = PixelSampler(image: captured.image)
    /// 撤销快照：标注集合 + 当时的选中项。
    /// 选中态要一起存：删除标注后撤销时若不恢复选中，工具栏样式会停在删除前的值。
    struct AnnotationSnapshot {
        var annotations: [Annotation]
        var selectedAnnotationID: UUID?
    }

    var undoStack: [AnnotationSnapshot] = []
    var redoStack: [AnnotationSnapshot] = []
    var currentAnnotation: Annotation?
    /// 画笔 / 荧光笔拖动中的点列：拖动期不写入 Annotation，避免每帧 O(n²) 的写时复制
    var strokePoints: [CGPoint]?
    var strokeTool: Tool?
    /// 拖动期复用稳定曲线前缀，避免长笔迹每帧从头重建整条路径
    let strokePathCache = StrokePathCache()
    let initialTool: Tool
    var tool: Tool = .move {
        didSet { syncCanvasOverlays() }
    }
    var currentColor = AppSettings.shared.toolColor
    var currentLineWidth = AppSettings.shared.toolLineWidth
    var currentFontSize = AppSettings.shared.toolFontSize
    var currentMosaicMode = AppSettings.shared.mosaicMode
    var currentMosaicLineWidth = AppSettings.shared.mosaicLineWidth

    var dragState: CanvasDragState = .none
    var cursorPoint: CGPoint? {
        didSet { syncCanvasOverlays() }
    }
    var hoveredWindow: DetectedWindow?
    var pendingWindowSelection: DetectedWindow?
    var toolbar: EditorToolbarView?
    /// 挂在画布上的工具栏面板：自绘模式下就是 toolbar 自身，材质模式下是 Material.panel 的包装视图
    var toolbarContainer: NSView?
    var toolbarMaterialMounted = false
    var toolbarThemeMounted: InterfaceTheme?
    private var toolbarSettingsObserver: NSObjectProtocol?
    private var toolbarAccessibilityObserver: NSObjectProtocol?
    var textEditingBox: TextEditingBox?
    var editingTextID: UUID?
    var textEditingUndoSnapshot: [Annotation]?
    var textEditingToolbarStyle: (color: RGBAColor, fontSize: CGFloat)?
    var selectedAnnotationID: UUID?
    /// 兼容既有测试：仅当选中的是文字标注时返回其 id
    var selectedTextID: UUID? {
        guard let id = selectedAnnotationID,
              let annotation = annotations.first(where: { $0.id == id }),
              annotation.isText
        else { return nil }
        return id
    }
    /// 测试用：拖动中尚未提交的笔画点数
    var inProgressStrokePointCount: Int { strokePoints?.count ?? 0 }
    /// 测试用：最近一次光标脏区（取色 / 未选区移动）
    var lastCursorInvalidationRects: [CGRect] = []
    /// 测试用：最近一次拖动脏区（拖选 / 移动缩放选区 / 绘制标注 / 拖动标注）
    var lastDragInvalidationRects: [CGRect] = []
    var movingAnnotationSnapshot: [Annotation]?
    var movingAnnotationDidChange = false
    // 连续方向键微调合并为一次撤销记录，避免长按刷满撤销栈
    var nudgingSelectedAnnotation = false
    var hasUsableSelection: Bool {
        guard let selection else { return false }
        return selection.width > 0 && selection.height > 0
    }

    var toastText: String? {
        didSet {
            syncCanvasOverlays()
            playToastEntranceIfNeeded(previous: oldValue)
        }
    }
    let sizeBadgeOverlayView = SizeBadgeOverlayView()
    let magnifierInfoOverlayView = MagnifierInfoOverlayView()
    let toastOverlayView = ToastOverlayView()
    var sizeBadgePanel: NSView?
    var magnifierInfoPanel: NSView?
    var toastPanel: NSView?
    var overlayPanelsMaterialMounted: Bool?
    var toastOwner: UInt64?
    var toastWorkItem: DispatchWorkItem?
    var trackingAreaRef: NSTrackingArea?
    var didPickColor = false

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { false }

    public init(captured: CapturedScreen, mode: CaptureInteractionMode = .edit) {
        self.captured = captured
        self.mode = mode
        self.initialTool = AppSettings.shared.lastTool
        self.tool = self.initialTool
        super.init(frame: NSRect(origin: .zero, size: captured.frame.size))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        appearance = NSAppearance(named: .darkAqua)
        toolbarSettingsObserver = NotificationCenter.default.addObserver(
            forName: .myPasteSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshToolbarMaterialIfNeeded()
            self?.refreshOverlayMaterialIfNeeded()
        }
        // NSWorkspace 的无障碍显示选项通知发在 workspace 自己的通知中心，不能挂到 NotificationCenter.default
        toolbarAccessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshToolbarMaterialIfNeeded()
            self?.refreshOverlayMaterialIfNeeded()
        }
        refreshOverlayMaterialIfNeeded()
    }

    deinit {
        if let toolbarSettingsObserver {
            NotificationCenter.default.removeObserver(toolbarSettingsObserver)
        }
        if let toolbarAccessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(toolbarAccessibilityObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        layoutToolbar()
        syncCanvasOverlays()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(
            on: self,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        )
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }


    // MARK: - Reset / export

    /// 清空随一次选区存在的编辑态。换选区与重置选区共用这一份清单，
    /// 避免各条路径各自列举字段、新加字段时漏清。
    func clearEditingState() {
        annotations.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        currentAnnotation = nil
        strokePoints = nil
        strokeTool = nil
        strokePathCache.reset()
        selectedAnnotationID = nil
        nudgingSelectedAnnotation = false
        movingAnnotationOverlay = nil
        movingAnnotationSnapshot = nil
        movingAnnotationDidChange = false
    }

    func resetSelection() {
        selection = nil
        clearEditingState()
        hideToolbar()
        tool = initialTool
        needsDisplay = true
    }

    func prepareForExport() -> (selection: CGRect, annotations: [Annotation])? {
        if textEditingBox != nil { commitTextEditing() }
        // 拖动中的笔画 / 正在移动的标注只存在预览层。确认复制、保存、贴图时必须先落入已提交列表，
        // 否则导出会漏掉尚未松手的马赛克，或仍用标注的旧位置。
        commitInProgressInteraction()
        guard let selection, selection.width >= 1, selection.height >= 1 else { return nil }
        return (selection, annotations)
    }

    /// 把尚未 mouseUp 的绘制或标注拖动提交到 `annotations`，并清掉拖动态，避免随后的 mouseUp 再提交一次。
    func commitInProgressInteraction() {
        switch dragState {
        case .drawing:
            finishCurrentAnnotation()
            dragState = .none
        case .movingAnnotation, .resizingAnnotation:
            commitMovingAnnotationIfNeeded()
            dragState = .none
        default:
            break
        }
    }

    func commitMovingAnnotationIfNeeded() {
        if movingAnnotationDidChange, let snapshot = movingAnnotationSnapshot {
            pushUndoSnapshot(snapshot)
            if let overlay = movingAnnotationOverlay,
               let index = annotations.firstIndex(where: { $0.id == overlay.id }) {
                annotations[index] = overlay
            }
        }
        movingAnnotationSnapshot = nil
        movingAnnotationOverlay = nil
        movingAnnotationDidChange = false
        updateToolbarState()
    }

    func stopEditing() {
        if textEditingBox != nil { cancelTextEditing() }
    }

    /// 绘制、光标和按下共用：手柄只在选中框足够大、画得出来时才参与命中。
    /// 水平线 / 竖线 / 单点笔迹的内容盒外扩后仍可能 ≤ 10pt，此时点击笔迹应直接移动。
    func annotationSelectionBox(_ annotation: Annotation) -> (rect: CGRect, showsHandles: Bool) {
        let box = annotation.contentBounds.insetBy(dx: -4, dy: -4)
        return (box, annotation.supportsResize && box.width > 10 && box.height > 10)
    }

    func annotationResizeHandle(at localPoint: CGPoint, for annotation: Annotation) -> ResizeHandle? {
        let box = annotationSelectionBox(annotation)
        return box.showsHandles ? Geometry.handleHit(at: localPoint, in: box.rect, tolerance: 8) : nil
    }

    func clampPoint(_ point: CGPoint) -> CGPoint {
        Geometry.clampedPoint(point, to: bounds)
    }

    func localPoint(_ viewPoint: CGPoint) -> CGPoint {
        guard let selection else { return viewPoint }
        return clampLocalPoint(CGPoint(x: viewPoint.x - selection.minX, y: viewPoint.y - selection.minY), in: selection)
    }

    func clampLocalPoint(_ point: CGPoint, in selection: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), selection.width),
            y: min(max(point.y, 0), selection.height)
        )
    }

    /// `duration` 传 nil 表示常驻，必须由 `dismissToast(owner:)` 撤掉。
    /// 取字首次调用要编译模型（实测 27s），定时消失的提示会让界面看着像卡死。
    func showToast(_ text: String, duration: TimeInterval? = 1.5, owner: UInt64? = nil) {
        toastText = text
        toastOwner = owner
        toastWorkItem?.cancel()
        toastWorkItem = nil
        if let duration {
            let workItem = DispatchWorkItem { [weak self] in
                self?.toastText = nil
                self?.toastOwner = nil
                self?.needsDisplay = true
            }
            toastWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
        }
        needsDisplay = true
    }

    /// 只撤掉仍归 `owner` 的那条提示。
    /// 按文案匹配不够：更新的那次取字文案相同，分不清「它还占着」和「它其实是我的」，
    /// 过期路径一旦不撤就会永久残留。
    func dismissToast(owner: UInt64) {
        guard toastOwner == owner else { return }
        toastWorkItem?.cancel()
        toastWorkItem = nil
        toastText = nil
        toastOwner = nil
        needsDisplay = true
    }

    /// 文字输入引导：用户提交过文字标注后不再出现。组合键直接读命令表，不会与实际响应脱节。
    static var textInputHintMessage: String {
        guard let entry = commandShortcuts.first(where: { $0.command == .tool(.text) }) else {
            return "点工具栏「文字」即可在截图上输入文字，文字可拖动位置"
        }
        let label = shortcutLabel(key: entry.key, modifiers: entry.modifiers)
        return "按 \(label) 或点工具栏「文字」输入文字，文字可拖动位置"
    }

    /// 选区建立后提示一次文字输入：文字工具入口不显眼，新用户常以为没有这个功能
    func showTextInputHintIfNeeded() {
        guard !AppSettings.shared.hasUsedTextAnnotation else { return }
        showToast(Self.textInputHintMessage, duration: 4)
    }


    // MARK: - Snapshot support

    public func configureForSnapshot(
        selection: CGRect?,
        annotations: [Annotation],
        tool: Tool,
        color: RGBAColor,
        lineWidth: CGFloat,
        cursor: CGPoint? = nil,
        hoveredWindow: DetectedWindow? = nil,
        withToolbar: Bool = true,
        fontSize: CGFloat = AppSettings.shared.toolFontSize,
        textEditing: SnapshotTextEditing? = nil
    ) {
        self.selection = selection
        self.annotations = annotations
        self.undoStack = annotations.isEmpty ? [] : [AnnotationSnapshot(annotations: [], selectedAnnotationID: nil)]
        self.redoStack = []
        self.tool = tool
        self.currentColor = color
        self.currentLineWidth = lineWidth
        self.currentFontSize = fontSize
        self.cursorPoint = cursor
        self.hoveredWindow = hoveredWindow
        if selection != nil, withToolbar {
            showToolbar()
        } else {
            // 离屏快照路径：直接隐藏，不播动效（快照要的是稳定终态）
            hideToolbar(animated: false)
        }
        if let textEditing, selection != nil {
            beginTextEditing(
                at: textEditing.origin,
                presetText: textEditing.text,
                presetFontSize: textEditing.fontSize
            )
        }
        layoutSubtreeIfNeeded()
        needsDisplay = true
    }
}

extension CanvasDragState {
    var isNotMovingOrResizing: Bool {
        switch self {
        case .moving, .resizing, .movingAnnotation, .resizingAnnotation: return false
        default: return true
        }
    }
}
