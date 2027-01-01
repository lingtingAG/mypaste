import AppKit
import MyPasteCore
import ServiceManagement

final class PreferencesWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }
}

private final class PreferencesRootView: NSView {
    override var isFlipped: Bool { true }
}

/// 设置窗口的视觉规范：冷石浅色底 + 墨色文字 + 单一深青强调色。
///
/// 方向来自应用自己的主要表面：截图覆盖层是近黑底、白色描边、精确的选区线。
/// 设置窗口过去用暖米白 + 陶土橙，那是被模型默认偏爱的配色，与覆盖层不是同一套语言；
/// 现在改成冷石底与墨色文字，只保留一个深青强调色用于「当前选中 / 主操作」。
/// 固定浅色、不跟随系统深色：设置是「阅读与配置」场景。
/// internal：`ShortcutRecorderButton` 也在设置窗口里用，必须和按钮 / 弹出框同一套色。
enum PrefsTheme {
    /// 页面底：冷石浅灰，比纯白耐看，且让浮在上面的控件有层次
    static let windowBackground = NSColor(srgbRed: 0.961, green: 0.965, blue: 0.973, alpha: 1)
    /// 侧边栏：比页面底深一档的冷灰，靠明度区分主次而不是靠描边
    static let sidebarBackground = NSColor(srgbRed: 0.925, green: 0.933, blue: 0.949, alpha: 1)
    /// 分组面板：只比页面底亮一点的面（surface tint），不画描边
    static let cardBackground = NSColor(srgbRed: 0.992, green: 0.994, blue: 0.998, alpha: 1)
    /// 发丝分隔线（行之间、页脚）
    static let separator = NSColor(srgbRed: 0.894, green: 0.906, blue: 0.925, alpha: 1)
    /// 控件描边：比发丝线深一档。按钮 / 录制框 / 弹出框靠它才看得出边界。
    static let controlBorder = NSColor(srgbRed: 0.835, green: 0.851, blue: 0.878, alpha: 1)
    /// 滚动条滑块：中性灰（≈ tertiaryText 半透明），不用系统冷灰
    static let scrollerKnob = NSColor(srgbRed: 0.478, green: 0.510, blue: 0.561, alpha: 0.7)
    /// 正文墨色：在页面底上对比度 ≈ 15:1
    static let primaryText = NSColor(srgbRed: 0.078, green: 0.086, blue: 0.102, alpha: 1)
    /// 次要文字：对比度 ≈ 6.3:1（AA）
    static let secondaryText = NSColor(srgbRed: 0.333, green: 0.361, blue: 0.408, alpha: 1)
    /// 三级文字（禁用态、注脚）：对比度 ≈ 4.6:1（AA）
    static let tertiaryText = NSColor(srgbRed: 0.478, green: 0.510, blue: 0.561, alpha: 1)
    /// 唯一强调色：深青。只用于「当前选中 / 主操作」，不用于装饰
    static let accent = NSColor(srgbRed: 0.043, green: 0.431, blue: 0.412, alpha: 1)
    static let accentPressed = NSColor(srgbRed: 0.035, green: 0.349, blue: 0.333, alpha: 1)
    static let switchOff = NSColor(srgbRed: 0.788, green: 0.808, blue: 0.839, alpha: 1)
    /// 次按钮底色：比面板底深一档的冷灰，放在面板上才看得出是按钮
    static let secondaryFill = NSColor(srgbRed: 0.933, green: 0.941, blue: 0.957, alpha: 1)
    static let secondaryHoverFill = NSColor(srgbRed: 0.894, green: 0.906, blue: 0.925, alpha: 1)
    static var accentSoft: NSColor { accent.withAlphaComponent(0.12) }
    static var hoverFill: NSColor { NSColor.black.withAlphaComponent(0.045) }

    static let cardCornerRadius: CGFloat = 10
    static let controlCornerRadius: CGFloat = 7
    /// 控件统一高度：次按钮 / 录制框 / 弹出框同高，一行里并排才齐
    static let controlHeight: CGFloat = 26

    /// 标题字体：系统无衬线。工具类界面不需要第二套展示字体，
    /// 层级靠字重与颜色区分，不靠换字体。
    static func display(size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }
}

/// 主题滚动条：覆盖式（不占布局宽度、滚动时才浮现），滑块用主题暖灰而不是系统冷灰。
/// 系统旧式滚动条是 17pt 宽的灰槽，会挤掉内容区宽度并在暖色窗口里显得突兀。
///
/// 覆盖式的可见性由这里自己管：AppKit 只在滚动期间调用 `draw(_:)`，
/// 其余时刻（切页、窗口重绘）若照画就会留下一条不该有的滑块，所以按"最近一次滚动"算透明度。
final class PrefsScroller: NSScroller {
    /// 强制覆盖式：实测在 NSScroller 子类上给 `scrollerStyle` 赋值（init 内或外部）都不生效，
    /// 只有覆写 getter 才会走覆盖式几何（6pt 细滑块、不占布局宽度）。
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = newValue }
    }

    private var lastActivity = Date.distantPast
    private var fadeTimer: Timer?
    private var boundsObserver: NSObjectProtocol?
    private var trackingAreaRef: NSTrackingArea?
    private static let holdDuration: TimeInterval = 1.0
    private static let fadeDuration: TimeInterval = 0.3

    deinit {
        fadeTimer?.invalidate()
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer = boundsObserver {
            NotificationCenter.default.removeObserver(observer)
            boundsObserver = nil
        }
        fadeTimer?.invalidate()
        fadeTimer = nil
        lastActivity = .distantPast
        // 滚动（含拖动滑块）都会改裁剪视图的 bounds；布局阶段的 doubleValue 变动不算用户滚动
        guard let clipView = (superview as? NSScrollView)?.contentView else { return }
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            self?.noteActivity()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        // 与系统一致：指针移到滚动条区域就浮现滑块，方便直接拖动
        trackingAreaRef = HoverTracking.install(
            on: self,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        )
    }

    override func mouseEntered(with event: NSEvent) { noteActivity() }

    override func mouseDown(with event: NSEvent) {
        noteActivity()
        super.mouseDown(with: event)
    }

    private func noteActivity() {
        lastActivity = Date()
        needsDisplay = true
        guard fadeTimer == nil else { return }
        // 淡出期间持续重绘；用 common 模式，滚动追踪期间也能跑
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.needsDisplay = true
            if self.knobAlpha <= 0 {
                self.fadeTimer?.invalidate()
                self.fadeTimer = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    private var knobAlpha: CGFloat {
        let elapsed = Date().timeIntervalSince(lastActivity)
        if elapsed <= Self.holdDuration { return 1 }
        return max(0, 1 - CGFloat((elapsed - Self.holdDuration) / Self.fadeDuration))
    }

    /// 整块自绘：覆盖式滚动条不走 `drawKnob()`（实测 AppKit 在 `draw(_:)` 里自己画滑块），
    /// 所以这里不调 super——系统灰槽与系统滑块都不出现，只剩主题滑块。
    override func draw(_ dirtyRect: NSRect) {
        // 内容不足一屏时没有可滚动的范围，不画任何东西
        guard isEnabled, knobProportion > 0, knobProportion < 1 else { return }
        let alpha = knobAlpha
        guard alpha > 0 else { return }
        drawKnob(alpha: alpha)
    }

    override func drawKnob() {
        drawKnob(alpha: 1)
    }

    private func drawKnob(alpha: CGFloat) {
        let knob = rect(for: .knob)
        guard knob.width > 0, knob.height > 0 else { return }
        // 覆盖式滑块本身已是 6pt 细条；万一样式回落到旧式（11pt），也只画同样宽的细条
        let width = min(knob.width, 6)
        let bar = NSRect(
            x: knob.midX - width / 2,
            y: knob.minY,
            width: width,
            height: knob.height
        )
        let path = NSBezierPath(
            roundedRect: bar,
            xRadius: bar.width / 2,
            yRadius: bar.width / 2
        )
        PrefsTheme.scrollerKnob.withAlphaComponent(PrefsTheme.scrollerKnob.alphaComponent * alpha).setFill()
        path.fill()
    }

    /// 不画轨道：暖米白底上留一条灰槽会显脏
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

/// 强制覆盖式滚动条的滚动视图：滚动视图自己的 `scrollerStyle` 也得覆写，
/// 否则它仍按旧式给滚动条留 17pt 布局宽度（文档比可视区宽，触控板能横向拖动内容）。
final class PrefsScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = newValue }
    }
}

/// 主题弹出框：与次按钮同一套底色 / 描边 / 高度，
/// 系统弹出框的冷灰渐变边框混进暖色卡片会像另一个应用。
final class PrefsPopUpButton: NSPopUpButton {
    init() {
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        layer?.cornerRadius = PrefsTheme.controlCornerRadius
        layer?.backgroundColor = PrefsTheme.secondaryFill.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = PrefsTheme.controlBorder.cgColor
        controlSize = .regular
        font = NSFont.systemFont(ofSize: 13, weight: .regular)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: PrefsTheme.controlHeight).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 选中项变化后重刷标题颜色：系统标题默认是 labelColor，与主题正文色不一致
    func refreshTitle() {
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: isEnabled ? PrefsTheme.primaryText : PrefsTheme.tertiaryText,
            ]
        )
    }

    override func selectItem(at index: Int) {
        super.selectItem(at: index)
        refreshTitle()
    }

    override var isEnabled: Bool {
        didSet { refreshTitle() }
    }
}

