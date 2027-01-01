import AppKit
import MyPasteCore

final class TextEditingBox: NSView, NSTextFieldDelegate {
    static let headerHeight: CGFloat = 20
    static let minimumFieldWidth: CGFloat = 140

    let textField: NSTextField
    private(set) var fontSize: CGFloat
    private(set) var color: RGBAColor
    private var maxTextWidth: CGFloat
    private let textWidthCap: CGFloat
    private var dragAnchor: (mouse: CGPoint, origin: CGPoint)?
    private var headerView: TextEditingHeaderView?
    private var headerPanel: NSView?
    private var bodyStrokeOverlay: BodyStrokeOverlayView?
    private var headerMaterialMounted: Bool?
    private var settingsObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?

    var constrainOrigin: ((CGPoint, CGSize) -> CGPoint)?
    var onOriginChanged: (() -> Void)?
    var onTextChanged: (() -> Void)?
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    var bodyOrigin: CGPoint {
        CGPoint(x: frame.minX, y: frame.minY + Self.headerHeight)
    }

    init(
        origin: CGPoint,
        width: CGFloat,
        maxWidth: CGFloat,
        fontSize: CGFloat,
        color: RGBAColor,
        text: String
    ) {
        self.fontSize = TextMetrics.clampedFontSize(fontSize)
        self.color = color
        let initialFieldWidth = max(60, width - TextMetrics.padding.width * 2)
        self.textWidthCap = max(initialFieldWidth, maxWidth - TextMetrics.padding.width * 2)
        self.maxTextWidth = self.textWidthCap
        let bodyHeight = Self.bodyHeight(for: self.fontSize)
        self.textField = NSTextField(frame: .zero)
        super.init(frame: CGRect(
            x: origin.x,
            y: origin.y,
            width: initialFieldWidth + TextMetrics.padding.width * 2,
            height: Self.headerHeight + bodyHeight
        ))
        textField.font = TextMetrics.font(size: self.fontSize)
        textField.textColor = color.nsColor
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.usesSingleLineMode = false
        textField.cell?.wraps = true
        textField.cell?.isScrollable = false
        textField.cell?.lineBreakMode = .byWordWrapping
        // 不再强制 .aqua：跟随画布（darkAqua），否则输入框的插入点 / 选区 / 字段编辑器
        // 会按浅色外观绘制，与深色画布和工具栏不是一套。
        textField.delegate = self
        textField.setAccessibilityLabel("文字输入")
        textField.stringValue = text
        // 图层化：出现动效（淡入）作用在 layer 上
        wantsLayer = true
        addSubview(textField)
        refreshHeaderMaterial()
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .myPasteSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHeaderMaterial()
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHeaderMaterial()
        }
        updatePlaceholder()
        layoutContents()
        resizeToFitText()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func focusField() {
        window?.makeFirstResponder(textField)
        if let editor = textField.currentEditor() as? NSTextView {
            editor.insertionPointColor = NSColor.controlAccentColor
        }
    }

    func setText(_ text: String, selectAll: Bool = false) {
        textField.stringValue = text
        resizeToFitText()
        needsDisplay = true
        if selectAll {
            textField.currentEditor()?.selectAll(nil)
        }
    }

    func updateFontSize(_ size: CGFloat) {
        fontSize = TextMetrics.clampedFontSize(size)
        headerView?.fontSizeText = "\(Int(fontSize)) pt"
        textField.font = TextMetrics.font(size: fontSize)
        updatePlaceholder()
        let bodyHeight = Self.bodyHeight(for: fontSize)
        frame.size.height = Self.headerHeight + bodyHeight
        resizeToFitText()
        layoutContents()
        needsDisplay = true
    }

    func updateColor(_ newColor: RGBAColor) {
        color = newColor
        textField.textColor = newColor.nsColor
        needsDisplay = true
    }

    func setAvailableWidth(_ available: CGFloat) {
        let limit = min(textWidthCap, max(60, available - TextMetrics.padding.width * 2))
        maxTextWidth = limit
        if fieldWidth > limit {
            setFieldWidth(limit)
        }
        resizeToFitText()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if local.y <= Self.headerHeight { return self }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.y <= Self.headerHeight else {
            focusField()
            return
        }
        dragAnchor = (point, frame.origin)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragAnchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        let proposed = CGPoint(
            x: dragAnchor.origin.x + point.x - dragAnchor.mouse.x,
            y: dragAnchor.origin.y + point.y - dragAnchor.mouse.y
        )
        frame.origin = constrainOrigin?(proposed, bounds.size) ?? proposed
        onOriginChanged?()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = dragAnchor != nil
        dragAnchor = nil
        if wasDragging {
            focusField()
            window?.invalidateCursorRects(for: self)
            NSCursor.openHand.set()
        }
    }

