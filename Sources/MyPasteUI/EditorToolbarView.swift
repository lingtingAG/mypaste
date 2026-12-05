import AppKit
import MyPasteCore

public enum EditorToolbarAction {
    case selectTool(Tool)
    case selectColor(RGBAColor)
    case selectLineWidth(CGFloat)
    case selectFontSize(CGFloat)
    case undo
    case redo
    case copy
    case save
    case pin
    case close
}

public protocol EditorToolbarDelegate: AnyObject {
    func toolbar(_ toolbar: EditorToolbarView, perform action: EditorToolbarAction)
}

final class ToolbarButton: NSButton {
    var isSelectedState = false {
        didSet { updateBackground() }
    }
    var isAccent = false {
        didSet { updateBackground() }
    }
    /// 引导描边：用户还没用过文字输入时，给文字工具一圈强调色边框。
    /// 描边保留在图层上（`layer.borderWidth`），但**只在提示状态翻转时**才写 ——
    /// `borderWidth` 变化不可 GPU 合成、会触发布局，悬停进出不能反复重写它。
    var isHinted = false {
        didSet {
            updateBackground()
            needsDisplay = true
        }
    }

    private var isHovering = false {
        didSet { updateBackground() }
    }
    /// 测试用：驱动悬停态，验证悬停不会重写提示描边
    var isHoveringForTesting: Bool {
        get { isHovering }
        set { isHovering = newValue }
    }
    /// 最近一次已写入图层的引导描边状态：只有它真的翻转时才改 `borderWidth`
    private var appliedHintState = false
    private var trackingAreaRef: NSTrackingArea?

