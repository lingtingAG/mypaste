import AppKit
import MyPasteCore
import ServiceManagement

private final class PreferencesWindow: NSWindow {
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
    /// 控件描边用的发丝线（卡片本身不再描边）
    static let cardBorder = NSColor(srgbRed: 0.894, green: 0.906, blue: 0.925, alpha: 1)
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
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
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

private enum HotkeyKind {
    case capture
    case pin
    case fullScreen
}

/// 设置窗口的四个分页
private enum PreferencesPage: Int, CaseIterable {
    case hotkeys
    case capture
    case system
    case usage

    var title: String {
        switch self {
        case .hotkeys: return "快捷键"
        case .capture: return "截图与保存"
        case .system: return "系统"
        case .usage: return "使用说明"
        }
    }

    var subtitle: String {
        switch self {
        case .hotkeys: return "全局生效；录制时按下想用的组合键"
        case .capture: return "所有图片只在本机处理，不联网、不上传"
        case .system: return "开机启动与屏幕录制权限"
        case .usage: return "截图编辑器里每个按钮都有组合键，悬停按钮即可看到"
        }
    }

    var symbolName: String {
        switch self {
        case .hotkeys: return "keyboard"
        case .capture: return "camera"
        case .system: return "gearshape"
        case .usage: return "book"
        }
    }
}

@MainActor
public final class PreferencesWindowController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let onHotkeysChanged: () -> [String]

    private var window: PreferencesWindow?
    /// internal：回归测试需要模拟录制完成
    private(set) var captureRecorder: ShortcutRecorderButton?
    private var pinRecorder: ShortcutRecorderButton?
    private var fullScreenRecorder: ShortcutRecorderButton?
    private var hotkeyWarningLabel: NSTextField?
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

    // MARK: - 测试接口

    /// 测试用：按分页序号切换（等价于侧边栏点击）
    internal func selectPageForTesting(index: Int, animated: Bool) {
        ensureWindow()
        guard let page = PreferencesPage(rawValue: index) else { return }
        selectPage(page, animated: animated)
    }