/// 分组面板：只比页面底亮一点的面（surface tint），**不画描边**，行之间用内缩分隔线。
/// 分组靠明度与留白，不靠边框盒子；控件自己保留描边，边界才分得清。
/// 只负责画底板，行内容由调用方用 `addRow` 追加。
private final class SettingsCardView: NSView {
    private let stack = NSStackView()
    private var rowCount = 0

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        layer?.backgroundColor = PrefsTheme.cardBackground.cgColor
        layer?.cornerRadius = PrefsTheme.cardCornerRadius
        layer?.borderWidth = 0
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 追加一行；第一行之外自动插入分隔线。
    func addRow(_ view: NSView) {
        if rowCount > 0 {
            let rule = NSView()
            rule.wantsLayer = true
            rule.layer?.backgroundColor = PrefsTheme.separator.cgColor
            rule.translatesAutoresizingMaskIntoConstraints = false
            rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
            stack.addArrangedSubview(rule)
            NSLayoutConstraint.activate([
                rule.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 16),
                rule.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -16),
            ])
        }
        stack.addArrangedSubview(view)
        rowCount += 1
    }
}

/// 侧边栏导航项：图标 + 标题，选中态用强调色底板，悬停有轻微底色。
private final class SettingsNavItem: NSView {
    private let title: String
    private let symbolName: String
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var trackingAreaRef: NSTrackingArea?
    private var isHovering = false {
        didSet { updateAppearance(animated: true) }
    }

    var isSelected = false {
        didSet { updateAppearance(animated: true) }
    }
    var onClick: (() -> Void)?

    override var isFlipped: Bool { true }

    init(title: String, symbolName: String) {
        self.title = title
        self.symbolName = symbolName
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = PrefsTheme.controlCornerRadius
        translatesAutoresizingMaskIntoConstraints = false

        iconView.image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: title
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        )
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        label.stringValue = title
        label.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
        ])
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func mouseDown(with event: NSEvent) { onClick?() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateAppearance(animated: Bool) {
        let fill: NSColor
        if isSelected {
            fill = PrefsTheme.accentSoft
        } else if isHovering {
            fill = PrefsTheme.hoverFill
        } else {
            fill = .clear
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? UITheme.Motion.micro : 0)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        layer?.backgroundColor = fill.cgColor
        CATransaction.commit()
        label.textColor = isSelected ? PrefsTheme.accent : PrefsTheme.primaryText
        iconView.contentTintColor = isSelected ? PrefsTheme.accent : PrefsTheme.secondaryText
    }
}

/// 自绘开关：轨道与滑块都是图层，切换时带过渡动画（系统 NSSwitch 无法改成主题强调色）。
private final class SettingsSwitch: NSView {
    private static let knobInset: CGFloat = 2
    private static let knobSize: CGFloat = 18

    private let track = CALayer()
    private let knob = CALayer()

    var isOn: Bool {
        didSet { updateLayers(animated: true) }
    }
    var onToggle: ((Bool) -> Void)?

    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 22) }

    init(isOn: Bool) {
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 22))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        track.cornerRadius = 11
        knob.cornerRadius = Self.knobSize / 2
        knob.backgroundColor = NSColor.white.cgColor
        knob.shadowColor = NSColor.black.cgColor
        knob.shadowOpacity = 0.18
        knob.shadowRadius = 2
        knob.shadowOffset = CGSize(width: 0, height: -1)
        layer?.addSublayer(track)
        layer?.addSublayer(knob)
        setAccessibilityLabel("开关")
        updateLayers(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        updateLayers(animated: false)
    }

    override func mouseDown(with event: NSEvent) {
        isOn.toggle()
        onToggle?(isOn)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func updateLayers(animated: Bool) {
        let width = bounds.width > 1 ? bounds.width : 38
        let height = bounds.height > 1 ? bounds.height : 22
        let knobX = isOn ? width - Self.knobSize - Self.knobInset : Self.knobInset
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? UITheme.Motion.micro : 0)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        track.frame = CGRect(x: 0, y: 0, width: width, height: height)
        track.backgroundColor = (isOn ? PrefsTheme.accent : PrefsTheme.switchOff).cgColor
        knob.frame = CGRect(
            x: knobX,
            y: (height - Self.knobSize) / 2,
            width: Self.knobSize,
            height: Self.knobSize
        )
        CATransaction.commit()
    }
}

/// 主题按钮：主按钮是陶土橙实心，次按钮是暖白底 + 描边，悬停都有过渡。
private final class SettingsButton: NSButton {
    enum Style {
        case primary
        case secondary
    }

    private let style: Style
    private var isHovering = false {
        didSet { updateAppearance(animated: true) }
    }
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, style: Style, target: AnyObject?, action: Selector) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        refusesFirstResponder = true
        wantsLayer = true
        layer?.cornerRadius = PrefsTheme.controlCornerRadius
        font = NSFont.systemFont(ofSize: 13, weight: .medium)
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        updateAppearance(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// 无边框按钮的固有尺寸只有文字本身：不给内边距，文字会贴到圆角描边上
    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(
            width: base.width + 28,
            height: max(PrefsTheme.controlHeight, base.height + 10)
        )
    }

    /// 改标题后要重刷主题色：标题颜色是通过 `attributedTitle` 画的，只改 `title` 不会带上颜色
    func setTitleText(_ text: String) {
        title = text
        updateAppearance(animated: false)
    }

    private func updateAppearance(animated: Bool) {
        let background: NSColor
        let textColor: NSColor
        switch style {
        case .primary:
            background = isHovering ? PrefsTheme.accentPressed : PrefsTheme.accent
            textColor = .white
        case .secondary:
            background = isHovering ? PrefsTheme.secondaryHoverFill : PrefsTheme.secondaryFill
            textColor = PrefsTheme.primaryText
        }
        let borderWidth: CGFloat = style == .secondary ? 1 : 0
        if layer?.borderWidth != borderWidth {
            // borderWidth 不可 GPU 合成，悬停只该过渡底色
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.borderWidth = borderWidth
            layer?.borderColor = PrefsTheme.controlBorder.cgColor
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? UITheme.Motion.micro : 0)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        layer?.backgroundColor = background.cgColor
        CATransaction.commit()
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: textColor,
            ]
        )
    }
}

/// 主题选择卡片：直观展示三套现成主题（图标 + 名称 + 迷你工具条预览），点击即切换。
private final class ThemeOptionCardView: NSView {
    let theme: InterfaceTheme
    var isSelected = false { didSet { needsDisplay = true } }
    private var isHovering = false { didSet { needsDisplay = true } }
    var onSelect: ((InterfaceTheme) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(theme: InterfaceTheme) {
        self.theme = theme
        super.init(frame: .zero)
        setAccessibilityLabel("主题 \(theme.title)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let bg: NSColor = isSelected ? PrefsTheme.accentSoft : (isHovering ? PrefsTheme.secondaryHoverFill : PrefsTheme.secondaryFill)
        bg.setFill()
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        card.fill()
        (isSelected ? PrefsTheme.accent : PrefsTheme.controlBorder).setStroke()
        card.lineWidth = isSelected ? 1.6 : 1
        card.stroke()

        // 菜单栏图标（放大预览）
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: 12, y: 11)
            context.scaleBy(x: 1.35, y: 1.35)
            (isSelected ? PrefsTheme.accent : PrefsTheme.primaryText).set()
            MenuBarIcon.draw(in: context, theme: theme)
            context.restoreGState()
        }

        // 短标题：避免「方案 A · 取景框」在 184pt 卡片里与图标挤在一起
        let shortTitle: String
        switch theme {
        case .viewfinder: shortTitle = "A · 取景框"
        case .crosshair: shortTitle = "B · 十字准星"
        case .stack: shortTitle = "C · 叠层卡片"
        }
        (shortTitle as NSString).draw(
            at: CGPoint(x: 44, y: 18),
            withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: isSelected ? PrefsTheme.accent : PrefsTheme.primaryText]
        )
        (theme.summary as NSString).draw(
            at: CGPoint(x: 12, y: 48),
            withAttributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .regular), .foregroundColor: PrefsTheme.secondaryText]
        )

        // 迷你工具栏预览条
        let miniBar = NSRect(x: 12, y: 72, width: 96, height: 20)
        NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1).setFill()
        NSBezierPath(roundedRect: miniBar, xRadius: theme == .crosshair ? 7 : 5, yRadius: theme == .crosshair ? 7 : 5).fill()
        for index in 0..<3 {
            let bRect = NSRect(x: miniBar.minX + 5 + CGFloat(index) * 14, y: miniBar.minY + 4, width: 11, height: 12)
            if index == 1 {
                (theme == .crosshair ? NSColor.white : PrefsTheme.accent).setFill()
            } else {
                NSColor.white.withAlphaComponent(0.16).setFill()
            }
            NSBezierPath(roundedRect: bRect, xRadius: 3, yRadius: 3).fill()
        }
        if theme == .crosshair {
            PrefsTheme.accent.setFill()
            NSRect(x: miniBar.minX + 24, y: miniBar.minY + 8, width: 3, height: 4).fill()
        }
        PrefsTheme.accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: miniBar.maxX - 28, y: miniBar.minY + 3, width: 23, height: 14), xRadius: theme == .crosshair ? 7 : 4, yRadius: theme == .crosshair ? 7 : 4).fill()
    }

    override func mouseUp(with event: NSEvent) { onSelect?(theme) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
}

