import AppKit
import MyPasteCore

public enum EditorToolbarAction {
    case selectTool(Tool)
    case selectColor(RGBAColor)
    case selectLineWidth(CGFloat)
    case selectMosaicMode(MosaicMode)
    case selectFontSize(CGFloat)
    case undo
    case redo
    case copy
    case save
    case pin
    case extractText
    case close
}

public protocol EditorToolbarDelegate: AnyObject {
    func toolbar(_ toolbar: EditorToolbarView, perform action: EditorToolbarAction)
}

final class ToolbarButton: NSView {
    /// 胶囊文字按钮（如「复制」）专用：文字颜色随选中 / 主题自动维护。
    let labelText: String?
    let buttonWidth: CGFloat
    let buttonHeight: CGFloat
    private let labelFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    private(set) var image: NSImage?
    private var storedTag = 0
    override var tag: Int {
        get { storedTag }
        set { storedTag = newValue }
    }
    var target: AnyObject?
    var action: Selector?
    var isEnabled = true
    /// 按下态与悬停态走同一条 `updateBackground()`：底色都落在图层上，按下只是更实一档。
    private var isPressing = false {
        didSet { updateBackground() }
    }
    var theme: InterfaceTheme

    var isSelectedState = false {
        didSet {
            guard isSelectedState != oldValue else { return }
            updateBackground()
        }
    }
    var isAccent = false {
        didSet {
            guard isAccent != oldValue else { return }
            updateBackground()
        }
    }
    /// 引导描边：用户还没用过文字输入时，给文字工具一圈强调色边框。
    /// 描边保留在图层上（`layer.borderWidth`），但**只在提示状态翻转时**才写 ——
    /// `borderWidth` 变化不可 GPU 合成、会触发布局，悬停进出不能反复重写它。
    var isHinted = false {
        didSet {
            guard isHinted != oldValue else { return }
            updateBackground()
            needsDisplay = true
        }
    }

    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            updateBackground()
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(
        symbolNames: [String],
        tooltip: String,
        accessibilityLabel: String,
        theme: InterfaceTheme = AppSettings.shared.toolbarTheme,
        labelText: String? = nil
    ) {
        self.theme = theme
        self.labelText = labelText
        let tokens = UITheme.tokens(for: theme)
        let hasLabel = labelText != nil
        let width = hasLabel ? tokens.labeledButtonWidth : tokens.iconButtonWidth
        let height = hasLabel ? tokens.labeledButtonHeight : UITheme.iconButtonHeight
        self.buttonWidth = width
        self.buttonHeight = height
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        self.toolTip = tooltip
        setAccessibilityLabel(accessibilityLabel)
        // 自绘 NSView，不走 NSButtonCell：彻底避免其 9.5pt 高度固有尺寸约束与 28pt 高度冲突导致按钮越框/挤到右边缘，
        // 同时杜绝图像退化时 AppKit 画系统标题「格式」。
        self.image = Self.symbol(
            names: symbolNames,
            pointSize: hasLabel ? UITheme.labeledSymbolPointSize : tokens.iconSymbolPointSize,
            weight: .medium
        )
        wantsLayer = true
        layer?.cornerRadius = hasLabel ? tokens.labeledButtonCornerRadius : tokens.iconButtonCornerRadius
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
        updateBackground()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: buttonWidth, height: buttonHeight)
    }

    func performClick(_ sender: Any?) {
        guard isEnabled, let action else { return }
        _ = NSApp.sendAction(action, to: target, from: self)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressing = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressing else { return }
        isPressing = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            performClick(self)
        }
    }

    static func symbol(names: [String], pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        for name in names {
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { continue }
            // withSymbolConfiguration 可能返回 nil（符号在当前系统不可用），要继续试下一个候选
            if let configured = image.withSymbolConfiguration(configuration) {
                return configured
            }
        }
        for fallback in ["questionmark.square.dashed", "questionmark"] {
            guard let image = NSImage(systemSymbolName: fallback, accessibilityDescription: nil) else { continue }
            if let configured = image.withSymbolConfiguration(configuration) {
                return configured
            }
        }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    private var iconForeground = NSColor.white
    private var tintedIcon: NSImage?

    private var iconSlotSide: CGFloat { labelText == nil ? 18 : 16 }

    /// 图标与文字的自绘几何：居中成组、固定 5pt 间距；绘制与测试断言共用这一个来源。
    func contentLayout(in rect: NSRect) -> (icon: NSRect, label: NSRect?) {
        let side = iconSlotSide
        guard let labelText, !labelText.isEmpty else {
            return (NSRect(x: (rect.width - side) / 2, y: (rect.height - side) / 2, width: side, height: side), nil)
        }
        let font = labelFont
        let textSize = (labelText as NSString).size(withAttributes: [.font: font])
        let gap: CGFloat = 5
        let groupWidth = side + gap + textSize.width
        let startX = (rect.width - groupWidth) / 2
        let iconRect = NSRect(x: startX, y: (rect.height - side) / 2, width: side, height: side)
        let labelRect = NSRect(x: startX + side + gap, y: (rect.height - textSize.height) / 2, width: textSize.width, height: textSize.height)
        return (iconRect, labelRect)
    }

    override func draw(_ dirtyRect: NSRect) {
        // 不调用 super.draw：底色/圆角/描边由 CALayer 绘制，图标与文字在此自绘。
        let layout = contentLayout(in: bounds)
        tintedIcon?.draw(in: layout.icon)
        if let labelText, let labelRect = layout.label {
            (labelText as NSString).draw(at: labelRect.origin, withAttributes: [
                .font: labelFont,
                .foregroundColor: iconForeground,
            ])
        }
    }

    /// 用 CGContext 将矢量符号一次栅格化为高清定尺寸位图并按 sourceAtop 染色，避免 NSButtonCell 回退画标题。
    private static func tintedImage(_ image: NSImage?, side: CGFloat, color: NSColor) -> NSImage? {
        guard let image, side > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let px = max(32, Int((side * 4).rounded()))
        guard let ctx = BitmapContext.make(width: px, height: px, colorSpace: space) else { return nil }
        let nsctx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsctx
        let natural = image.size
        let inset = CGFloat(px) * 0.05
        let box = CGRect(x: inset, y: inset, width: CGFloat(px) - inset * 2, height: CGFloat(px) - inset * 2)
        let ratio = min(box.width / max(1, natural.width), box.height / max(1, natural.height))
        let drawRect = CGRect(
            x: box.midX - natural.width * ratio / 2,
            y: box.midY - natural.height * ratio / 2,
            width: natural.width * ratio,
            height: natural.height * ratio
        )
        // 用不带 from 的重载：显式传 NSRect.zero 会让带配置尺寸的符号图像解析出错误源矩形
        image.draw(in: drawRect)
        NSGraphicsContext.restoreGraphicsState()

        ctx.setBlendMode(.sourceAtop)
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
        guard let output = ctx.makeImage() else { return nil }
        return NSImage(cgImage: output, size: NSSize(width: side, height: side))
    }

    /// 底色（强调 / 选中 / 悬停 / 默认）走 `layer.backgroundColor`，并用 `CATransaction` 做过渡。
    func updateBackground() {
        let tokens = UITheme.tokens(for: theme)
        let target: CGColor
        let fg: NSColor
        if isAccent {
            target = (isPressing ? tokens.accentPressedFill : (isHovering ? tokens.accentHoverFill : tokens.accentFill)).cgColor
            fg = NSColor.white
        } else if isSelectedState {
            target = tokens.selectedFill.cgColor
            fg = tokens.selectedInk
        } else if isPressing {
            target = UITheme.pressedFill.cgColor
            fg = NSColor.white
        } else if isHovering {
            target = UITheme.hoverFill.cgColor
            fg = NSColor.white
        } else {
            target = NSColor.clear.cgColor
            fg = UITheme.inkDimmed
        }
        if iconForeground != fg || tintedIcon == nil {
            iconForeground = fg
            tintedIcon = Self.tintedImage(image, side: iconSlotSide, color: fg)
            needsDisplay = true
        }
        guard let layer else { return }
        updateHintStroke(on: layer)
        guard let current = layer.backgroundColor else {
            // 首次赋值没有起点色，直接落值（否则会从黑色淡入）
            layer.backgroundColor = target
            return
        }
        guard current != target else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(UITheme.Motion.micro)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        layer.backgroundColor = target
        CATransaction.commit()
    }

    /// 描边只在宽度或颜色真的变化时才写图层（提示描边用强调色；方案 B 的强调按钮用白描边）。
    private func updateHintStroke(on layer: CALayer) {
        let tokens = UITheme.tokens(for: theme)
        let targetWidth: CGFloat
        let targetColor: NSColor?
        if isHinted {
            targetWidth = UITheme.hintStrokeWidth
            targetColor = UITheme.hintStrokeColor
        } else if isAccent {
            targetWidth = tokens.accentOutlineWidth
            targetColor = tokens.accentOutlineColor
        } else {
            targetWidth = 0
            targetColor = nil
        }
        let target = targetColor?.cgColor
        if layer.borderWidth != targetWidth { layer.borderWidth = targetWidth }
        if layer.borderColor != target { layer.borderColor = target }
    }

    /// 可用态（撤销 / 重做）的透明度过渡。
    func setEnabledOpacity(_ value: CGFloat) {
        guard let layer else { return }
        let target = Float(value)
        guard abs(layer.opacity - target) >= 0.001 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(UITheme.Motion.micro)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        layer.opacity = target
        CATransaction.commit()
    }
}