    /// 测试用：设置窗口内容视图（未显示，只用于检查图层与动画）
    internal func rootViewForTesting() -> NSView? {
        ensureWindow()
        return window?.contentView
    }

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
        }
    }

    private func selectPage(_ page: PreferencesPage, animated: Bool) {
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

        let warning = NSTextField(labelWithString: "")
        warning.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        warning.textColor = PrefsTheme.accent
        warning.lineBreakMode = .byWordWrapping
        warning.maximumNumberOfLines = 2
        warning.preferredMaxLayoutWidth = Self.contentWidth - 32
        warning.translatesAutoresizingMaskIntoConstraints = false
        hotkeyWarningLabel = warning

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

    // MARK: - 截图与保存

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

        // 抓取行为与保存分两张卡片：一组是「截图时」，一组是「存到哪里」
        let captureCard = SettingsCardView()
        captureCard.addRow(makeRow(title: "复制后播放声音", control: sound))
        captureCard.addRow(makeRow(title: "显示放大镜与像素取色", control: magnifier))
        captureCard.addRow(makeRow(title: "截图倒计时", control: delayPopup))

        let saveCard = SettingsCardView()
        saveCard.addRow(makeRow(title: "复制后自动保存到文件夹", control: autoSave))
        saveCard.addRow(makeRow(title: "默认保存格式", control: saveFormatPopup))
        saveCard.addRow(makeRow(title: "JPEG 质量", control: jpegQualityPopup))
        saveCard.addRow(makeRow(title: "保存位置", control: folderStack))
        saveCard.addRow(makeRow(title: "保留历史记录", control: historyPopup))
        saveCard.addRow(makeRow(title: "历史磁盘上限", control: historyDiskPopup))
        return [captureCard, saveCard]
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
        return [card]
    }

    // MARK: - 使用说明

    private func makeUsageRows() -> [NSView] {
        let intro = NSTextField(wrappingLabelWithString: "")
        intro.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        intro.textColor = PrefsTheme.secondaryText
        intro.translatesAutoresizingMaskIntoConstraints = false
        intro.preferredMaxLayoutWidth = Self.contentWidth - 32
        usageIntroLabel = intro

        let card = SettingsCardView()
        card.addRow(makePaddedRow(intro))
        card.addRow(makePaddedRow(Self.makeShortcutSection(
            title: "截图编辑器",
            entries: Self.editorShortcutEntries,
            extraRows: Self.editorExtraRows
        )))
        card.addRow(makePaddedRow(Self.makeShortcutSection(title: "贴图窗口", entries: Self.pinShortcutEntries)))
        card.addRow(makePaddedRow(Self.makeNotesList()))
        return [card]
    }

    /// 使用说明里的说明行当前文本（回归测试用）
    var usageIntroText: String { usageIntroLabel?.stringValue ?? "" }

    /// 使用说明的文案：**从真实设置生成**，避免用户改过快捷键后说明失效。
    /// 不重复副标题已经说过的「悬停按钮可看到组合键」。
    private func makeUsageIntroText() -> String {
        let capture = settings.captureShortcut.displayString
        let pin = settings.pinShortcut.displayString
        return """
        MyPaste 常驻菜单栏：按 \(capture) 截图，按 \(pin) 贴图。\
        截图、标注、贴图与历史记录全部在本机处理，不联网、不上传、无需账号。
        """
    }

    /// 截图编辑器快捷键：直接读 SelectionCanvasView 的命令表
    private static let editorShortcutEntries: [(key: String, name: String)] =
        SelectionCanvasView.commandShortcuts.map { entry in
            (
                SelectionCanvasView.shortcutLabel(key: entry.key, modifiers: entry.modifiers),
                commandName(entry.command)
            )
        }

    /// 名称较长、单独占一行的编辑器按键
    private static let editorExtraRows: [(key: String, name: String)] = [
        ("Enter", "复制并完成（文字输入中提交文字）"),
        ("Esc", "取消截图（文字编辑时仅取消文字）"),
        ("Delete", "删除选中文字（无选中文字时撤销上一步）")
    ]

    private static let pinShortcutEntries: [(key: String, name: String)] = [
        ("⌘C", "复制"),
        ("⌘S", "保存"),
        ("Delete", "删除贴图"),
        ("⌘W", "删除贴图"),
        ("Esc", "隐藏贴图")
    ]

    /// 一组快捷键：小标题 + 键位网格。
    /// 键列等宽、名称左对齐，列宽由约束等分——不再用等宽文本加空格拼伪表格。
    /// 这里刻意不用 NSStackView：它对「等分列」的排布不可控，末行会被拉宽、标题会被推到右边。
    private static func makeShortcutSection(
        title: String,
        entries: [(key: String, name: String)],
        extraRows: [(key: String, name: String)] = []
    ) -> NSView {
        let section = NSView()
        section.translatesAutoresizingMaskIntoConstraints = false
        // 显式定宽：否则整组会收缩到内容的最小宽度（实测 464pt），列宽跟着变窄
        section.widthAnchor.constraint(equalToConstant: Self.contentWidth - 32).isActive = true

        let header = NSTextField(labelWithString: title)
        header.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        header.textColor = PrefsTheme.primaryText
        header.alignment = .left
        header.translatesAutoresizingMaskIntoConstraints = false
        section.addSubview(header)

        var rows: [NSView] = []
        let perRow = 4
        var index = 0
        while index < entries.count {
            let slice = Array(entries[index..<min(index + perRow, entries.count)])
            rows.append(makeShortcutRow(slice, columns: perRow))
            index += perRow
        }
        // 名称较长：每行两对，名称列才放得下
        var extraIndex = 0
        while extraIndex < extraRows.count {
            let slice = Array(extraRows[extraIndex..<min(extraIndex + 2, extraRows.count)])
            rows.append(makeShortcutRow(slice, columns: 2))
            extraIndex += 2
        }

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: section.topAnchor),
            header.leadingAnchor.constraint(equalTo: section.leadingAnchor),
            header.trailingAnchor.constraint(lessThanOrEqualTo: section.trailingAnchor)
        ])
        var previous: NSView = header
        for row in rows {
            section.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: 10),
                row.leadingAnchor.constraint(equalTo: section.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: section.trailingAnchor)
            ])
            previous = row
        }
        previous.bottomAnchor.constraint(equalTo: section.bottomAnchor).isActive = true
        return section
    }

    private static func makeShortcutRow(_ entries: [(key: String, name: String)], columns: Int) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false

        var padded = entries
        // 末行不足时补空位，等分列宽才不会被最后一对拉宽
        while padded.count < columns { padded.append((key: "", name: "")) }

        let gap: CGFloat = 16
        var pairs: [NSView] = []
        for entry in padded {
            let pair = makeShortcutPair(key: entry.key, name: entry.name)
            row.addSubview(pair)
            pairs.append(pair)
        }
        for (index, pair) in pairs.enumerated() {
            NSLayoutConstraint.activate([
                pair.topAnchor.constraint(equalTo: row.topAnchor),
                pair.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                pair.widthAnchor.constraint(
                    equalTo: row.widthAnchor,
                    multiplier: 1 / CGFloat(columns),
                    constant: -gap * CGFloat(columns - 1) / CGFloat(columns)
                )
            ])
            if index == 0 {
                pair.leadingAnchor.constraint(equalTo: row.leadingAnchor).isActive = true
            } else {
                pair.leadingAnchor.constraint(equalTo: pairs[index - 1].trailingAnchor, constant: gap).isActive = true
            }
        }
        pairs.last?.trailingAnchor.constraint(equalTo: row.trailingAnchor).isActive = true
        return row
    }

    private static func makeShortcutPair(key: String, name: String) -> NSView {
        let pair = NSView()
        pair.translatesAutoresizingMaskIntoConstraints = false

        let keyLabel = NSTextField(labelWithString: key)
        keyLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        keyLabel.textColor = PrefsTheme.secondaryText
        keyLabel.alignment = .left
        keyLabel.translatesAutoresizingMaskIntoConstraints = false

        let nameLabel = NSTextField(labelWithString: name)
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        nameLabel.textColor = PrefsTheme.primaryText
        nameLabel.alignment = .left
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        pair.addSubview(keyLabel)
        pair.addSubview(nameLabel)
        NSLayoutConstraint.activate([
            keyLabel.leadingAnchor.constraint(equalTo: pair.leadingAnchor),
            keyLabel.topAnchor.constraint(equalTo: pair.topAnchor),
            keyLabel.bottomAnchor.constraint(equalTo: pair.bottomAnchor),
            keyLabel.widthAnchor.constraint(equalToConstant: 44),
            nameLabel.leadingAnchor.constraint(equalTo: keyLabel.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: pair.trailingAnchor),
            nameLabel.centerYAnchor.constraint(equalTo: pair.centerYAnchor)
        ])
        return pair
    }

    /// 补充说明：每条一个加粗小标题 + 正文，竖向排列。
    /// 之前是一整段连续文字，七个话题挤在一起，扫读时要自己找句子边界。
    private static func makeNotesList() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: Self.contentWidth - 32).isActive = true

        for note in usageNotes {
            let label = NSTextField(wrappingLabelWithString: "")
            label.attributedStringValue = noteAttributed(lead: note.lead, body: note.body)
            label.preferredMaxLayoutWidth = Self.contentWidth - 32
            label.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(label)
        }
        return stack
    }

    private static func noteAttributed(lead: String, body: String) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: lead + "　",
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: PrefsTheme.primaryText
            ]
        )
        text.append(NSAttributedString(
            string: body,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .regular),
                .foregroundColor: PrefsTheme.secondaryText
            ]
        ))
        return text
    }

    private static func commandName(_ command: SelectionCanvasView.EditorCommand) -> String {
        switch command {
        case let .tool(tool): return tool.title
        case .copy: return "复制"
        case .save: return "保存"
        case .pin: return "贴图"
        case .copyColor: return "复制颜色"
        case .fontSize: return "字号"
        case .undo: return "撤销"
        case .redo: return "重做"
        }
    }

    private static let usageNotes: [(lead: String, body: String)] = [
        ("隐藏与删除", "「隐藏贴图」只是把贴图收起来，之后可从菜单栏「显示全部贴图」恢复；「删除贴图」会彻底移除这张贴图，不可恢复。"),
        ("贴图与历史", "贴图原图单独存在本机，重启应用后仍会恢复；删除或清理历史记录不会影响仍打开的贴图。无选区时按 ⌘P 会提示先选择区域。"),
        ("取色器", "单击屏幕即可复制颜色，Esc 退出。"),
        ("标注与文字", "单击已提交的矩形、椭圆、箭头、画笔、马赛克、模糊或序号后，可改颜色、粗细、位置和大小；矩形与椭圆只画边框，点边框才能选中。文字支持多行：Enter 换行，⌘Enter 确认。"),
        ("选区与倒计时", "已有标注时不能再改选区（⌘A 或点击选区外都会提示），要换区域请按 Esc 重新截图；尚无标注时可重新拖选。可在设置或菜单栏开启 3 秒或 5 秒倒计时，期间按 Esc 取消。")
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
        captureRecorder?.shortcut = settings.captureShortcut
        pinRecorder?.shortcut = settings.pinShortcut
        fullScreenRecorder?.shortcut = settings.fullScreenShortcut
        soundSwitch?.isOn = settings.playSound
        magnifierSwitch?.isOn = settings.showMagnifier
        autoSaveSwitch?.isOn = settings.autoSave
        folderLabel?.stringValue = displayPath(settings.saveDirectory)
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
        let conflict: Bool
        switch kind {
        case .capture:
            conflict = shortcut == settings.pinShortcut || shortcut == settings.fullScreenShortcut
        case .pin:
            conflict = shortcut == settings.captureShortcut || shortcut == settings.fullScreenShortcut
        case .fullScreen:
            conflict = shortcut == settings.captureShortcut || shortcut == settings.pinShortcut
        }
        guard !conflict else {
            NSSound.beep()
            hotkeyWarningLabel?.stringValue = "该快捷键已经被 MyPaste 的其他功能占用，请换一个。"
            syncState()
            return
        }

        switch kind {
        case .capture: settings.captureShortcut = shortcut
        case .pin: settings.pinShortcut = shortcut
        case .fullScreen: settings.fullScreenShortcut = shortcut
        }
        // 快捷键写成功后立刻刷新使用说明：说明里引用的就是当前快捷键
        syncState()
        applyHotkeys()
    }

    private func applyHotkeys() {
        let failures = onHotkeysChanged()
        if failures.isEmpty {
            hotkeyWarningLabel?.stringValue = ""
        } else {
            hotkeyWarningLabel?.stringValue = "快捷键注册失败：\(failures.joined(separator: "、"))。可能被其他应用占用。"
        }
    }

    private func showError(_ error: Error) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "操作失败"
        alert.informativeText = error.localizedDescription
        alert.beginSheetModal(for: window)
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

    @objc private func openPermissionSettings() {
        ScreenPermission.openSystemSettings()
    }

    @objc private func resetHotkeys() {
        settings.captureShortcut = .capture
        settings.pinShortcut = .pin
        settings.fullScreenShortcut = .fullScreen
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