private final class ThemePickerView: NSView {
    private let cards: [ThemeOptionCardView]
    private(set) var selectedTheme: InterfaceTheme

    override var isFlipped: Bool { true }

    init(selected: InterfaceTheme, onSelect: @escaping (InterfaceTheme) -> Void) {
        self.selectedTheme = selected
        let themes: [InterfaceTheme] = [.viewfinder, .crosshair, .stack]
        cards = themes.map { ThemeOptionCardView(theme: $0) }
        super.init(frame: NSRect(x: 0, y: 0, width: 576, height: 104))
        translatesAutoresizingMaskIntoConstraints = false
        let cardWidth: CGFloat = (576 - 24) / 3
        for (index, card) in cards.enumerated() {
            card.frame = NSRect(x: CGFloat(index) * (cardWidth + 12), y: 0, width: cardWidth, height: 104)
            card.isSelected = card.theme == selected
            card.onSelect = onSelect
            addSubview(card)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 576, height: 104) }

    func setSelected(_ theme: InterfaceTheme) {
        selectedTheme = theme
        for card in cards { card.isSelected = card.theme == theme }
    }
}

/// 键帽 + 动作说明对：自绘、不设置省略号（`draw(at:)` 永不截断），自然宽度由 `intrinsicContentSize` 给出。
final class UsageShortcutPairView: NSView {
    private(set) var keyText: String
    let labelText: String
    private let keycapWidth: CGFloat
    private let labelFontSize: CGFloat

    override var isFlipped: Bool { true }

    init(key: String, name: String, keycapWidth: CGFloat, labelFontSize: CGFloat = 12.5) {
        self.keyText = key
        self.labelText = name
        self.keycapWidth = keycapWidth
        self.labelFontSize = labelFontSize
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setKey(_ key: String) {
        guard keyText != key else { return }
        keyText = key
        needsDisplay = true
    }

    private var labelFont: NSFont { NSFont.systemFont(ofSize: labelFontSize, weight: .regular) }
    private var keyFont: NSFont { NSFont.monospacedSystemFont(ofSize: 11, weight: .medium) }

    private var labelOriginX: CGFloat { keycapWidth + 10 }

    /// 完整画出说明文字且不超出列宽所需的宽度（末尾 2pt 为右留白）。
    /// 与下方 draw(_:) 使用同一组 labelFont / labelOriginX，改动文字留白时两者紧邻同步修改。
    override var intrinsicContentSize: NSSize {
        let labelWidth = (labelText as NSString).size(withAttributes: [.font: labelFont]).width
        return NSSize(width: labelOriginX + labelWidth + 2, height: 28)
    }

    /// 列宽溢出检查 = intrinsicContentSize.width - bounds.width（调用方不得另行复制字体或留白参数）。
    override func draw(_ dirtyRect: NSRect) {
        let capRect = NSRect(x: 0, y: (bounds.height - 24) / 2, width: keycapWidth, height: 24)
        NSColor(srgbRed: 0.949, green: 0.957, blue: 0.969, alpha: 1).setFill()
        NSBezierPath(roundedRect: capRect, xRadius: 5, yRadius: 5).fill()
        NSColor(srgbRed: 0.84, green: 0.855, blue: 0.88, alpha: 1).setStroke()
        let border = NSBezierPath(roundedRect: capRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        border.lineWidth = 1
        border.stroke()

        let keySize = (keyText as NSString).size(withAttributes: [.font: keyFont])
        (keyText as NSString).draw(
            at: CGPoint(x: capRect.midX - keySize.width / 2, y: capRect.midY - keySize.height / 2),
            withAttributes: [.font: keyFont, .foregroundColor: PrefsTheme.primaryText]
        )

        let labelSize = (labelText as NSString).size(withAttributes: [.font: labelFont])
        (labelText as NSString).draw(
            at: CGPoint(x: labelOriginX, y: (bounds.height - labelSize.height) / 2),
            withAttributes: [.font: labelFont, .foregroundColor: PrefsTheme.primaryText]
        )
    }
}

/// 固定列宽的快捷键网格：支持「列优先」填充，让每一列正好对应文档里的一组顺序。
final class UsageGridView: NSView {
    private let columns: Int
    private let keycapWidth: CGFloat
    private let columnGap: CGFloat
    private let rowStep: CGFloat
    private(set) var pairs: [UsageShortcutPairView] = []

    override var isFlipped: Bool { true }

    /// 只指定列数，行数由条目数向上取整推出——数学上保证所有条目都能放进 columns × rows，不静默丢弃。
    init(
        items: [(key: String, name: String)],
        columns: Int,
        keycapWidth: CGFloat,
        totalWidth: CGFloat = 576,
        labelFontSize: CGFloat = 12.5
    ) {
        self.columns = max(1, columns)
        self.keycapWidth = keycapWidth
        self.columnGap = 16
        self.rowStep = 32
        super.init(frame: .zero)

        let rows = max(1, Int(ceil(Double(max(items.count, 1)) / Double(self.columns))))
        let pairWidth = (totalWidth - columnGap * CGFloat(self.columns - 1)) / CGFloat(self.columns)
        for (index, item) in items.enumerated() {
            let col = index / rows
            let row = index % rows
            precondition(col < self.columns, "网格列数不足：不应发生，行数按 ceil(count/columns) 计算")
            let pair = UsageShortcutPairView(
                key: item.key, name: item.name,
                keycapWidth: keycapWidth, labelFontSize: labelFontSize
            )
            pair.frame = NSRect(
                x: CGFloat(col) * (pairWidth + columnGap),
                y: CGFloat(row) * rowStep,
                width: pairWidth,
                height: 28
            )
            addSubview(pair)
            pairs.append(pair)
        }
        frame = NSRect(x: 0, y: 0, width: totalWidth, height: CGFloat(rows) * rowStep)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { frame.size }

    func updateKeys(_ keys: [String]) {
        guard keys.count == pairs.count else { return }
        for (pair, key) in zip(pairs, keys) { pair.setKey(key) }
        needsDisplay = true
    }
}

/// 一个快捷键小节的正文：若干小标题 + 网格 + 可选整行补充 + 注脚。
private final class UsageBodySectionView: NSView {
    private let contentHeight: CGFloat

    override var isFlipped: Bool { true }

    init(
        groups: [(subhead: String?, items: [(key: String, name: String)], columns: Int, keycapWidth: CGFloat)],
        fullRow: (key: String, name: String)? = nil,
        footnotes: [String] = [],
        width: CGFloat = 576
    ) {
        var y: CGFloat = 0
        var builtViews: [NSView] = []

        for group in groups {
            if let subhead = group.subhead {
                let label = NSTextField(labelWithString: subhead)
                label.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
                label.textColor = PrefsTheme.tertiaryText
                label.frame = NSRect(x: 0, y: y, width: width, height: 18)
                builtViews.append(label)
                y += 22
            }
            let grid = UsageGridView(
                items: group.items, columns: group.columns,
                keycapWidth: group.keycapWidth, totalWidth: width
            )
            grid.frame.origin = CGPoint(x: 0, y: y)
            y += grid.frame.height + 8
            builtViews.append(grid)
        }

        if let fullRow {
            let pair = UsageShortcutPairView(key: fullRow.key, name: fullRow.name, keycapWidth: 118)
            pair.frame = NSRect(x: 0, y: y, width: width, height: 28)
            builtViews.append(pair)
            y += 32
        }

        for note in footnotes {
            let label = NSTextField(labelWithString: note)
            label.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            label.textColor = PrefsTheme.secondaryText
            label.frame = NSRect(x: 0, y: y, width: width, height: 18)
            builtViews.append(label)
            y += 19
        }

        contentHeight = max(1, y)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: contentHeight))
        translatesAutoresizingMaskIntoConstraints = false
        for view in builtViews { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 576, height: contentHeight) }
}

private enum HotkeyKind {
    case capture
    case pin
    case fullScreen
    case record
    case fullRecord
}

/// 设置窗口的五个分页
enum PreferencesPage: Int, CaseIterable {
    case hotkeys
    case capture
    case recording
    case system
    case usage

    var title: String {
        switch self {
        case .hotkeys: return "快捷键"
        case .capture: return "截图"
        case .system: return "系统"
        case .usage: return "使用说明"
        case .recording: return "录屏"
        }
    }

    var subtitle: String {
        switch self {
        case .hotkeys: return "全局生效；录制时按下想用的组合键"
        case .capture: return "所有图片只在本机处理，不联网、不上传"
        case .system: return "主题外观、开机启动与屏幕录制权限"
        case .usage: return "与说明文档同序：全局快捷键 → 截图编辑器 → 贴图窗口 → 注意事项"
        case .recording: return "框选或全屏录制，可设保存位置、分辨率与倒计时；录制期间菜单栏显示红点与已录时长"
        }
    }