private final class ColorSwatchButton: NSButton {
    let swatch: RGBAColor
    var isSelectedState = false {
        didSet {
            guard isSelectedState != oldValue else { return }
            needsDisplay = true
        }
    }
    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            needsDisplay = true
        }
    }
    /// 按下态：走真实 `mouseDown` / `mouseUp` 事件，底色与悬停底同位置、更实一档。
    private var isPressing = false {
        didSet {
            guard isPressing != oldValue else { return }
            needsDisplay = true
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(color: RGBAColor) {
        self.swatch = color
        super.init(frame: NSRect(x: 0, y: 0, width: 21, height: 22))
        isBordered = false
        title = ""
        refusesFirstResponder = true
        toolTip = "颜色 \(color.hexString)"
        setAccessibilityLabel("颜色 \(color.hexString)")
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 21).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let diameter: CGFloat = 13
        let circle = NSRect(
            x: (bounds.width - diameter) / 2,
            y: (bounds.height - diameter) / 2,
            width: diameter,
            height: diameter
        )
        swatch.nsColor.setFill()
        NSBezierPath(ovalIn: circle).fill()
        UITheme.swatchBorderColor.setStroke()
        let border = NSBezierPath(ovalIn: circle.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.stroke()
        if isSelectedState {
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3.5, dy: -3.5))
            ring.lineWidth = 1.5
            ring.stroke()
        } else if isPressing {
            UITheme.swatchPressedRingColor.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3, dy: -3))
            ring.lineWidth = 1
            ring.stroke()
        } else if isHovering {
            UITheme.swatchHoverRingColor.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3, dy: -3))
            ring.lineWidth = 1
            ring.stroke()
        }
    }

    /// 包住 NSButton 自带的跟踪循环：按下期间保持按下态，抬起（含拖出按钮外再松手）后恢复。
    override func mouseDown(with event: NSEvent) {
        isPressing = true
        displayIfNeeded()
        super.mouseDown(with: event)
        isPressing = false
        displayIfNeeded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class WidthDotButton: NSButton {
    let lineWidth: CGFloat
    var isSelectedState = false {
        didSet {
            guard isSelectedState != oldValue else { return }
            needsDisplay = true
        }
    }
    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            needsDisplay = true
        }
    }
    /// 按下态：走真实 `mouseDown` / `mouseUp` 事件，底色与悬停底同位置、更实一档。
    private var isPressing = false {
        didSet {
            guard isPressing != oldValue else { return }
            needsDisplay = true
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(width: CGFloat, theme: InterfaceTheme = AppSettings.shared.toolbarTheme) {
        self.lineWidth = width
        self.theme = theme
        super.init(frame: NSRect(x: 0, y: 0, width: 21, height: 22))
        isBordered = false
        title = ""
        refusesFirstResponder = true
        toolTip = "线条粗细 \(Int(width)) pt"
        setAccessibilityLabel("线条粗细 \(Int(width))")
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 21).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    private let theme: InterfaceTheme

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let tokens = UITheme.tokens(for: theme)
        if isSelectedState || isHovering || isPressing {
            let fill: NSColor = isSelectedState ? tokens.selectedFill : (isPressing ? UITheme.pressedFill : UITheme.hoverFill)
            fill.setFill()
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: 1, dy: 2),
                xRadius: UITheme.highlightCornerRadius,
                yRadius: UITheme.highlightCornerRadius
            ).fill()
        }
        let height = min(8, max(2, lineWidth))
        let dot = NSRect(
            x: (bounds.width - 12) / 2,
            y: (bounds.height - height) / 2,
            width: 12,
            height: height
        )
        let fg: NSColor = isSelectedState ? tokens.selectedDotInk : UITheme.inkDimmed
        fg.setFill()
        NSBezierPath(roundedRect: dot, xRadius: height / 2, yRadius: height / 2).fill()
    }

    /// 包住 NSButton 自带的跟踪循环：按下期间保持按下态，抬起（含拖出按钮外再松手）后恢复。
    override func mouseDown(with event: NSEvent) {
        isPressing = true
        displayIfNeeded()
        super.mouseDown(with: event)
        isPressing = false
        displayIfNeeded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// 马赛克笔刷粗细圆点：圆点直径按真实笔刷直径比例放大，右侧另有数值标签。
private final class MosaicBrushDotButton: NSButton {
    let lineWidth: CGFloat
    let dotDiameter: CGFloat
    let theme: InterfaceTheme
    var isSelectedState = false {
        didSet {
            guard isSelectedState != oldValue else { return }
            needsDisplay = true
        }
    }
    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            needsDisplay = true
        }
    }
    /// 按下态：走真实 `mouseDown` / `mouseUp` 事件，底色与悬停底同位置、更实一档。
    private var isPressing = false {
        didSet {
            guard isPressing != oldValue else { return }
            needsDisplay = true
        }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(lineWidth: CGFloat, theme: InterfaceTheme) {
        self.lineWidth = lineWidth
        let brush = Annotation.mosaicBrushWidth(lineWidth: lineWidth)
        self.dotDiameter = (brush / 3.6).rounded()
        self.theme = theme
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 22))
        isBordered = false
        title = ""
        refusesFirstResponder = true
        let diameter = Int(brush.rounded())
        toolTip = "笔刷粗细 \(diameter) pt"
        setAccessibilityLabel("马赛克笔刷 \(diameter) pt")
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 28).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let tokens = UITheme.tokens(for: theme)
        if isSelectedState || isHovering || isPressing {
            let fill: NSColor = isSelectedState ? tokens.selectedFill : (isPressing ? UITheme.softPressedFill : UITheme.softHoverFill)
            fill.setFill()
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: 1, dy: 1),
                xRadius: UITheme.brushHighlightCornerRadius,
                yRadius: UITheme.brushHighlightCornerRadius
            ).fill()
        }
        let fg: NSColor = isSelectedState ? tokens.selectedInk : NSColor.white
        fg.setFill()
        let d = dotDiameter
        NSBezierPath(ovalIn: NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)).fill()
    }

    /// 包住 NSButton 自带的跟踪循环：按下期间保持按下态，抬起（含拖出按钮外再松手）后恢复。
    override func mouseDown(with event: NSEvent) {
        isPressing = true
        displayIfNeeded()
        super.mouseDown(with: event)
        isPressing = false
        displayIfNeeded()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// 马赛克模式分段开关：像素马赛克 | 彩色涂鸦。
final class MosaicModeSegmentView: NSView {
    var onSelect: ((MosaicMode) -> Void)?
    private(set) var selectedMode: MosaicMode
    private var hoverIndex = -1
    /// 按下态：与悬停段同一矩形，底色更实一档。
    private var pressIndex = -1
    private var trackingAreaRef: NSTrackingArea?
    private let theme: InterfaceTheme

    override var isFlipped: Bool { true }

    init(selectedMode: MosaicMode, theme: InterfaceTheme) {
        self.selectedMode = selectedMode
        self.theme = theme
        super.init(frame: NSRect(x: 0, y: 0, width: 168, height: 22))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 168).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
        setAccessibilityLabel("马赛克模式")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 当前分段选中项文字色（方案 A/C 为白，方案 B 为深青，与 selectedFill 配套）；绘制直接使用它。
    var selectedLabelColor: NSColor {
        UITheme.tokens(for: theme).selectedInk
    }

    func update(mode: MosaicMode) {
        guard selectedMode != mode else { return }
        selectedMode = mode
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let tokens = UITheme.tokens(for: theme)
        UITheme.segmentTrackFill.setFill()
        NSBezierPath(
            roundedRect: bounds,
            xRadius: UITheme.segmentTrackCornerRadius,
            yRadius: UITheme.segmentTrackCornerRadius
        ).fill()
        let half = (bounds.width - 8) / 2
        for (index, mode) in [MosaicMode.pixel, MosaicMode.doodle].enumerated() {
            let segRect = NSRect(x: 3 + CGFloat(index) * (half + 2), y: 3, width: half, height: bounds.height - 6)
            let isSelected = selectedMode == mode
            if isSelected {
                tokens.selectedFill.setFill()
                NSBezierPath(
                    roundedRect: segRect,
                    xRadius: UITheme.segmentCornerRadius,
                    yRadius: UITheme.segmentCornerRadius
                ).fill()
            } else if pressIndex == index {
                UITheme.segmentPressedFill.setFill()
                NSBezierPath(
                    roundedRect: segRect,
                    xRadius: UITheme.segmentCornerRadius,
                    yRadius: UITheme.segmentCornerRadius
                ).fill()
            } else if hoverIndex == index {
                UITheme.segmentHoverFill.setFill()
                NSBezierPath(
                    roundedRect: segRect,
                    xRadius: UITheme.segmentCornerRadius,
                    yRadius: UITheme.segmentCornerRadius
                ).fill()
            }
            let fg: NSColor
            if isSelected {
                fg = selectedLabelColor
            } else {
                fg = UITheme.segmentIdleLabelColor
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .regular),
                .foregroundColor: fg,
            ]
            let size = (mode.title as NSString).size(withAttributes: attributes)
            (mode.title as NSString).draw(
                at: CGPoint(x: segRect.midX - size.width / 2, y: segRect.midY - size.height / 2),
                withAttributes: attributes
            )
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        pressIndex = local.x < bounds.midX ? 0 : 1
        needsDisplay = true
        let next: MosaicMode = pressIndex == 0 ? .pixel : .doodle
        guard next != selectedMode else { return }
        selectedMode = next
        needsDisplay = true
        onSelect?(next)
    }

    override func mouseUp(with event: NSEvent) {
        guard pressIndex != -1 else { return }
        pressIndex = -1
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let next = local.x < bounds.midX ? 0 : 1
        guard next != hoverIndex else { return }
        hoverIndex = next
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hoverIndex = -1
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

private final class FontSizeButton: NSButton {
    private(set) var fontSize: CGFloat
    var onSelect: ((CGFloat) -> Void)?
    private var isHovering = false {
        didSet { needsDisplay = true }
    }
    /// 按下态：字号菜单弹出期间按钮保持按下底，与悬停底同位置、更实一档。
    private var isPressing = false {
        didSet { needsDisplay = true }
    }
    private var trackingAreaRef: NSTrackingArea?

    // 预设档位覆盖 TextMetrics.clampedFontSize 的完整区间（10–120），避免与钳位上限脱节
    private static let sizes: [CGFloat] = [12, 14, 16, 18, 20, 24, 28, 32, 36, 40, 48, 56, 64, 80, 96, 112, 120]

    init(fontSize: CGFloat) {
        self.fontSize = fontSize
        super.init(frame: NSRect(x: 0, y: 0, width: 68, height: 22))
        isBordered = false
        title = ""
        refusesFirstResponder = true
        toolTip = "文字大小"
        setAccessibilityLabel("字号 \(Int(fontSize))")
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 68).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 68, height: 22) }

    func updateFontSize(_ size: CGFloat) {
        guard abs(size - fontSize) > 0.01 else { return }
        fontSize = size
        setAccessibilityLabel("字号 \(Int(size))")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovering || isPressing {
            let fill: NSColor = isPressing ? UITheme.softPressedFill : UITheme.softHoverFill
            fill.setFill()
            NSBezierPath(
                roundedRect: bounds.insetBy(dx: 1, dy: 1),
                xRadius: UITheme.highlightCornerRadius,
                yRadius: UITheme.highlightCornerRadius
            ).fill()
        }
        let title = "字号 \(Int(fontSize))"
        let attributes: [NSAttributedString.Key: Any] = [
            // 等宽数字：字号是工具栏里唯一每次点击都变的数字，比例数字会让标签宽度随数字跳动
            .font: UITheme.monospacedFont(size: 10.5, weight: .medium),
            .foregroundColor: UITheme.fontSizeLabelColor,
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(
            at: CGPoint(x: 7, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )

        UITheme.chevronStrokeColor.setStroke()
        let chevronX = bounds.width - 11
        let centerY = bounds.midY
        let up = NSBezierPath()
        up.move(to: CGPoint(x: chevronX, y: centerY - 1))
        up.line(to: CGPoint(x: chevronX + 3.5, y: centerY - 4))
        up.line(to: CGPoint(x: chevronX + 7, y: centerY - 1))
        up.lineWidth = 1.1
        up.stroke()
        let down = NSBezierPath()
        down.move(to: CGPoint(x: chevronX, y: centerY + 2))
        down.line(to: CGPoint(x: chevronX + 3.5, y: centerY + 5))
        down.line(to: CGPoint(x: chevronX + 7, y: centerY + 2))
        down.lineWidth = 1.1
        down.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        isPressing = true
        displayIfNeeded()
        presentMenu(at: convert(event.locationInWindow, from: nil))
        isPressing = false
        displayIfNeeded()
    }

    /// 弹出字号菜单：鼠标点击与 ⌘⇧F 快捷键共用
    func presentMenu(at point: CGPoint) {
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        var sizes = Self.sizes
        if !sizes.contains(where: { abs($0 - fontSize) < 0.1 }) {
            sizes.append(fontSize)
            sizes.sort()
        }
        for size in sizes {
            let item = NSMenuItem(
                title: "\(Int(size)) pt",
                action: #selector(chooseSize(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = size
            item.state = abs(size - fontSize) < 0.1 ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: point, in: self)
    }

    @objc private func chooseSize(_ sender: NSMenuItem) {
        guard let number = sender.representedObject as? NSNumber else { return }
        let size = CGFloat(number.doubleValue)
        updateFontSize(size)
        onSelect?(size)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class ToolbarSeparator: NSView {
    init(height: CGFloat = 18) {
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: height))
        wantsLayer = true
        layer?.backgroundColor = UITheme.panelSeparator.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 1).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 方案 C 的分段胶囊舱：把一组工具按钮包在略亮的圆角底面里。
private final class ToolbarPodView: NSView {
    init(buttons: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = UITheme.podCornerRadius
        layer?.backgroundColor = UITheme.podFill.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = UITheme.podSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UITheme.podInsetX),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UITheme.podInsetX),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: UITheme.podInsetY),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -UITheme.podInsetY),
            heightAnchor.constraint(equalToConstant: UITheme.podHeight),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

public final class EditorToolbarView: NSView, MaterialPanelContent {
    public weak var delegate: EditorToolbarDelegate?
    /// 主题变化重建布局完成后回调宿主重新排外框：材质模式下 bar 尺寸由外层约束决定，宿主需要拿到新 intrinsicContentSize
    var onThemeDidRebuild: (() -> Void)?

    var drawsPanelBackground = true {
        didSet {
            guard drawsPanelBackground != oldValue else { return }
            if drawsPanelBackground, let layer {
                UITheme.applyPanelShadow(to: layer)
            } else {
                layer?.shadowOpacity = 0
            }
            needsDisplay = true
        }
    }

    private var toolButtons: [Tool: ToolbarButton] = [:]
    private var colorButtons: [ColorSwatchButton] = []
    private var widthButtons: [WidthDotButton] = []
    private var mosaicWidthButtons: [MosaicBrushDotButton] = []
    private var undoButton: ToolbarButton!
    private var redoButton: ToolbarButton!
    private var fontSizeButton: FontSizeButton!
    private var drawOptionsStack = NSStackView()
    private var textOptionsStack = NSStackView()
    private var mosaicOptionsStack = NSStackView()
    private var mosaicSegment: MosaicModeSegmentView!
    private var mosaicSizeLabel: NSTextField!
    // 内容栈：用于按实际内容算面板尺寸（写死宽高会让按钮溢出面板或宽度不匹配）
    private var contentStack: NSStackView?
    private var contentHeight: CGFloat = 72
    private var contentWidth: CGFloat = 544
    private var fixedInnerWidth: CGFloat = 524
    private var appliedTheme: InterfaceTheme
    private var settingsObserver: NSObjectProtocol?

    private static let tools: [Tool] = [
        .move, .rectangle, .ellipse, .arrow, .pen, .marker, .text, .mosaic, .blur, .number, .eraser,
    ]
    private static let widths: [CGFloat] = [2, 3, 4, 6, 8, 12]
    private static let mosaicWidths: [CGFloat] = Annotation.mosaicLineWidthPresets

    public override var isFlipped: Bool { true }

    public init() {
        appliedTheme = AppSettings.shared.toolbarTheme
        super.init(frame: NSRect(x: 0, y: 0, width: 544, height: 72))
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.masksToBounds = false
        if let layer {
            UITheme.applyPanelShadow(to: layer)
        }
        translatesAutoresizingMaskIntoConstraints = true
        buildLayout()
        update(
            tool: .move,
            color: AppSettings.shared.toolColor,
            lineWidth: AppSettings.shared.toolLineWidth,
            fontSize: AppSettings.shared.toolFontSize,
            showsTextOptions: false,
            isTextEditing: false,
            canUndo: false,
            canRedo: false
        )
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .myPasteSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.appliedTheme != AppSettings.shared.toolbarTheme else { return }
            self.appliedTheme = AppSettings.shared.toolbarTheme
            self.buildLayout()
            self.update(
                tool: self.lastState.tool,
                color: self.lastState.color,
                lineWidth: self.lastState.lineWidth,
                fontSize: self.lastState.fontSize,
                showsTextOptions: self.lastState.showsTextOptions,
                isTextEditing: self.lastState.isTextEditing,
                canUndo: self.lastState.canUndo,
                canRedo: self.lastState.canRedo,
                highlightsTextTool: self.lastState.highlightsTextTool,
                showsMosaicOptions: self.lastState.showsMosaicOptions,
                mosaicMode: self.lastState.mosaicMode,
                mosaicLineWidth: self.lastState.mosaicLineWidth
            )
            if self.translatesAutoresizingMaskIntoConstraints {
                let oldMidX = self.frame.midX
                self.frame.size = self.intrinsicContentSize
                self.frame.origin.x = oldMidX - self.frame.width / 2
            }
            self.onThemeDidRebuild?()
        }
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private struct UpdateState {
        var tool: Tool = .move
        var color: RGBAColor = AppSettings.shared.toolColor
        var lineWidth: CGFloat = AppSettings.shared.toolLineWidth
        var fontSize: CGFloat = AppSettings.shared.toolFontSize
        var showsTextOptions = false
        var isTextEditing = false
        var canUndo = false
        var canRedo = false
        var highlightsTextTool = false
        var showsMosaicOptions = false
        var mosaicMode: MosaicMode = AppSettings.shared.mosaicMode
        var mosaicLineWidth: CGFloat = AppSettings.shared.mosaicLineWidth
    }
    private var lastState = UpdateState()

    public override var intrinsicContentSize: NSSize {
        NSSize(width: contentWidth, height: contentHeight)
    }

    public override func layout() {
        super.layout()
        // 显式给阴影路径：否则 CALayer 要按内容 alpha 逐帧推算阴影
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: layer?.cornerRadius ?? UITheme.panelCornerRadius,
            cornerHeight: layer?.cornerRadius ?? UITheme.panelCornerRadius,
            transform: nil
        )
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard drawsPanelBackground else { return }
        UITheme.drawPanel(in: bounds.insetBy(dx: 0.5, dy: 0.5), radius: layer?.cornerRadius ?? UITheme.panelCornerRadius)
    }

    override public func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    public func update(
        tool: Tool,
        color: RGBAColor,
        lineWidth: CGFloat,
        fontSize: CGFloat,
        showsTextOptions: Bool,
        isTextEditing: Bool,
        canUndo: Bool,
        canRedo: Bool,
        highlightsTextTool: Bool = false,
        showsMosaicOptions: Bool = false,
        mosaicMode: MosaicMode = AppSettings.shared.mosaicMode,
        mosaicLineWidth: CGFloat = AppSettings.shared.mosaicLineWidth
    ) {
        lastState = UpdateState(
            tool: tool, color: color, lineWidth: lineWidth, fontSize: fontSize,
            showsTextOptions: showsTextOptions, isTextEditing: isTextEditing,
            canUndo: canUndo, canRedo: canRedo, highlightsTextTool: highlightsTextTool,
            showsMosaicOptions: showsMosaicOptions, mosaicMode: mosaicMode, mosaicLineWidth: mosaicLineWidth
        )
        for (buttonTool, button) in toolButtons {
            button.isSelectedState = buttonTool == tool
            button.isHinted = highlightsTextTool && buttonTool == .text
        }
        for button in colorButtons {
            button.isSelectedState = button.swatch == color
        }
        let closestWidth = Self.widths.min(by: { abs($0 - lineWidth) < abs($1 - lineWidth) }) ?? lineWidth
        for button in widthButtons {
            button.isSelectedState = button.lineWidth == closestWidth
        }
        let closestMosaic = Self.mosaicWidths.min(by: { abs($0 - mosaicLineWidth) < abs($1 - mosaicLineWidth) }) ?? mosaicLineWidth
        for button in mosaicWidthButtons {
            button.isSelectedState = button.lineWidth == closestMosaic
        }
        mosaicSegment.update(mode: mosaicMode)
        mosaicSizeLabel.stringValue = "笔刷 \(Int(Annotation.mosaicBrushWidth(lineWidth: mosaicLineWidth).rounded())) pt"

        fontSizeButton.updateFontSize(fontSize)
        let textContext = tool == .text || showsTextOptions
        let mosaicContext = !textContext && showsMosaicOptions
        drawOptionsStack.isHidden = textContext || mosaicContext
        textOptionsStack.isHidden = !textContext
        mosaicOptionsStack.isHidden = !mosaicContext

        updateContentSize()

        undoButton.isEnabled = canUndo
        undoButton.setEnabledOpacity(canUndo ? 1 : 0.35)
        redoButton.isEnabled = canRedo
        redoButton.setEnabledOpacity(canRedo ? 1 : 0.35)
    }

    private func makeToolButton(_ tool: Tool) -> ToolbarButton {
        let button = ToolbarButton(
            symbolNames: Self.symbolNames(for: tool),
            tooltip: "\(Self.tooltipTitle(for: tool))\(Self.toolShortcutHint(for: tool))",
            accessibilityLabel: tool.title,
            theme: appliedTheme
        )
        button.target = self
        button.action = #selector(toolClicked(_:))
        button.tag = 100 + (Self.tools.firstIndex(of: tool) ?? 0)
        return button
    }

    private func buildLayout() {
        for subview in subviews { subview.removeFromSuperview() }
        // 直接换新栈：removeArrangedSubview 不会移除 subview，复用旧栈会残留旧按钮
        drawOptionsStack = NSStackView()
        textOptionsStack = NSStackView()
        mosaicOptionsStack = NSStackView()

        let tokens = UITheme.tokens(for: appliedTheme)
        layer?.cornerRadius = tokens.panelCornerRadius
        toolButtons = [:]
        for tool in Self.tools {
            toolButtons[tool] = makeToolButton(tool)
        }

        undoButton = ToolbarButton(
            symbolNames: ["arrow.uturn.backward"],
            tooltip: "撤销\(Self.shortcutHint(for: .undo))",
            accessibilityLabel: "撤销",
            theme: appliedTheme
        )
        redoButton = ToolbarButton(
            symbolNames: ["arrow.uturn.forward"],
            tooltip: "重做\(Self.shortcutHint(for: .redo))",
            accessibilityLabel: "重做",
            theme: appliedTheme
        )
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        redoButton.target = self
        redoButton.action = #selector(redoClicked)

        colorButtons = RGBAColor.palette.map { ColorSwatchButton(color: $0) }
        widthButtons = Self.widths.map { WidthDotButton(width: $0, theme: appliedTheme) }
        mosaicWidthButtons = Self.mosaicWidths.map { MosaicBrushDotButton(lineWidth: $0, theme: appliedTheme) }
        fontSizeButton = FontSizeButton(fontSize: AppSettings.shared.toolFontSize)

        let row1 = NSStackView()
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = tokens.toolRowSpacing
        row1.translatesAutoresizingMaskIntoConstraints = false

        let labeledCopy = tokens.copyButtonShowsLabel
        let copyButton = ToolbarButton(
            symbolNames: ["doc.on.doc"],
            tooltip: "复制\(Self.shortcutHint(for: .copy))",
            accessibilityLabel: "复制",
            theme: appliedTheme,
            labelText: labeledCopy ? "复制" : nil
        )
        copyButton.isAccent = true
        copyButton.target = self
        copyButton.action = #selector(copyClicked)

        let saveButton = ToolbarButton(symbolNames: ["square.and.arrow.down"], tooltip: "保存\(Self.shortcutHint(for: .save))", accessibilityLabel: "保存", theme: appliedTheme)
        let pinButton = ToolbarButton(symbolNames: ["pin"], tooltip: "贴图\(Self.shortcutHint(for: .pin))", accessibilityLabel: "贴图", theme: appliedTheme)
        let extractButton = ToolbarButton(
            symbolNames: ["text.viewfinder", "doc.text.magnifyingglass"],
            tooltip: "提取文字\(Self.shortcutHint(for: .extractText))",
            accessibilityLabel: "提取文字",
            theme: appliedTheme
        )
        let closeButton = ToolbarButton(symbolNames: ["xmark"], tooltip: "取消 (Esc)", accessibilityLabel: "取消", theme: appliedTheme)
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        pinButton.target = self
        pinButton.action = #selector(pinClicked)
        extractButton.target = self
        extractButton.action = #selector(extractTextClicked)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)

        if tokens.groupsToolsInPods {
            let pod1 = ToolbarPodView(
                buttons: [toolButtons[.move]!, toolButtons[.rectangle]!, toolButtons[.ellipse]!, toolButtons[.arrow]!]
            )
            let pod2 = ToolbarPodView(
                buttons: [
                    toolButtons[.pen]!, toolButtons[.marker]!, toolButtons[.text]!, toolButtons[.mosaic]!,
                    toolButtons[.blur]!, toolButtons[.number]!, toolButtons[.eraser]!,
                ]
            )
            let pod3 = ToolbarPodView(buttons: [undoButton, redoButton])
            row1.addArrangedSubview(pod1)
            row1.addArrangedSubview(pod2)
            row1.addArrangedSubview(pod3)
        } else {
            for tool in Self.tools {
                if let button = toolButtons[tool] { row1.addArrangedSubview(button) }
            }
            row1.setCustomSpacing(8, after: toolButtons[.eraser]!)
            row1.addArrangedSubview(separator())
            row1.addArrangedSubview(undoButton)
            row1.addArrangedSubview(redoButton)
            row1.setCustomSpacing(8, after: redoButton)
            row1.addArrangedSubview(separator())
        }

        // 弹性间隔把「复制/保存/贴图/取消」动作组推到行尾：无论第一行工具数与第二行宽度如何，
        // 取消按钮右边缘始终对齐面板内边距（右内边距恒为 10pt），不会贴死或悬空一大截。
        let trailingSpacer = NSView()
        trailingSpacer.translatesAutoresizingMaskIntoConstraints = false
        trailingSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        trailingSpacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        row1.addArrangedSubview(trailingSpacer)
        row1.addArrangedSubview(extractButton)
        row1.addArrangedSubview(copyButton)
        row1.addArrangedSubview(saveButton)
        row1.addArrangedSubview(pinButton)
        row1.setCustomSpacing(6, after: pinButton)
        row1.addArrangedSubview(closeButton)

        let row2 = NSStackView()
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.spacing = 1
        row2.translatesAutoresizingMaskIntoConstraints = false
        row2.heightAnchor.constraint(equalToConstant: 22).isActive = true
        for (index, button) in colorButtons.enumerated() {
            button.target = self
            button.action = #selector(colorClicked(_:))
            button.tag = 300 + index
            row2.addArrangedSubview(button)
        }
        row2.setCustomSpacing(8, after: colorButtons.last!)

        drawOptionsStack.orientation = .horizontal
        drawOptionsStack.alignment = .centerY
        drawOptionsStack.spacing = 1
        drawOptionsStack.translatesAutoresizingMaskIntoConstraints = false
        drawOptionsStack.addArrangedSubview(separator())
        for (index, button) in widthButtons.enumerated() {
            button.target = self
            button.action = #selector(widthClicked(_:))
            button.tag = 400 + index
            drawOptionsStack.addArrangedSubview(button)
        }
        row2.addArrangedSubview(drawOptionsStack)

        textOptionsStack.orientation = .horizontal
        textOptionsStack.alignment = .centerY
        textOptionsStack.spacing = 1
        textOptionsStack.translatesAutoresizingMaskIntoConstraints = false
        textOptionsStack.addArrangedSubview(separator())
        fontSizeButton.onSelect = { [weak self] size in
            guard let self else { return }
            self.delegate?.toolbar(self, perform: .selectFontSize(size))
        }
        fontSizeButton.toolTip = "字号 (⌘⇧F)"
        textOptionsStack.addArrangedSubview(fontSizeButton)
        row2.addArrangedSubview(textOptionsStack)
        textOptionsStack.isHidden = true

        // 马赛克专属行：模式切换 + 4 档笔刷 + 实时笔刷直径数值
        mosaicOptionsStack.orientation = .horizontal
        mosaicOptionsStack.alignment = .centerY
        mosaicOptionsStack.spacing = 2
        mosaicOptionsStack.translatesAutoresizingMaskIntoConstraints = false
        // 每次主题重建都按 appliedTheme 新建分段开关，避免复用实例冻结旧主题导致前景/底色撞色
        mosaicSegment = MosaicModeSegmentView(selectedMode: lastState.mosaicMode, theme: appliedTheme)
        mosaicSegment.onSelect = { [weak self] mode in
            guard let self else { return }
            self.delegate?.toolbar(self, perform: .selectMosaicMode(mode))
        }
        mosaicOptionsStack.addArrangedSubview(mosaicSegment)
        mosaicOptionsStack.setCustomSpacing(8, after: mosaicSegment)
        mosaicOptionsStack.addArrangedSubview(separator())
        for (index, button) in mosaicWidthButtons.enumerated() {
            button.target = self
            button.action = #selector(mosaicWidthClicked(_:))
            button.tag = 500 + index
            mosaicOptionsStack.addArrangedSubview(button)
        }
        let sizeLabel = NSTextField(labelWithString: "笔刷 32 pt")
        sizeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.textColor = UITheme.mosaicSizeLabelColor
        sizeLabel.toolTip = "当前马赛克笔刷直径"
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.widthAnchor.constraint(equalToConstant: 68).isActive = true
        mosaicSizeLabel = sizeLabel
        mosaicOptionsStack.setCustomSpacing(8, after: mosaicWidthButtons.last!)
        mosaicOptionsStack.addArrangedSubview(sizeLabel)
        mosaicOptionsStack.isHidden = true
        row2.addArrangedSubview(mosaicOptionsStack)

        // 末尾弹性间隔：吸收 row2 多出的宽度，防止 drawOptionsStack 被横向拉伸撑出色板与线宽之间的空档；
        // row2 自身 hugging 设为 1，保证外层 content 始终把它拉满到与 row1 相同的左右边界（不再右对齐缩在中间/偏右）。
        let row2Spacer = NSView()
        row2Spacer.translatesAutoresizingMaskIntoConstraints = false
        row2Spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        row2Spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        row2.addArrangedSubview(row2Spacer)
        row2.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        let content = NSStackView(views: [row1, row2])
        content.orientation = .vertical
        content.alignment = .width
        content.spacing = 5
        content.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 7, right: 10)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        contentStack = content
        content.layoutSubtreeIfNeeded()
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // 面板内宽一次性固定为「第一行自然宽」与「马赛克行自然宽」的较大者：
        // 之后切换工具/模式只让尾部弹性间隔伸缩，面板宽度、两行左右边界均不跳动。
        let savedMosaicHidden = mosaicOptionsStack.isHidden
        let savedDrawHidden = drawOptionsStack.isHidden
        let savedTextHidden = textOptionsStack.isHidden
        drawOptionsStack.isHidden = true
        textOptionsStack.isHidden = true
        mosaicOptionsStack.isHidden = false
        row2.layoutSubtreeIfNeeded()
        let mosaicRowInner = row2.fittingSize.width
        mosaicOptionsStack.isHidden = savedMosaicHidden
        drawOptionsStack.isHidden = savedDrawHidden
        textOptionsStack.isHidden = savedTextHidden
        let row1Inner = row1.fittingSize.width
        fixedInnerWidth = max(row1Inner, mosaicRowInner)
        layoutSubtreeIfNeeded()
        updateContentSize()
    }

    /// 直接按第一、二行实测宽度与内容内边距（左右各 10、上 8、下 7、行距 5）计算面板尺寸。
    /// 不用外层 NSStackView 的 fittingSize：vertical leading 栈在测量时会少算右侧 edgeInset，导致「取消」按钮贴死右边缘。
    private func updateContentSize() {
        guard let contentStack, contentStack.arrangedSubviews.count == 2 else { return }
        layoutSubtreeIfNeeded()
        let row1 = contentStack.arrangedSubviews[0]
        let row2 = contentStack.arrangedSubviews[1]
        row1.layoutSubtreeIfNeeded()
        row2.layoutSubtreeIfNeeded()
        let width = fixedInnerWidth + 20
        let height = row1.fittingSize.height + row2.fittingSize.height + contentStack.spacing + 8 + 7
        contentWidth = max(544, ceil(width))
        contentHeight = max(64, ceil(height))
        invalidateIntrinsicContentSize()
    }

    private func separator() -> ToolbarSeparator {
        ToolbarSeparator()
    }

    /// 组合键路径：弹出字号菜单。
    /// 弹出位置要用**字号按钮自身**的坐标（原实现把工具栏坐标当窗口坐标用，菜单会弹偏）。
    public func presentFontSizeMenu() {
        let center = NSPoint(x: fontSizeButton.bounds.midX, y: fontSizeButton.bounds.midY)
        fontSizeButton.presentMenu(at: center)
    }

    private static func symbolNames(for tool: Tool) -> [String] {
        switch tool {
        case .move: return ["arrow.up.and.down.and.arrow.left.and.right", "cursorarrow"]
        case .rectangle: return ["rectangle"]
        case .ellipse: return ["circle"]
        case .arrow: return ["arrow.up.right"]
        case .pen: return ["pencil.tip"]
        case .marker: return ["highlighter"]
        // 注意：textformat / textformat.size 在中文本地化下会被 SF Symbols 本地化成「格式」「大小」二字，character 会变成「字」；
        // 因此用保持拉丁方框图形的 a.square 与恒为线条图形的 text.alignleft，避免文字按钮画成文字标签。
        case .text: return ["a.square", "text.alignleft"]
        case .mosaic: return ["square.grid.3x3.fill", "square.grid.3x3"]
        // 高斯模糊用水滴半填图标，避免原镜头滤镜圆环在小尺寸下与马赛克九宫格混淆
        case .blur: return ["drop.halffull", "drop.fill", "camera.filters"]
        case .number: return ["number.circle", "1.circle"]
        case .eraser: return ["eraser", "delete.left"]
        }
    }

    /// 工具与动作的组合键提示：直接读 SelectionCanvasView 的命令表，不会与实际响应脱节
    private static func toolShortcutHint(for tool: Tool) -> String {
        shortcutHint(for: .tool(tool))
    }

    /// 悬停提示直接写明交互方式，避免把「矩形框选的高斯模糊」当成「自由涂抹的马赛克」
    private static func tooltipTitle(for tool: Tool) -> String {
        switch tool {
        case .mosaic: return "马赛克（自由涂抹）"
        case .blur: return "高斯模糊（矩形框选）"
        default: return tool.title
        }
    }

    private static func shortcutHint(for command: SelectionCanvasView.EditorCommand) -> String {
        guard let entry = SelectionCanvasView.commandShortcuts.first(where: { $0.command == command }) else {
            return ""
        }
        let label = SelectionCanvasView.shortcutLabel(key: entry.key, modifiers: entry.modifiers)
        return " (\(label))"
    }

    @objc private func toolClicked(_ sender: ToolbarButton) {
        let index = sender.tag - 100
        guard index >= 0, index < Self.tools.count else { return }
        delegate?.toolbar(self, perform: .selectTool(Self.tools[index]))
    }

    @objc private func colorClicked(_ sender: NSButton) {
        let index = sender.tag - 300
        guard index >= 0, index < RGBAColor.palette.count else { return }
        delegate?.toolbar(self, perform: .selectColor(RGBAColor.palette[index]))
    }

    @objc private func widthClicked(_ sender: NSButton) {
        let index = sender.tag - 400
        guard index >= 0, index < Self.widths.count else { return }
        delegate?.toolbar(self, perform: .selectLineWidth(Self.widths[index]))
    }

    @objc private func mosaicWidthClicked(_ sender: NSButton) {
        let index = sender.tag - 500
        guard index >= 0, index < Self.mosaicWidths.count else { return }
        delegate?.toolbar(self, perform: .selectLineWidth(Self.mosaicWidths[index]))
    }

    @objc private func undoClicked() {
        delegate?.toolbar(self, perform: .undo)
    }

    @objc private func redoClicked() {
        delegate?.toolbar(self, perform: .redo)
    }

    @objc private func copyClicked() {
        delegate?.toolbar(self, perform: .copy)
    }

    @objc private func saveClicked() {
        delegate?.toolbar(self, perform: .save)
    }

    @objc private func pinClicked() {
        delegate?.toolbar(self, perform: .pin)
    }

    @objc private func extractTextClicked() {
        delegate?.toolbar(self, perform: .extractText)
    }

    @objc private func closeClicked() {
        delegate?.toolbar(self, perform: .close)
    }
}