    override func resetCursorRects() {
        addCursorRect(
            CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight),
            cursor: .openHand
        )
        let body = CGRect(
            x: 0,
            y: Self.headerHeight,
            width: bounds.width,
            height: max(0, bounds.height - Self.headerHeight)
        )
        addCursorRect(body, cursor: .iBeam)
    }

    override func layout() {
        super.layout()
        layoutHeaderPanel()
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    private func refreshHeaderMaterial() {
        let useMaterial = Material.usesGlass
        if headerMaterialMounted == useMaterial, headerPanel != nil {
            layoutHeaderPanel()
            return
        }
        headerPanel?.removeFromSuperview()
        let view = TextEditingHeaderView(fontSize: fontSize)
        let panel = Material.panel(
            content: view,
            cornerRadius: UITheme.textHeaderCornerRadius,
            usesMaterial: useMaterial,
            drawsShadow: false,
            passesMouseThrough: true
        )
        headerView = view
        headerPanel = panel
        headerMaterialMounted = useMaterial
        addSubview(panel, positioned: .below, relativeTo: textField)
        if bodyStrokeOverlay == nil {
            let overlay = BodyStrokeOverlayView(frame: bounds)
            bodyStrokeOverlay = overlay
            addSubview(overlay)
        }
        layoutHeaderPanel()
    }

    private func layoutHeaderPanel() {
        if let panel = headerPanel {
            // 顶栏底边画在 y = headerHeight + 0.5，框高多留 1pt 避免圆角抗锯齿被 bounds 裁掉
            let rect = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight + 1)
            if !panel.frame.equalTo(rect) {
                panel.frame = rect
            }
        }
        if let overlay = bodyStrokeOverlay {
            let rect = CGRect(origin: .zero, size: bounds.size)
            if !overlay.frame.equalTo(rect) {
                overlay.frame = rect
            }
        }
    }

    private func updatePlaceholder() {
        textField.placeholderAttributedString = NSAttributedString(
            string: "输入文字",
            attributes: [
                .font: TextMetrics.font(size: fontSize),
                .foregroundColor: NSColor(calibratedWhite: 0.62, alpha: 0.95),
            ]
        )
    }

    private var bodyHeight: CGFloat {
        Self.bodyHeight(for: fontSize)
    }

    private static func bodyHeight(for fontSize: CGFloat) -> CGFloat {
        TextMetrics.textRect(origin: .zero, string: "Ag", fontSize: fontSize).height
    }

    var layoutWidth: CGFloat { fieldWidth }

    private func fittedBodyHeight(for text: String) -> CGFloat {
        let sample = text.isEmpty ? "Ag" : text
        return max(Self.bodyHeight(for: fontSize), TextMetrics.textRect(origin: .zero, string: sample, fontSize: fontSize, wrapWidth: fieldWidth).height)
    }

    private var fieldWidth: CGFloat {
        max(60, bounds.width - TextMetrics.padding.width * 2)
    }

    private func layoutContents() {
        let fitted = fittedBodyHeight(for: textField.stringValue)
        let height = max(16, fitted - TextMetrics.padding.height * 2 + 2)
        textField.frame = CGRect(
            x: TextMetrics.padding.width,
            y: Self.headerHeight + TextMetrics.padding.height - 1,
            width: fieldWidth,
            height: height
        )
        layoutHeaderPanel()
        window?.invalidateCursorRects(for: self)
    }

    private func resizeToFitText() {
        let sample = textField.stringValue.isEmpty ? "输入文字" : textField.stringValue
        let unwrapped = TextMetrics.textSize(sample, fontSize: fontSize)
        let desired = max(Self.minimumFieldWidth, unwrapped.width + 18)
        let target = min(maxTextWidth, max(fieldWidth, desired))
        if abs(target - fieldWidth) > 0.5 {
            setFieldWidth(target)
        }
        let newHeight = Self.headerHeight + fittedBodyHeight(for: sample)
        if abs(newHeight - frame.height) > 0.5 {
            frame.size.height = newHeight
            layoutContents()
            onOriginChanged?()
        }
    }

    private func setFieldWidth(_ width: CGFloat) {
        frame.size.width = width + TextMetrics.padding.width * 2
        layoutContents()
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            // Enter 换行；⌘Enter 提交（点选区外仍会提交）
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                onCommit?()
                return true
            }
            return false
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCancel?()
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        resizeToFitText()
        needsDisplay = true
        onTextChanged?()
    }
}

private final class TextEditingHeaderView: NSView, MaterialPanelContent {
    var drawsPanelBackground = true {
        didSet { needsDisplay = true }
    }
    var fontSizeText: String {
        didSet {
            if fontSizeText != oldValue { needsDisplay = true }
        }
    }

    init(fontSize: CGFloat) {
        self.fontSizeText = "\(Int(fontSize)) pt"
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        if drawsPanelBackground {
            let headerRect = CGRect(x: 0.5, y: 0.5, width: bounds.width - 1, height: TextEditingBox.headerHeight)
            let headerPath = NSBezierPath(
                roundedRect: headerRect,
                xRadius: UITheme.textHeaderCornerRadius,
                yRadius: UITheme.textHeaderCornerRadius
            )
            UITheme.panelFill.setFill()
            headerPath.fill()
        }

        NSColor.white.withAlphaComponent(0.38).setFill()
        for row in 0..<2 {
            for column in 0..<2 {
                let dot = CGRect(
                    x: 9 + CGFloat(column) * 4,
                    y: 8 + CGFloat(row) * 4,
                    width: 2,
                    height: 2
                )
                NSBezierPath(ovalIn: dot).fill()
            }
        }

        let dragAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.72),
        ]
        ("拖动" as NSString).draw(at: CGPoint(x: 21, y: 4), withAttributes: dragAttributes)

        let sizeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let sizeAttributes: [NSAttributedString.Key: Any] = [
            .font: sizeFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.58),
        ]
        let sizeWidth = (fontSizeText as NSString).size(withAttributes: sizeAttributes).width
        (fontSizeText as NSString).draw(
            at: CGPoint(x: bounds.width - sizeWidth - 9, y: 4.5),
            withAttributes: sizeAttributes
        )
    }
}

private final class BodyStrokeOverlayView: NSView {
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
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bodyRect = CGRect(
            x: outer.minX,
            y: TextEditingBox.headerHeight + 0.5,
            width: outer.width,
            height: max(0, outer.height - TextEditingBox.headerHeight - 1)
        )
        let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 4, yRadius: 4)
        bodyPath.setLineDash([4, 3], count: 2, phase: 0)
        bodyPath.lineWidth = 1.2
        NSColor.controlAccentColor.withAlphaComponent(0.95).setStroke()
        bodyPath.stroke()
    }
}