    var symbolName: String {
        switch self {
        case .hotkeys: return "keyboard"
        case .capture: return "camera"
        case .system: return "gearshape"
        case .usage: return "book"
        case .recording: return "record.circle"
        }
    }
}

@MainActor
public final class PreferencesWindowController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let onHotkeysChanged: () -> [String]

    private(set) var window: PreferencesWindow?
    /// internal：回归测试需要模拟录制完成
    private(set) var captureRecorder: ShortcutRecorderButton?
    private var pinRecorder: ShortcutRecorderButton?
    private var fullScreenRecorder: ShortcutRecorderButton?
    /// internal：回归测试需要模拟录制完成
    private(set) var recordRecorder: ShortcutRecorderButton?
    private(set) var fullRecordRecorder: ShortcutRecorderButton?
    /// 快捷键冲突与注册失败提示：快捷键页与录屏页各有一份
    private var hotkeyWarningLabels: [NSTextField] = []
    private var resolutionPopup: NSPopUpButton?
    private var recordDelayPopup: NSPopUpButton?
    private var recordMenuBarSwitch: SettingsSwitch?
    private var recordFolderLabel: NSTextField?
    private var soundSwitch: SettingsSwitch?
    private var magnifierSwitch: SettingsSwitch?
    private var autoSaveSwitch: SettingsSwitch?
    private var launchSwitch: SettingsSwitch?
    private var folderLabel: NSTextField?
    private var historyPopup: NSPopUpButton?
    private var historyDiskPopup: NSPopUpButton?
    private var saveFormatPopup: NSPopUpButton?
    private var jpegQualityPopup: NSPopUpButton?
    private var delayPopup: NSPopUpButton?
    private var mosaicModePopup: NSPopUpButton?
    private var mosaicWidthPopup: NSPopUpButton?
    private var themePicker: ThemePickerView?
    private var usageGlobalGrid: UsageGridView?
    private var permissionLabel: NSTextField?
    private var permissionButton: SettingsButton?
    // 使用说明的说明行：快捷键被改动后要同步刷新
    private var usageIntroLabel: NSTextField?
    private var appActiveObserver: NSObjectProtocol?

    private var pageScrollViews: [PreferencesPage: NSScrollView] = [:]
    private var navItems: [PreferencesPage: SettingsNavItem] = [:]
    private var selectedPage: PreferencesPage = .hotkeys
    /// 入场动效开关：离屏快照要直接渲染最终状态
    private var animatesEntrance = true
    /// 是否已经播过整页错峰入场：首次入场用错峰，页内切换只做整页淡入
    private var hasPlayedEntrance = false

    /// 侧边栏宽度与内容区宽度：窗口 880 宽时卡片与标题都按内容宽度对齐
    private static let sidebarWidth: CGFloat = 208
    private static let contentWidth: CGFloat = 608