    init(symbolNames: [String], tooltip: String, accessibilityLabel: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 27, height: 26))
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        setButtonType(.momentaryChange)
        refusesFirstResponder = true
        // 显式清空标题：图像缺失时 AppKit 会改画按钮标题（系统本地化名称），
        // 工具栏上会冒出「格式」这类与功能无关的字样
        title = ""
        self.toolTip = tooltip
        setAccessibilityLabel(accessibilityLabel)
        contentTintColor = .white
        let image = Self.symbol(names: symbolNames, pointSize: 13, weight: .medium)
        self.image = image
        wantsLayer = true
        layer?.cornerRadius = 5
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 27).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSymbols(_ names: [String], selected: Bool) {
        image = Self.symbol(names: names, pointSize: 13, weight: selected ? .semibold : .medium)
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
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    /// 底色（强调 / 选中 / 悬停 / 默认）走 `layer.backgroundColor`，并用 `CATransaction` 做过渡。
    ///
    /// 只对真正变化的颜色做动画：目标色与当前色相同时直接跳过，
    /// 否则每次状态刷新都会触发一次无谓的隐式动画。
    func updateBackground() {
        guard let layer else { return }
        let target: CGColor
        if isAccent {
            target = NSColor.controlAccentColor.withAlphaComponent(isHovering ? 0.95 : 0.85).cgColor
        } else if isSelectedState {
            target = UITheme.selectedFill.cgColor
        } else if isHovering {
            target = UITheme.hoverFill.cgColor
        } else {
            target = NSColor.clear.cgColor
        }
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

    /// 引导描边：只在**提示状态真正翻转**时写 `layer.borderWidth`。
    ///
    /// `borderWidth` 变化不可 GPU 合成、且会触发布局，所以既不能拿来做动画，
    /// 也不能每次状态刷新都重写（悬停进出都会写一次 = 每次都触发布局）。
    /// 保持在图层上（而不是挪进 `draw(_:)` 自绘）是为了让绘制结果与既有版本逐像素一致。
    private func updateHintStroke(on layer: CALayer) {
        guard appliedHintState != isHinted else { return }
        appliedHintState = isHinted
        layer.borderWidth = isHinted ? 1 : 0
        layer.borderColor = isHinted ? NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor : nil
    }

    /// 可用态（撤销 / 重做）的透明度过渡。
    ///
    /// 动 `layer.opacity` 而不是 `alphaValue`：后者会改变 NSButton 自身的绘制路径。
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
        didSet { needsDisplay = true }
    }
    private var isHovering = false {
        didSet { needsDisplay = true }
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
        NSColor.black.withAlphaComponent(0.35).setStroke()
        let border = NSBezierPath(ovalIn: circle.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.stroke()
        if isSelectedState {
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3.5, dy: -3.5))
            ring.lineWidth = 1.5
            ring.stroke()
        } else if isHovering {
            NSColor.white.withAlphaComponent(0.55).setStroke()
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3, dy: -3))
            ring.lineWidth = 1
            ring.stroke()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class WidthDotButton: NSButton {
    let lineWidth: CGFloat
    var isSelectedState = false {
        didSet { needsDisplay = true }
    }
    private var isHovering = false {
        didSet { needsDisplay = true }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(width: CGFloat) {
        self.lineWidth = width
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

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        if isSelectedState || isHovering {
            NSColor.white.withAlphaComponent(isSelectedState ? 0.2 : 0.09).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        let height = min(8, max(2, lineWidth))
        let dot = NSRect(
            x: (bounds.width - 12) / 2,
            y: (bounds.height - height) / 2,
            width: 12,
            height: height
        )
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSBezierPath(roundedRect: dot, xRadius: height / 2, yRadius: height / 2).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class FontSizeButton: NSButton {
    private(set) var fontSize: CGFloat
    var onSelect: ((CGFloat) -> Void)?
    private var isHovering = false {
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

    func updateFontSize(_ size: CGFloat) {
        guard abs(size - fontSize) > 0.01 else { return }
        fontSize = size
        setAccessibilityLabel("字号 \(Int(size))")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovering {
            NSColor.white.withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }
        let title = "字号 \(Int(fontSize))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
        ]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(
            at: CGPoint(x: 7, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )

        NSColor.white.withAlphaComponent(0.42).setStroke()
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
        presentMenu(at: convert(event.locationInWindow, from: nil))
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
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class ToolbarSeparator: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 18))
        wantsLayer = true
        layer?.backgroundColor = UITheme.panelSeparator.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 1).isActive = true
        heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

public final class EditorToolbarView: NSView {
    public weak var delegate: EditorToolbarDelegate?

    private let toolButtons: [Tool: ToolbarButton]
    private let colorButtons: [ColorSwatchButton]
    private let widthButtons: [WidthDotButton]
    private let undoButton: ToolbarButton
    private let redoButton: ToolbarButton
    private let fontSizeButton: FontSizeButton
    private let drawOptionsStack = NSStackView()
    private let textOptionsStack = NSStackView()
    // 内容栈：用于按实际内容算面板高度（写死高度会让按钮溢出面板）
    private var contentStack: NSStackView?
    private var contentHeight: CGFloat = 72

    private static let tools: [Tool] = [
        .move, .rectangle, .ellipse, .arrow, .pen, .marker, .text, .mosaic, .blur, .number, .eraser,
    ]
    private static let widths: [CGFloat] = [2, 3, 4, 6, 8, 12]

    public override var isFlipped: Bool { true }

    public init() {
        var builtToolButtons: [Tool: ToolbarButton] = [:]
        for tool in Self.tools {
            builtToolButtons[tool] = ToolbarButton(
                symbolNames: Self.symbolNames(for: tool),
                tooltip: "\(tool.title)\(Self.toolShortcutHint(for: tool))",
                accessibilityLabel: tool.title
            )
        }
        toolButtons = builtToolButtons
        colorButtons = RGBAColor.palette.map { ColorSwatchButton(color: $0) }
        widthButtons = Self.widths.map { WidthDotButton(width: $0) }
        undoButton = ToolbarButton(
            symbolNames: ["arrow.uturn.backward"],
            tooltip: "撤销\(Self.shortcutHint(for: .undo))",
            accessibilityLabel: "撤销"
        )
        redoButton = ToolbarButton(
            symbolNames: ["arrow.uturn.forward"],
            tooltip: "重做\(Self.shortcutHint(for: .redo))",
            accessibilityLabel: "重做"
        )
        fontSizeButton = FontSizeButton(fontSize: AppSettings.shared.toolFontSize)
        super.init(frame: NSRect(x: 0, y: 0, width: 544, height: 72))

        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = UITheme.panelCornerRadius
        layer?.masksToBounds = false
        // 面板投影：工具栏浮在截图内容之上，需要一层阴影才能和内容分离开
        if let layer {
            UITheme.applyPanelShadow(to: layer)
        }
        translatesAutoresizingMaskIntoConstraints = true
        setupLayout()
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
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 544, height: contentHeight)
    }

    /// 内容是否完全落在面板内（回归测试）：
    /// 移除底部说明行后若面板高度写死过小，按钮会溢出圆角面板
    var contentFitsPanel: Bool {
        guard let contentStack else { return true }
        contentStack.layoutSubtreeIfNeeded()
        return contentStack.frame.height <= bounds.height + 0.5
    }

    /// 工具按钮中符号解析失败的个数（回归测试：符号缺失会显示成系统本地化名称）
    var missingToolSymbolCount: Int {
        toolButtons.values.filter { $0.image == nil }.count
    }

    /// 按钮提示文案（回归测试：撤销 / 重做等提示必须来自命令表，不能硬编码）
    var buttonTooltips: [String] {
        [undoButton, redoButton].map { $0.toolTip ?? "" }
            + toolButtons.values.map { $0.toolTip ?? "" }
    }

    /// 撤销 / 重做按钮（回归测试：不可用态的透明度过渡）
    var undoButtonForTesting: ToolbarButton { undoButton }
    var redoButtonForTesting: ToolbarButton { redoButton }

    public override func layout() {
        super.layout()
        // 显式给阴影路径：否则 CALayer 要按内容 alpha 逐帧推算阴影
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: UITheme.panelCornerRadius,
            cornerHeight: UITheme.panelCornerRadius,
            transform: nil
        )
    }

    public override func draw(_ dirtyRect: NSRect) {
        UITheme.drawPanel(in: bounds.insetBy(dx: 0.5, dy: 0.5))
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
        highlightsTextTool: Bool = false
    ) {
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
        fontSizeButton.updateFontSize(fontSize)
        let textContext = tool == .text || showsTextOptions
        drawOptionsStack.isHidden = textContext
        textOptionsStack.isHidden = !textContext
        undoButton.isEnabled = canUndo
        undoButton.setEnabledOpacity(canUndo ? 1 : 0.35)
        redoButton.isEnabled = canRedo
        redoButton.setEnabledOpacity(canRedo ? 1 : 0.35)
    }

    private func setupLayout() {
        let row1 = NSStackView()
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = 2
        row1.translatesAutoresizingMaskIntoConstraints = false

        for tool in Self.tools {
            guard let button = toolButtons[tool] else { continue }
            button.target = self
            button.action = #selector(toolClicked(_:))
            button.tag = 100 + (Self.tools.firstIndex(of: tool) ?? 0)
            row1.addArrangedSubview(button)
        }
        row1.setCustomSpacing(8, after: toolButtons[.eraser]!)
        row1.addArrangedSubview(separator())
        row1.addArrangedSubview(undoButton)
        row1.addArrangedSubview(redoButton)
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        redoButton.target = self
        redoButton.action = #selector(redoClicked)
        row1.setCustomSpacing(8, after: redoButton)
        row1.addArrangedSubview(separator())

        let copyButton = ToolbarButton(symbolNames: ["doc.on.doc"], tooltip: "复制\(Self.shortcutHint(for: .copy))", accessibilityLabel: "复制")
        let saveButton = ToolbarButton(symbolNames: ["square.and.arrow.down"], tooltip: "保存\(Self.shortcutHint(for: .save))", accessibilityLabel: "保存")
        let pinButton = ToolbarButton(symbolNames: ["pin"], tooltip: "贴图\(Self.shortcutHint(for: .pin))", accessibilityLabel: "贴图")
        let closeButton = ToolbarButton(symbolNames: ["xmark"], tooltip: "取消 (Esc)", accessibilityLabel: "取消")
        copyButton.isAccent = true
        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        pinButton.target = self
        pinButton.action = #selector(pinClicked)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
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
        drawOptionsStack.setCustomSpacing(6, after: widthButtons.last!)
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

        let content = NSStackView(views: [row1, row2])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 5
        content.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 7, right: 10)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        contentStack = content
        // 按内容实测高度，底部说明行移除后不再写死数值
        content.layoutSubtreeIfNeeded()
        contentHeight = max(64, content.fittingSize.height)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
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
        case .text: return ["textformat", "character", "textformat.alt"]
        case .mosaic: return ["square.grid.3x3.fill", "square.grid.3x3"]
        case .blur: return ["camera.filters", "drop.halffull", "drop.fill"]
        case .number: return ["number.circle", "1.circle"]
        case .eraser: return ["eraser", "delete.left"]
        }
    }

    /// 工具与动作的组合键提示：直接读 SelectionCanvasView 的命令表，不会与实际响应脱节
    private static func toolShortcutHint(for tool: Tool) -> String {
        shortcutHint(for: .tool(tool))
    }

    private static func shortcutHint(for command: SelectionCanvasView.EditorCommand) -> String {
        guard let entry = SelectionCanvasView.commandShortcuts.first(where: { $0.command == command }) else {
            return ""
        }
        let label = SelectionCanvasView.shortcutLabel(key: entry.key, modifiers: entry.modifiers)
        return " (\(label))"
    }

    @objc private func toolClicked(_ sender: NSButton) {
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

    @objc private func closeClicked() {
        delegate?.toolbar(self, perform: .close)
    }
}