    public init(settings: AppSettings = .shared, onHotkeysChanged: @escaping () -> [String]) {
        self.settings = settings
        self.onHotkeysChanged = onHotkeysChanged
        super.init()
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissionState() }
        }
    }

    deinit {
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

    public func showWindow() {
        ensureWindow()
        syncState()
        NSApp.activate()
        let wasVisible = window?.isVisible == true
        if !wasVisible {
            window?.center()
        }
        window?.makeKeyAndOrderFront(nil)
        if !wasVisible {
            playEntranceAnimation()
        }
    }

    /// 离屏快照用：直接给出最终状态（不挂入场动画），可指定要渲染的分页。
    func makeSnapshotContentView(pageIndex: Int = 0) -> NSView? {
        ensureWindow()
        syncState()
        guard let window, let root = window.contentView else { return nil }
        animatesEntrance = false
        if let page = PreferencesPage(rawValue: pageIndex) {
            selectPage(page, animated: false)
        }
        root.layoutSubtreeIfNeeded()
        return root
    }

    // MARK: - 窗口构建

    private func ensureWindow() {
        guard window == nil else { return }
        let window = PreferencesWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "MyPaste 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        // 固定暖色浅色：主题色都是固定色值，不随系统深浅色变化
        window.appearance = NSAppearance(named: .aqua)
        window.center()

        let root = PreferencesRootView()
        root.wantsLayer = true
        root.layer?.backgroundColor = PrefsTheme.windowBackground.cgColor
        window.contentView = root

        let sidebar = makeSidebar()
        root.addSubview(sidebar)

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.wantsLayer = true
        root.addSubview(content)

        let footerBar = NSView()
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerBar.wantsLayer = true
        footerBar.layer?.backgroundColor = PrefsTheme.windowBackground.cgColor
        content.addSubview(footerBar)

        let footerRule = NSView()
        footerRule.wantsLayer = true
        footerRule.layer?.backgroundColor = PrefsTheme.separator.cgColor
        footerRule.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footerRule)

        let footer = NSTextField(labelWithString: "MyPaste 常驻菜单栏；屏幕录制权限变更后需要重新启动应用。")
        footer.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        footer.textColor = PrefsTheme.tertiaryText
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footer)

        let done = SettingsButton(title: "完成", style: .primary, target: self, action: #selector(closeWindow))
        done.keyEquivalent = "\r"
        footerBar.addSubview(done)

        for page in PreferencesPage.allCases {
            let scrollView = makePageScrollView(for: page)
            pageScrollViews[page] = scrollView
            content.addSubview(scrollView)
            NSLayoutConstraint.activate([
                scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                scrollView.topAnchor.constraint(equalTo: content.topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: footerBar.topAnchor),
            ])
        }

        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),

            content.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            footerBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: 56),

            footerRule.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerRule.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            footerRule.topAnchor.constraint(equalTo: footerBar.topAnchor),
            footerRule.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 32),
            footer.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),

            done.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -32),
            done.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor),
            done.widthAnchor.constraint(equalToConstant: 88),
            done.heightAnchor.constraint(equalToConstant: 32),
        ])

        self.window = window
        selectPage(.hotkeys, animated: false)
    }

    // MARK: - 侧边栏

    private func makeSidebar() -> NSView {
        let sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.wantsLayer = true
        sidebar.layer?.backgroundColor = PrefsTheme.sidebarBackground.cgColor

        let brand = NSStackView()
        brand.orientation = .vertical
        brand.alignment = .leading
        brand.spacing = 2
        brand.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(labelWithString: "MyPaste")
        name.font = PrefsTheme.display(size: 17, weight: .semibold)
        name.textColor = PrefsTheme.primaryText
        brand.addArrangedSubview(name)

        let tagline = NSTextField(labelWithString: "截图 · 标注 · 贴图")
        tagline.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        tagline.textColor = PrefsTheme.secondaryText
        brand.addArrangedSubview(tagline)
        sidebar.addSubview(brand)

        let navStack = NSStackView()
        navStack.orientation = .vertical
        navStack.alignment = .width
        navStack.spacing = 4
        navStack.translatesAutoresizingMaskIntoConstraints = false
        for page in PreferencesPage.allCases {
            let item = SettingsNavItem(title: page.title, symbolName: page.symbolName)
            item.onClick = { [weak self] in self?.selectPage(page, animated: true) }
            navItems[page] = item
            navStack.addArrangedSubview(item)
        }
        sidebar.addSubview(navStack)

        let version = NSTextField(labelWithString: "v\(AppVersion.marketing)")
        version.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        version.textColor = PrefsTheme.tertiaryText
        version.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(version)

        NSLayoutConstraint.activate([
            brand.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 20),
            brand.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 28),

            navStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            navStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            navStack.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: 26),

            version.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 20),
            version.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -18),
        ])
        return sidebar
    }

    // MARK: - 分页

    private func makePageScrollView(for page: PreferencesPage) -> NSScrollView {
        let scrollView = PrefsScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.verticalScroller = PrefsScroller()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        // 文档视图必须翻转：内容自上而下排布，翻转后滚动条初始位置才是顶部
        let document = PreferencesRootView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)

        content.addArrangedSubview(makePageHeader(for: page))
        for row in makePageRows(for: page) {
            content.addArrangedSubview(row)
            if row is SettingsCardView {
                row.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
                content.setCustomSpacing(16, after: row)
            }
        }

        // 文档宽度跟随可视区（优先级放低：内容宽度约束优先，避免两者打架）
        let widthMatch = document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor)
        widthMatch.priority = .defaultHigh

        NSLayoutConstraint.activate([
            widthMatch,
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 32),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -32),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: 30),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -24),
            content.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        return scrollView
    }

    private func makePageHeader(for page: PreferencesPage) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: page.title)
        title.font = PrefsTheme.display(size: 22, weight: .semibold)
        title.textColor = PrefsTheme.primaryText
        stack.addArrangedSubview(title)

        let subtitle = NSTextField(wrappingLabelWithString: page.subtitle)
        subtitle.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        subtitle.textColor = PrefsTheme.secondaryText
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        subtitle.preferredMaxLayoutWidth = Self.contentWidth
        stack.addArrangedSubview(subtitle)
        stack.setCustomSpacing(18, after: stack.arrangedSubviews.last!)
        return stack
    }

    private func makePageRows(for page: PreferencesPage) -> [NSView] {
        switch page {
        case .hotkeys: return makeHotkeyRows()
        case .capture: return makeCaptureRows()
        case .system: return makeSystemRows()
        case .usage: return makeUsageRows()
        case .recording: return makeRecordingRows()
        }
    }

    func selectPage(_ page: PreferencesPage, animated: Bool) {
        ensureWindow()
        selectedPage = page
        for (key, scrollView) in pageScrollViews {
            let isSelected = key == page
            scrollView.isHidden = !isSelected
            guard isSelected else { continue }
            scrollView.documentView?.scroll(.zero)
            if animated, animatesEntrance {
                if hasPlayedEntrance {
                    // 页内切换：整页一起轻量淡入，不再逐项错峰（错峰只留给首次入场）
                    playPageFadeIn(scrollView)
                } else {
                    playPageAnimation(scrollView)
                    hasPlayedEntrance = true
                }
            }
        }
        for (key, item) in navItems {
            item.isSelected = key == page
        }
    }

    /// 分页切换：标题与卡片依次淡入上移（错峰步进取自 `UITheme.Motion`）
    private func playPageAnimation(_ scrollView: NSScrollView) {
        // 系统开了「减弱动态效果」：直接落终态，不做位移淡入
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        guard let document = scrollView.documentView else { return }
        let animatable = document.subviews.flatMap { $0.subviews }
        for (index, view) in animatable.enumerated() {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            UITheme.Motion.fadeIn(
                layer,
                duration: UITheme.Motion.page,
                delay: Double(index) * UITheme.Motion.stagger,
                distance: 10
            )
        }
    }

    /// 页内切换：整页一次淡入，不逐卡片错峰，避免连续切页时视觉噪声
    private func playPageFadeIn(_ scrollView: NSScrollView) {
        // 系统开了「减弱动态效果」：直接落终态，不做淡入
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // 优先淡入滚动视图自身；它没有图层时退到文档视图（文档视图本来就是整页内容）
        let target: NSView
        if scrollView.layer != nil {
            target = scrollView
        } else if let document = scrollView.documentView {
            document.wantsLayer = true
            target = document
        } else {
            return
        }
        guard let layer = target.layer else { return }
        // 模型终态：完全不透明；动画只负责过程表现
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        CATransaction.commit()
        UITheme.Motion.fadeIn(layer, duration: UITheme.Motion.control)
    }

    /// 窗口首次出现：当前分页的标题与卡片错峰上移
    private func playEntranceAnimation() {
        guard animatesEntrance else { return }
        hasPlayedEntrance = true
        if let scrollView = pageScrollViews[selectedPage] {
            playPageAnimation(scrollView)
        }
    }

    // MARK: - 快捷键

    private func makeHotkeyRows() -> [NSView] {
        let capture = ShortcutRecorderButton(shortcut: settings.captureShortcut)
        let pin = ShortcutRecorderButton(shortcut: settings.pinShortcut)
        let fullScreen = ShortcutRecorderButton(shortcut: settings.fullScreenShortcut)
        captureRecorder = capture
        pinRecorder = pin
        fullScreenRecorder = fullScreen
        capture.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .capture) }
        pin.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .pin) }
        fullScreen.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .fullScreen) }

        let warning = makeHotkeyWarningLabel()

        let resetHotkeys = SettingsButton(
            title: "恢复默认快捷键",
            style: .secondary,
            target: self,
            action: #selector(resetHotkeys)
        )

        let card = SettingsCardView()
        card.addRow(makeRow(title: "截图", control: capture))
        card.addRow(makeRow(title: "贴图剪贴板", control: pin))
        card.addRow(makeRow(title: "全屏截图到剪贴板", control: fullScreen))
        // 冲突提示与「恢复默认」放在同一张卡片底部：都是快捷键这一组的操作
        card.addRow(makeRow(title: "", control: resetHotkeys, isCompact: true))
        return [card, warning]
    }

    private func makeHotkeyWarningLabel() -> NSTextField {
        let warning = NSTextField(labelWithString: "")
        warning.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        warning.textColor = PrefsTheme.accent
        warning.lineBreakMode = .byWordWrapping
        warning.maximumNumberOfLines = 2
        warning.preferredMaxLayoutWidth = Self.contentWidth - 32
        warning.translatesAutoresizingMaskIntoConstraints = false
        hotkeyWarningLabels.append(warning)
        return warning
    }

    private func showHotkeyWarning(_ text: String) {
        for label in hotkeyWarningLabels { label.stringValue = text }
    }

    // MARK: - 录屏

    private func makeRecordingRows() -> [NSView] {
        let record = ShortcutRecorderButton(shortcut: settings.recordShortcut)
        record.toolTip = "进入框选选择录制范围，选好后按倒计时开录；录制或倒计时中按下会停止或取消"
        recordRecorder = record
        record.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .record) }

        let fullRecord = ShortcutRecorderButton(shortcut: settings.fullRecordShortcut)
        fullRecord.toolTip = "录制鼠标所在的整块屏幕；录制或倒计时中按下会停止或取消"
        fullRecordRecorder = fullRecord
        fullRecord.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .fullRecord) }

        let warning = makeHotkeyWarningLabel()

        let resolutionPopup = PrefsPopUpButton()
        for resolution in RecordingResolution.allCases {
            resolutionPopup.addItem(withTitle: resolution.title)
            resolutionPopup.lastItem?.representedObject = resolution.rawValue
        }
        resolutionPopup.target = self
        resolutionPopup.action = #selector(recordingResolutionChanged(_:))
        resolutionPopup.toolTip = "按屏幕宽高比缩小，不会放大超过屏幕原始像素"
        self.resolutionPopup = resolutionPopup

        let delayPopup = PrefsPopUpButton()
        for seconds in AppSettings.recordDelays {
            delayPopup.addItem(withTitle: seconds == 0 ? "立即" : "\(seconds) 秒")
            delayPopup.lastItem?.tag = seconds
        }
        delayPopup.target = self
        delayPopup.action = #selector(recordDelayChanged(_:))
        delayPopup.toolTip = "倒计时期间按 Esc 或点击倒计时取消；再按一次录屏快捷键也会取消"
        self.recordDelayPopup = delayPopup

        let menuBarSwitch = makeSwitch(state: settings.recordIncludeMenuBar) { [weak self] isOn in
            self?.settings.recordIncludeMenuBar = isOn
        }
        menuBarSwitch.setAccessibilityLabel("录制系统菜单栏")
        menuBarSwitch.toolTip = "开启后菜单栏进入录制画面，菜单栏上的红点计时也会出现在成片里"
        self.recordMenuBarSwitch = menuBarSwitch

        let recordFolder = NSTextField(labelWithString: displayPath(settings.recordSaveDirectory))
        recordFolder.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        recordFolder.textColor = PrefsTheme.secondaryText
        recordFolder.lineBreakMode = .byTruncatingMiddle
        recordFolder.maximumNumberOfLines = 1
        recordFolder.translatesAutoresizingMaskIntoConstraints = false
        recordFolder.setContentHuggingPriority(.defaultLow, for: .horizontal)
        recordFolder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recordFolderLabel = recordFolder

        let resetRecordFolder = SettingsButton(
            title: "恢复默认",
            style: .secondary,
            target: self,
            action: #selector(resetRecordFolder)
        )
        let chooseRecordFolder = SettingsButton(
            title: "选择…",
            style: .secondary,
            target: self,
            action: #selector(chooseRecordFolder)
        )
        let recordFolderStack = NSStackView(views: [recordFolder, resetRecordFolder, chooseRecordFolder])
        recordFolderStack.orientation = .horizontal
        recordFolderStack.alignment = .centerY
        recordFolderStack.spacing = 10

        let card = SettingsCardView()
        card.addRow(makeRow(title: "框选录屏", control: record))
        card.addRow(makeRow(title: "全屏录屏", control: fullRecord))
        card.addRow(makeRow(title: "保存位置", control: recordFolderStack))
        card.addRow(makeRow(title: "分辨率", control: resolutionPopup))
        card.addRow(makeRow(title: "开始前倒计时", control: delayPopup))
        card.addRow(makeRow(title: "录制系统菜单栏", control: menuBarSwitch))

        let hint = NSTextField(wrappingLabelWithString: "框选录屏支持拖框、点选窗口与手柄微调，Return 或双击确认，Esc 取消；确认后按上方倒计时开录。MP4 存到上方「保存位置」（默认 ~/Movies/MyPaste），与截图目录分开，不录音频。默认不录系统菜单栏（红点计时也不进成片）。")
        hint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        hint.textColor = PrefsTheme.secondaryText
        hint.preferredMaxLayoutWidth = Self.contentWidth - 32
        hint.translatesAutoresizingMaskIntoConstraints = false
        return [card, warning, hint]
    }

    // MARK: - 截图

    private func makeCaptureRows() -> [NSView] {
        let sound = makeSwitch(state: settings.playSound) { [weak self] isOn in
            self?.settings.playSound = isOn
        }
        let magnifier = makeSwitch(state: settings.showMagnifier) { [weak self] isOn in
            self?.settings.showMagnifier = isOn
        }
        let autoSave = makeSwitch(state: settings.autoSave) { [weak self] isOn in
            self?.settings.autoSave = isOn
        }
        let clickOutside = makeSwitch(state: settings.clickOutsideSelectionSelectsFullScreen) { [weak self] isOn in
            self?.settings.clickOutsideSelectionSelectsFullScreen = isOn
        }
        soundSwitch = sound
        magnifierSwitch = magnifier
        autoSaveSwitch = autoSave

        let folder = NSTextField(labelWithString: displayPath(settings.saveDirectory))
        folder.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        folder.textColor = PrefsTheme.secondaryText
        folder.lineBreakMode = .byTruncatingMiddle
        folder.maximumNumberOfLines = 1
        folder.translatesAutoresizingMaskIntoConstraints = false
        folder.setContentHuggingPriority(.defaultLow, for: .horizontal)
        folder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderLabel = folder
        let chooseFolder = SettingsButton(
            title: "选择…",
            style: .secondary,
            target: self,
            action: #selector(chooseFolder)
        )
        let folderStack = NSStackView(views: [folder, chooseFolder])
        folderStack.orientation = .horizontal
        folderStack.alignment = .centerY
        folderStack.spacing = 10

        let historyPopup = PrefsPopUpButton()
        for limit in [20, 50, 100, 200] {
            historyPopup.addItem(withTitle: "\(limit) 张")
            historyPopup.lastItem?.tag = limit
        }
        historyPopup.target = self
        historyPopup.action = #selector(historyLimitChanged(_:))
        self.historyPopup = historyPopup

        let historyDiskPopup = PrefsPopUpButton()
        for limit in [200, 500, 1024, 2048] {
            historyDiskPopup.addItem(withTitle: "\(limit) MB")
            historyDiskPopup.lastItem?.tag = limit
        }
        historyDiskPopup.target = self
        historyDiskPopup.action = #selector(historyDiskLimitChanged(_:))
        self.historyDiskPopup = historyDiskPopup

        let saveFormatPopup = PrefsPopUpButton()
        for format in SaveFormat.allCases {
            saveFormatPopup.addItem(withTitle: format.displayName)
            saveFormatPopup.lastItem?.representedObject = format.rawValue
        }
        saveFormatPopup.target = self
        saveFormatPopup.action = #selector(saveFormatChanged(_:))
        self.saveFormatPopup = saveFormatPopup

        // 档位含默认 0.92，避免 syncState 找不到对应项
        let jpegQualityPopup = PrefsPopUpButton()
        for quality in [100, 92, 85, 75, 60] {
            jpegQualityPopup.addItem(withTitle: quality == 92 ? "92%（默认）" : "\(quality)%")
            jpegQualityPopup.lastItem?.tag = quality
        }
        jpegQualityPopup.target = self
        jpegQualityPopup.action = #selector(jpegQualityChanged(_:))
        self.jpegQualityPopup = jpegQualityPopup

        let delayPopup = PrefsPopUpButton()
        for (title, seconds) in [("立即", 0), ("3 秒", 3), ("5 秒", 5)] {
            delayPopup.addItem(withTitle: title)
            delayPopup.lastItem?.tag = seconds
        }
        delayPopup.target = self
        delayPopup.action = #selector(captureDelayChanged(_:))
        delayPopup.toolTip = "倒计时期间可先打开菜单或提示，按 Esc 取消"
        self.delayPopup = delayPopup

        let mosaicModePopup = PrefsPopUpButton()
        for mode in MosaicMode.allCases {
            mosaicModePopup.addItem(withTitle: mode.title)
            mosaicModePopup.lastItem?.representedObject = mode.rawValue
        }
        mosaicModePopup.target = self
        mosaicModePopup.action = #selector(mosaicModeChanged(_:))
        mosaicModePopup.toolTip = "像素马赛克使用原图色块遮挡；彩色涂鸦使用色板颜色实心涂抹"
        self.mosaicModePopup = mosaicModePopup

        let mosaicWidthPopup = PrefsPopUpButton()
        for lineWidth in Annotation.mosaicLineWidthPresets {
            let brush = Int(Annotation.mosaicBrushWidth(lineWidth: lineWidth).rounded())
            mosaicWidthPopup.addItem(withTitle: "\(brush) pt")
            mosaicWidthPopup.lastItem?.tag = Int(lineWidth)
        }
        mosaicWidthPopup.target = self
        mosaicWidthPopup.action = #selector(mosaicWidthChanged(_:))
        self.mosaicWidthPopup = mosaicWidthPopup

        // 抓取行为与保存分两张卡片：一组是「截图时」，一组是「存到哪里」
        let captureCard = SettingsCardView()
        captureCard.addRow(makeRow(title: "复制后播放声音", control: sound))
        captureCard.addRow(makeRow(title: "显示放大镜与像素取色", control: magnifier))
        captureCard.addRow(makeRow(title: "截图倒计时", control: delayPopup))
        captureCard.addRow(makeRow(title: "已有选区时单击选区外改为全屏", control: clickOutside))

        let mosaicCard = SettingsCardView()
        mosaicCard.addRow(makeRow(title: "马赛克默认模式", control: mosaicModePopup))
        mosaicCard.addRow(makeRow(title: "马赛克笔刷粗细", control: mosaicWidthPopup))

        let saveCard = SettingsCardView()
        saveCard.addRow(makeRow(title: "复制后自动保存到文件夹", control: autoSave))
        saveCard.addRow(makeRow(title: "默认保存格式", control: saveFormatPopup))
        saveCard.addRow(makeRow(title: "JPEG 质量", control: jpegQualityPopup))
        saveCard.addRow(makeRow(title: "保存位置", control: folderStack))
        saveCard.addRow(makeRow(title: "保留历史记录", control: historyPopup))
        saveCard.addRow(makeRow(title: "历史磁盘上限", control: historyDiskPopup))
        return [captureCard, mosaicCard, saveCard]
    }

    // MARK: - 系统

    private func makeSystemRows() -> [NSView] {
        let launch = makeSwitch(state: false) { [weak self] isOn in
            self?.applyLaunchAtLogin(isOn)
        }
        launchSwitch = launch

        let permissionLabel = NSTextField(labelWithString: "")
        permissionLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        self.permissionLabel = permissionLabel
        let openPermission = SettingsButton(
            title: "打开系统设置",
            style: .secondary,
            target: self,
            action: #selector(openPermissionSettings)
        )
        permissionButton = openPermission
        let permissionStack = NSStackView(views: [permissionLabel, openPermission])
        permissionStack.orientation = .horizontal
        permissionStack.alignment = .centerY
        permissionStack.spacing = 12

        let card = SettingsCardView()
        card.addRow(makeRow(title: "开机自动启动", control: launch))
        card.addRow(makeRow(title: "屏幕录制权限", control: permissionStack))

        let picker = ThemePickerView(selected: settings.interfaceTheme) { [weak self] theme in
            self?.applyInterfaceThemeChoice(theme)
        }
        themePicker = picker
        let themeHint = NSTextField(wrappingLabelWithString: "点击上方卡片即可切换主题；切换后立即更新菜单栏图标、下拉菜单、截图工具栏与应用图标。")
        themeHint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        themeHint.textColor = PrefsTheme.secondaryText
        themeHint.preferredMaxLayoutWidth = Self.contentWidth - 32
        themeHint.translatesAutoresizingMaskIntoConstraints = false
        let pickerBody = NSView()
        pickerBody.translatesAutoresizingMaskIntoConstraints = false
        pickerBody.addSubview(picker)
        pickerBody.addSubview(themeHint)
        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: pickerBody.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: pickerBody.trailingAnchor),
            picker.topAnchor.constraint(equalTo: pickerBody.topAnchor),
            themeHint.leadingAnchor.constraint(equalTo: pickerBody.leadingAnchor),
            themeHint.trailingAnchor.constraint(equalTo: pickerBody.trailingAnchor),
            themeHint.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 10),
            themeHint.bottomAnchor.constraint(equalTo: pickerBody.bottomAnchor),
        ])

        let themeCard = SettingsCardView()
        themeCard.addRow(makeCardTitleRow("菜单栏与工具栏主题"))
        themeCard.addRow(makePaddedRow(pickerBody))
        return [themeCard, card]
    }

    private func applyInterfaceThemeChoice(_ theme: InterfaceTheme) {
        settings.interfaceTheme = theme
        themePicker?.setSelected(theme)
        syncState()
    }

    // MARK: - 使用说明

    private func makeUsageRows() -> [NSView] {
        let width = Self.contentWidth - 32
        let intro = NSTextField(wrappingLabelWithString: "")
        intro.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        intro.textColor = PrefsTheme.secondaryText
        intro.translatesAutoresizingMaskIntoConstraints = false
        intro.preferredMaxLayoutWidth = width
        usageIntroLabel = intro
        let introCard = SettingsCardView()
        introCard.addRow(makePaddedRow(intro))

        // 01 全局快捷键：键帽实时读取当前设置
        let globalItems: [(key: String, name: String)] = [
            (settings.captureShortcut.displayString, "区域截图"),
            (settings.fullScreenShortcut.displayString, "全屏截图到剪贴板"),
            (settings.recordShortcut.displayString, "框选 / 停止录屏"),
            (settings.fullRecordShortcut.displayString, "全屏 / 停止录屏"),
            (settings.pinShortcut.displayString, "贴图剪贴板"),
        ]
        let globalGrid = UsageGridView(items: globalItems, columns: 3, keycapWidth: 58, totalWidth: width)
        usageGlobalGrid = globalGrid
        let globalCard = SettingsCardView()
        globalCard.addRow(makeCardTitleRow("01  全局快捷键"))
        globalCard.addRow(makePaddedRow(globalGrid))

        // 02 截图编辑器：命令项直接遍历 commandShortcuts 生成，以后新增命令自动进使用说明，不漏项。
        // 标注工具 3 列列优先（前 4 项一列，正好对应 README 前三组），非工具命令 2 列 + 不走命令表的原生键（⌘A / Delete）。
        let toolItems: [(key: String, name: String)] = SelectionCanvasView.commandShortcuts.compactMap { entry in
            guard case let .tool(tool) = entry.command else { return nil }
            let key = SelectionCanvasView.shortcutLabel(key: entry.key, modifiers: entry.modifiers)
            return (key, tool.title)
        }
        var editItems: [(key: String, name: String)] = SelectionCanvasView.commandShortcuts.compactMap { entry in
            if case .tool = entry.command { return nil }
            let key = SelectionCanvasView.shortcutLabel(key: entry.key, modifiers: entry.modifiers)
            return (key, Self.commandName(entry.command))
        }
        editItems.append(contentsOf: [
            (key: "⌘A", name: "全选当前屏幕（仅未选区时）"),
            (key: "Delete", name: "删除选中标注（无选中时撤销）"),
        ])
        let selectionItems: [(key: String, name: String)] = [
            ("↑↓←→", "移动选区 1px（⌥ 为 10px）"),
            ("⇧+方向键", "缩放选区"),
            ("双击", "选区内复制并完成"),
            ("Enter", "复制并完成（文字输入中换行）"),
            ("Esc", "取消截图（文字编辑时仅取消文字）"),
            ("右键", "取消截图（绘制中取消当前笔画）"),
        ]
        let editorBody = UsageBodySectionView(
            groups: [
                ("标注工具（每列一组，与说明文档顺序一致）", toolItems, 3, 64),
                ("复制与编辑", editItems, 2, 68),
                ("选区与结束", selectionItems, 2, 72),
            ],
            footnotes: [
                "文字输入：Enter 换行，⌘Enter 或点击选区外提交文字。",
                "移动工具下选中标注后可改颜色、粗细，并用方向键微调位置。",
            ],
            width: width
        )
        let editorCard = SettingsCardView()
        editorCard.addRow(makeCardTitleRow("02  截图编辑器"))
        editorCard.addRow(makePaddedRow(editorBody))

        // 03 贴图窗口
        let pinItems: [(key: String, name: String)] = [
            ("拖动", "移动贴图"),
            ("滚轮", "缩放贴图"),
            ("⌥+滚轮", "调整不透明度"),
            ("⌘C", "复制文本或图片"),
            ("角点拖拽", "等比缩放"),
            ("方向键", "微调 1px（Shift 为 10px）"),
            ("⌘S", "保存图片"),
            ("Esc", "隐藏贴图（可从菜单栏恢复）"),
        ]
        let pinBody = UsageBodySectionView(
            groups: [(nil, pinItems, 2, 78)],
            fullRow: (key: "Delete / ⌘W / 双击", name: "删除贴图（彻底移除，不可恢复）"),
            footnotes: ["方向键按住 Shift 移动 10px；「隐藏贴图」与「删除贴图」的区别见下方说明。"],
            width: width
        )
        let pinCard = SettingsCardView()
        pinCard.addRow(makeCardTitleRow("03  贴图窗口"))
        pinCard.addRow(makePaddedRow(pinBody))

        // 04 使用说明与注意事项
        let notesCard = SettingsCardView()
        notesCard.addRow(makeCardTitleRow("04  使用说明与注意事项"))
        notesCard.addRow(makePaddedRow(Self.makeNotesList()))
        return [introCard, globalCard, editorCard, pinCard, notesCard]
    }

    private func makeCardTitleRow(_ title: String) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 42).isActive = true
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        label.textColor = PrefsTheme.primaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    /// 使用说明里的说明行当前文本（回归测试用）
    var usageIntroText: String { usageIntroLabel?.stringValue ?? "" }

    /// 离屏快照用：指定分页的完整文档视图（按内容实测高度撑开，不受窗口可视高度裁剪）
    func pageDocumentViewForSnapshot(pageIndex: Int) -> NSView? {
        ensureWindow()
        guard let page = PreferencesPage(rawValue: pageIndex),
              let scrollView = pageScrollViews[page],
              let document = scrollView.documentView else { return nil }
        selectPage(page, animated: false)
        syncState()
        document.layoutSubtreeIfNeeded()
        let fullHeight = ceil(document.fittingSize.height)
        if fullHeight > document.frame.height {
            document.setFrameSize(NSSize(width: document.bounds.width, height: fullHeight))
        }
        document.layoutSubtreeIfNeeded()
        return document
    }

    /// 使用说明的文案：**从真实设置生成**，避免用户改过快捷键后说明失效。
    private func makeUsageIntroText() -> String {
        let capture = settings.captureShortcut.displayString
        let pin = settings.pinShortcut.displayString
        let fullScreen = settings.fullScreenShortcut.displayString
        return """
        MyPaste 常驻菜单栏：按 \(capture) 截图，按 \(pin) 贴图，按 \(fullScreen) 全屏截图。\
        全部数据仅在本机处理，不联网、不上传、无需账号。
        """
    }

    private static func makeNotesList() -> NSView {
        let width = Self.contentWidth - 32
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true

        for note in usageNotes {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let tagView = NSView()
            tagView.wantsLayer = true
            tagView.layer?.backgroundColor = PrefsTheme.accentSoft.cgColor
            tagView.layer?.cornerRadius = 6
            tagView.translatesAutoresizingMaskIntoConstraints = false
            let tagLabel = NSTextField(labelWithString: note.lead)
            tagLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            tagLabel.textColor = PrefsTheme.accent
            tagLabel.alignment = .center
            tagLabel.translatesAutoresizingMaskIntoConstraints = false
            tagView.addSubview(tagLabel)

            let bodyLabel = NSTextField(wrappingLabelWithString: note.body)
            bodyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            bodyLabel.textColor = PrefsTheme.secondaryText
            bodyLabel.preferredMaxLayoutWidth = width - 98
            bodyLabel.translatesAutoresizingMaskIntoConstraints = false

            row.addSubview(tagView)
            row.addSubview(bodyLabel)
            NSLayoutConstraint.activate([
                tagView.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                tagView.topAnchor.constraint(equalTo: row.topAnchor, constant: 1),
                tagView.widthAnchor.constraint(equalToConstant: 86),
                tagView.heightAnchor.constraint(equalToConstant: 22),
                tagLabel.centerXAnchor.constraint(equalTo: tagView.centerXAnchor),
                tagLabel.centerYAnchor.constraint(equalTo: tagView.centerYAnchor),
                bodyLabel.leadingAnchor.constraint(equalTo: tagView.trailingAnchor, constant: 12),
                bodyLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                bodyLabel.topAnchor.constraint(equalTo: row.topAnchor),
                bodyLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            ])
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        return stack
    }

    private static func commandName(_ command: SelectionCanvasView.EditorCommand) -> String {
        switch command {
        case let .tool(tool): return tool.title
        case .copy: return "复制并完成"
        case .copyOnly: return "仅复制（不留历史）"
        case .save: return "保存"
        case .pin: return "贴图并完成"
        case .copyColor: return "复制颜色"
        case .fontSize: return "选择字号"
        case .extractText: return "提取文字"
        case .undo: return "撤销"
        case .redo: return "重做"
        }
    }

    private static let usageNotes: [(lead: String, body: String)] = [
        ("隐藏与删除", "「隐藏贴图」只是把贴图收起来，可从菜单栏「贴图管理 › 显示全部贴图」恢复；「删除贴图」（含 ⌘W、双击）会彻底移除，不可恢复。"),
        ("贴图与历史", "贴图原图单独存在本机，重启应用后仍会恢复；删除或清理历史记录不会影响仍打开的贴图。无选区时按 ⌘P 会提示先选择区域。"),
        ("取色器", "从菜单栏进入取色器后单击屏幕即可复制颜色，Esc 退出；截图中也可随时按 ⌘L 复制鼠标位置颜色。"),
        ("标注与涂鸦", "移动工具下点击已提交标注可改颜色、粗细与位置；马赛克可在工具栏或「截图」设置中切换像素马赛克 / 彩色涂鸦。文字 Enter 换行，⌘Enter 确认。"),
        ("选区与倒计时", "已有标注时不能改选区，要换区域请按 Esc 重新截图；倒计时期间按 Esc 或点击倒计时都可取消。")
    ]

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// 卡片内的一行：标签左、控件右对齐，统一行高。
    private func makeRow(title: String, control: NSView, isCompact: Bool = false) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        label.textColor = PrefsTheme.primaryText
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addSubview(label)

        control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(control)

        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: isCompact ? 44 : 48),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            // 控件右对齐到卡片内侧，标签与控件之间留弹性间距
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -12),
        ])
        return row
    }

    /// 卡片内的整段说明文字（使用说明用），左右内缩并留上下间距。
    private func makePaddedRow(_ view: NSView) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            view.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14),
        ])
        return row
    }

    private func makeSwitch(state: Bool, onToggle: @escaping (Bool) -> Void) -> SettingsSwitch {
        let control = SettingsSwitch(isOn: state)
        control.onToggle = onToggle
        return control
    }

    private func syncState() {
        // 使用说明要跟着设置走：录制新快捷键或恢复默认后立刻刷新
        usageIntroLabel?.stringValue = makeUsageIntroText()
        usageGlobalGrid?.updateKeys([
            settings.captureShortcut.displayString,
            settings.fullScreenShortcut.displayString,
            settings.recordShortcut.displayString,
            settings.fullRecordShortcut.displayString,
            settings.pinShortcut.displayString,
        ])
        themePicker?.setSelected(settings.interfaceTheme)
        if let popup = mosaicModePopup {
            if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == settings.mosaicMode.rawValue }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = mosaicWidthPopup {
            if let index = popup.itemArray.firstIndex(where: { abs(CGFloat($0.tag) - settings.mosaicLineWidth) < 0.01 }) {
                popup.selectItem(at: index)
            }
        }
        captureRecorder?.shortcut = settings.captureShortcut
        pinRecorder?.shortcut = settings.pinShortcut
        fullScreenRecorder?.shortcut = settings.fullScreenShortcut
        recordRecorder?.shortcut = settings.recordShortcut
        fullRecordRecorder?.shortcut = settings.fullRecordShortcut
        soundSwitch?.isOn = settings.playSound
        magnifierSwitch?.isOn = settings.showMagnifier
        autoSaveSwitch?.isOn = settings.autoSave
        recordMenuBarSwitch?.isOn = settings.recordIncludeMenuBar
        folderLabel?.stringValue = displayPath(settings.saveDirectory)
        refreshRecordFolderLabel()
        if let popup = historyPopup {
            if let index = popup.itemArray.firstIndex(where: { $0.tag == settings.historyLimit }) {
                popup.selectItem(at: index)
            } else {
                popup.selectItem(at: 1)
            }
        }
        if let popup = historyDiskPopup {
            if let index = popup.itemArray.firstIndex(where: { $0.tag == settings.historyDiskLimitMB }) {
                popup.selectItem(at: index)
            } else {
                popup.selectItem(at: 1)
            }
        }
        if let popup = saveFormatPopup {
            let raw = settings.saveFormat.rawValue
            if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == raw }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = delayPopup {
            let seconds = settings.captureDelaySeconds
            if let index = popup.itemArray.firstIndex(where: { $0.tag == seconds }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = recordDelayPopup {
            if let index = popup.itemArray.firstIndex(where: { $0.tag == settings.recordDelaySeconds }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = resolutionPopup {
            let raw = settings.recordingResolution.rawValue
            if let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == raw }) {
                popup.selectItem(at: index)
            }
        }
        if let popup = jpegQualityPopup {
            let tag = Int((settings.jpegQuality * 100).rounded())
            if let index = popup.itemArray.firstIndex(where: { $0.tag == tag }) {
                popup.selectItem(at: index)
            } else {
                // 非档位值只可能来自旧数据 / 代码写入；统一到默认档，
                // 否则 UI 显示的档位与实际编码质量不一致
                popup.selectItem(at: 1)
                settings.jpegQuality = 0.92
            }
        }
        refreshJPEGQualityState()
        refreshPermissionState()
        refreshLaunchAtLoginState()
    }

    private func refreshPermissionState() {
        let granted = ScreenPermission.isGranted
        permissionLabel?.stringValue = granted ? "已开启" : "未开启"
        permissionLabel?.textColor = granted ? .systemGreen : PrefsTheme.accent
        permissionButton?.setTitleText(granted ? "系统设置" : "去开启")
    }

    private func refreshLaunchAtLoginState() {
        let status = SMAppService.mainApp.status
        launchSwitch?.isOn = status == .enabled
    }

    private func setShortcut(_ shortcut: Shortcut, kind: HotkeyKind) {
        let others: [Shortcut]
        switch kind {
        case .capture:
            others = [settings.pinShortcut, settings.fullScreenShortcut, settings.recordShortcut, settings.fullRecordShortcut]
        case .pin:
            others = [settings.captureShortcut, settings.fullScreenShortcut, settings.recordShortcut, settings.fullRecordShortcut]
        case .fullScreen:
            others = [settings.captureShortcut, settings.pinShortcut, settings.recordShortcut, settings.fullRecordShortcut]
        case .record:
            others = [settings.captureShortcut, settings.pinShortcut, settings.fullScreenShortcut, settings.fullRecordShortcut]
        case .fullRecord:
            others = [settings.captureShortcut, settings.pinShortcut, settings.fullScreenShortcut, settings.recordShortcut]
        }
        guard !others.contains(shortcut) else {
            NSSound.beep()
            showHotkeyWarning("该快捷键已经被 MyPaste 的其他功能占用，请换一个。")
            syncState()
            return
        }

        switch kind {
        case .capture: settings.captureShortcut = shortcut
        case .pin: settings.pinShortcut = shortcut
        case .fullScreen: settings.fullScreenShortcut = shortcut
        case .record: settings.recordShortcut = shortcut
        case .fullRecord: settings.fullRecordShortcut = shortcut
        }
        // 快捷键写成功后立刻刷新使用说明：说明里引用的就是当前快捷键
        syncState()
        applyHotkeys()
    }

    private func applyHotkeys() {
        let failures = onHotkeysChanged()
        if failures.isEmpty {
            showHotkeyWarning("")
        } else {
            showHotkeyWarning("快捷键注册失败：\(failures.joined(separator: "、"))。可能被其他应用占用。")
        }
    }

    @objc private func saveFormatChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let format = SaveFormat(rawValue: raw) else { return }
        settings.saveFormat = format
        refreshJPEGQualityState()
    }

    @objc private func jpegQualityChanged(_ sender: NSPopUpButton) {
        let tag = sender.selectedTag()
        guard tag > 0 else { return }
        settings.jpegQuality = CGFloat(tag) / 100
    }

    @objc private func captureDelayChanged(_ sender: NSPopUpButton) {
        settings.captureDelaySeconds = sender.selectedTag()
    }

    @objc private func recordDelayChanged(_ sender: NSPopUpButton) {
        settings.recordDelaySeconds = sender.selectedTag()
    }

    @objc private func recordingResolutionChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let resolution = RecordingResolution(rawValue: raw) else { return }
        settings.recordingResolution = resolution
    }

    @objc private func mosaicModeChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = MosaicMode(rawValue: raw) else { return }
        settings.mosaicMode = mode
    }

    @objc private func mosaicWidthChanged(_ sender: NSPopUpButton) {
        let lineWidth = CGFloat(sender.selectedTag())
        guard lineWidth > 0 else { return }
        settings.mosaicLineWidth = lineWidth
    }

    private func refreshJPEGQualityState() {
        let enabled = settings.saveFormat == .jpeg
        jpegQualityPopup?.isEnabled = enabled
        jpegQualityPopup?.toolTip = enabled ? nil : "仅 JPEG 格式需要设置压缩质量"
    }

    private func applyLaunchAtLogin(_ enable: Bool) {
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchSwitch?.isOn = !enable
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法更改开机启动"
            alert.informativeText = "\(error.localizedDescription)\n\n请先将 MyPaste 移动到“应用程序”文件夹后再试。"
            if let window {
                alert.beginSheetModal(for: window)
            }
        }
    }

    @objc private func historyLimitChanged(_ sender: NSPopUpButton) {
        let limit = sender.selectedTag()
        guard limit > 0 else { return }
        settings.historyLimit = limit
        HistoryStore.shared.pruneAsync(limit: limit, onError: { [weak self] error in self?.presentPruneError(error) })
    }

    @objc private func historyDiskLimitChanged(_ sender: NSPopUpButton) {
        let limit = sender.selectedTag()
        guard limit > 0 else { return }
        settings.historyDiskLimitMB = limit
        HistoryStore.shared.pruneAsync(limit: settings.historyLimit, diskLimitMB: limit, onError: { [weak self] error in self?.presentPruneError(error) })
    }

    private func presentPruneError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "清理历史记录失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func chooseFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.saveDirectory
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.settings.saveDirectory = url
            self?.folderLabel?.stringValue = self?.displayPath(url) ?? url.path
        }
    }

    @objc private func chooseRecordFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let current = settings.recordSaveDirectory
        if FileManager.default.fileExists(atPath: current.path) {
            panel.directoryURL = current
        } else {
            panel.directoryURL = current.deletingLastPathComponent()
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.settings.recordSaveDirectory = url
            self?.refreshRecordFolderLabel()
        }
    }

    @objc private func resetRecordFolder() {
        settings.resetRecordSaveDirectory()
        refreshRecordFolderLabel()
    }

    private func refreshRecordFolderLabel() {
        let url = settings.recordSaveDirectory
        recordFolderLabel?.stringValue = displayPath(url)
        recordFolderLabel?.toolTip = url.path
    }

    @objc private func openPermissionSettings() {
        ScreenPermission.openSystemSettings()
    }

    @objc private func resetHotkeys() {
        settings.captureShortcut = .capture
        settings.pinShortcut = .pin
        settings.fullScreenShortcut = .fullScreen
        settings.recordShortcut = .record
        settings.fullRecordShortcut = .fullRecord
        syncState()
        applyHotkeys()
    }

    @objc private func closeWindow() {
        window?.performClose(nil)
    }

    public func windowDidResignKey(_ notification: Notification) {
        // Recording monitors are cleaned up by the recorder's own observers.
    }
}
