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

    /// 根视图铺页面底色；分页文档视图复用本类但保持透明
    var fillColor: NSColor? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let fillColor else { return }
        fillColor.setFill()
        bounds.fill()
    }
}

/// 铺底色的容器。在 `draw` 里填而不是设 `layer.backgroundColor`：
/// 语义色是动态色，图层颜色是静态 CGColor，只有重画才会跟着系统外观走。
private final class FillView: NSView {
    private let fill: NSColor
    private let cornerRadius: CGFloat

    init(fill: NSColor, cornerRadius: CGFloat = 0) {
        self.fill = fill
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        if cornerRadius > 0 {
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        } else {
            bounds.fill()
        }
    }
}

/// 设置窗口随皮肤变化的令牌。三套皮肤仍共享 `PrefsTheme` 上的系统语义色底与文字色，并跟随系统浅色/深色。
struct PrefsTokens {
    let accent: NSColor
    let accentText: NSColor
    let accentSoft: NSColor
    let navSelectedFill: NSColor
    let navSelectedText: NSColor
    let navSelectedIcon: NSColor
    let cardCornerRadius: CGFloat
    let controlCornerRadius: CGFloat
    let navItemCornerRadius: CGFloat
    let navItemHeight: CGFloat
}

/// 设置窗口的共享视觉规范：底色、正文、分隔线全部用系统语义色，窗口跟随系统外观；
/// 随 `settingsTheme` 变化的强调色、侧栏选中态与圆角放在 `PrefsTokens`。
/// internal：`ShortcutRecorderButton` 也在设置窗口里用，必须和按钮 / 弹出框同一套色。
enum PrefsTheme {
    /// 页面底：浅色 0.965，与旧固定值（0.961 / 0.965 / 0.973）几乎相同
    static let windowBackground = NSColor.underPageBackgroundColor
    /// 分组面板：控件面底色，浅色纯白（旧值 0.992），不画描边
    static let cardBackground = NSColor.controlBackgroundColor
    /// 发丝分隔线（行之间、页脚）
    static let separator = NSColor.separatorColor
    /// 控件描边：系统没有描边语义色，取最淡一级文字色（浅色 ≈ 0.90，旧值 0.835）。录制框靠它才看得出边界
    static let controlBorder = NSColor.quaternaryLabelColor
    static let primaryText = NSColor.labelColor
    static let secondaryText = NSColor.secondaryLabelColor
    /// 三级文字：系统的 `tertiaryLabelColor` 在浅色下实测只有 2.66:1（页脚注脚），
    /// 低于 HIG 要求的 4.5:1。浅色用更深的固定灰，深色沿用系统值（实测 15.5:1）。
    /// 用 sRGB 灰而不是 `calibratedWhite`：后者换算到 sRGB 会变浅，0.44 实测只有 3.19:1。
    static let tertiaryText = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.tertiaryLabelColor
            : NSColor(srgbRed: 0.36, green: 0.36, blue: 0.36, alpha: 1)
    }
    /// 录制中实心底色：固定深青保证配白字在浅/深外观下都高于 6.5:1
    static let recordingFill = NSColor(srgbRed: 0.043, green: 0.40, blue: 0.38, alpha: 1)
    /// 次按钮底色：浅色 0.965（旧值 0.933 / 0.941 / 0.957），放在面板上才看得出是按钮
    static let secondaryFill = NSColor.underPageBackgroundColor
    static let secondaryHoverFill = NSColor.quaternaryLabelColor
    static var hoverFill: NSColor { NSColor.quaternaryLabelColor }
    /// 控件统一高度：录制框用它与卡片行里的标准控件对齐
    static let controlHeight: CGFloat = 26

    /// 标题字体：系统无衬线。工具类界面不需要第二套展示字体，
    /// 层级靠字重与颜色区分，不靠换字体。
    static func display(size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func dynamicColor(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    static func tokens(for theme: InterfaceTheme) -> PrefsTokens {
        switch theme {
        case .viewfinder:
            let accent = dynamicColor(
                NSColor(srgbRed: 0.03, green: 0.33, blue: 0.31, alpha: 1),
                NSColor(srgbRed: 0.36, green: 0.86, blue: 0.78, alpha: 1)
            )
            let soft = dynamicColor(
                NSColor(srgbRed: 0.03, green: 0.33, blue: 0.31, alpha: 0.13),
                NSColor(srgbRed: 0.36, green: 0.86, blue: 0.78, alpha: 0.13)
            )
            return PrefsTokens(
                accent: accent, accentText: accent, accentSoft: soft,
                navSelectedFill: soft, navSelectedText: accent, navSelectedIcon: accent,
                cardCornerRadius: 10, controlCornerRadius: 7, navItemCornerRadius: 7, navItemHeight: 36
            )
        case .crosshair:
            let inverseFill = dynamicColor(
                NSColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 1),
                NSColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1)
            )
            let inverseInk = dynamicColor(
                NSColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1),
                NSColor(srgbRed: 0.10, green: 0.11, blue: 0.12, alpha: 1)
            )
            let textAccent = dynamicColor(
                NSColor(srgbRed: 0, green: 0.35, blue: 0.78, alpha: 1),
                NSColor(srgbRed: 0.42, green: 0.74, blue: 1.0, alpha: 1)
            )
            let softAccent = dynamicColor(
                NSColor(srgbRed: 0, green: 0.35, blue: 0.78, alpha: 0.13),
                NSColor(srgbRed: 0.42, green: 0.74, blue: 1.0, alpha: 0.13)
            )
            return PrefsTokens(
                accent: NSColor.controlAccentColor, accentText: textAccent, accentSoft: softAccent,
                navSelectedFill: inverseFill, navSelectedText: inverseInk, navSelectedIcon: inverseInk,
                cardCornerRadius: 8, controlCornerRadius: 6, navItemCornerRadius: 10, navItemHeight: 34
            )
        case .stack:
            let accent = dynamicColor(
                NSColor(srgbRed: 0.03, green: 0.33, blue: 0.31, alpha: 1),
                NSColor(srgbRed: 0.36, green: 0.86, blue: 0.78, alpha: 1)
            )
            let soft = dynamicColor(
                NSColor(srgbRed: 0.03, green: 0.33, blue: 0.31, alpha: 0.14),
                NSColor(srgbRed: 0.36, green: 0.86, blue: 0.78, alpha: 0.14)
            )
            let solidInk = NSColor(srgbRed: 0.98, green: 0.99, blue: 0.99, alpha: 1)
            return PrefsTokens(
                accent: accent, accentText: accent, accentSoft: soft,
                navSelectedFill: recordingFill, navSelectedText: solidInk, navSelectedIcon: solidInk,
                cardCornerRadius: 14, controlCornerRadius: 10, navItemCornerRadius: 12, navItemHeight: 40
            )
        }
    }
}

/// 分组面板：只比页面底亮一点的面（surface tint），**不画描边**，行之间用内缩分隔线。
/// 分组靠明度与留白，不靠边框盒子；控件自己保留描边，边界才分得清。
/// 只负责画底板，行内容由调用方用 `addRow` 追加。
private final class SettingsCardView: NSView {
    private let stack = NSStackView()
    private let tokens: PrefsTokens
    private var rowCount = 0

    override var isFlipped: Bool { true }

    init(tokens: PrefsTokens) {
        self.tokens = tokens
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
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

    override func draw(_ dirtyRect: NSRect) {
        PrefsTheme.cardBackground.setFill()
        NSBezierPath(
            roundedRect: bounds,
            xRadius: tokens.cardCornerRadius,
            yRadius: tokens.cardCornerRadius
        ).fill()
    }

    /// 追加一行；第一行之外自动插入分隔线。
    func addRow(_ view: NSView) {
        if rowCount > 0 {
            let rule = FillView(fill: PrefsTheme.separator)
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
    private let tokens: PrefsTokens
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

    init(title: String, symbolName: String, tokens: PrefsTokens) {
        self.title = title
        self.symbolName = symbolName
        self.tokens = tokens
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = tokens.navItemCornerRadius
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
            heightAnchor.constraint(equalToConstant: tokens.navItemHeight),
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    private func updateAppearance(animated: Bool) {
        let fill: NSColor
        if isSelected {
            fill = tokens.navSelectedFill
        } else if isHovering {
            fill = PrefsTheme.hoverFill
        } else {
            fill = .clear
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated && !UITheme.Motion.reduceMotion ? UITheme.Motion.micro : 0)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        // 图层颜色是静态 CGColor：动态色必须按本视图当前外观解析
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = fill.cgColor }
        CATransaction.commit()
        label.textColor = isSelected ? tokens.navSelectedText : PrefsTheme.primaryText
        iconView.contentTintColor = isSelected ? tokens.navSelectedIcon : PrefsTheme.secondaryText
    }
}

/// 三组主题选择器各自对应的预览对象。
private enum ThemePreviewKind {
    case menuBar
    case settings
    case toolbar

    var groupTitle: String {
        switch self {
        case .menuBar: return "菜单栏"
        case .settings: return "设置界面"
        case .toolbar: return "截图工具栏"
        }
    }

    func subtitle(for theme: InterfaceTheme) -> String {
        switch (self, theme) {
        case (.menuBar, .viewfinder): return "取景框与石青菜单"
        case (.menuBar, .crosshair): return "准星与简洁菜单"
        case (.menuBar, .stack): return "叠层与卡片菜单"
        case (.settings, .viewfinder): return "深青强调与柔和选中"
        case (.settings, .crosshair): return "系统强调与反白选中"
        case (.settings, .stack): return "实心胶囊与大圆角"
        case (.toolbar, .viewfinder): return "深青块选紧排按钮"
        case (.toolbar, .crosshair): return "白胶囊反白与描边"
        case (.toolbar, .stack): return "胶囊舱分组大圆角"
        }
    }
}

/// 主题选项卡：按所属组画出对应界面的迷你预览，点击即切换该组主题。
private final class ThemeOptionCardView: NSView {
    let theme: InterfaceTheme
    private let kind: ThemePreviewKind
    private let tokens: PrefsTokens
    var isSelected = false { didSet { needsDisplay = true } }
    private var isHovering = false { didSet { needsDisplay = true } }
    var onSelect: ((InterfaceTheme) -> Void)?
    private var trackingAreaRef: NSTrackingArea?
    private var hasKeyboardFocusRing = false
    private var suppressFocusRingForMouse = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(theme: InterfaceTheme, kind: ThemePreviewKind, tokens: PrefsTokens) {
        self.theme = theme
        self.kind = kind
        self.tokens = tokens
        super.init(frame: .zero)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(kind.groupTitle)样式 \(theme.title)")
        setAccessibilityHelp("按空格或回车切换为\(theme.title)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let bg: NSColor = isSelected ? tokens.accentSoft : (isHovering ? PrefsTheme.secondaryHoverFill : PrefsTheme.secondaryFill)
        bg.setFill()
        let radius = min(tokens.controlCornerRadius + 3, 12)
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: radius, yRadius: radius)
        card.fill()
        (isSelected ? tokens.accent : PrefsTheme.controlBorder).setStroke()
        card.lineWidth = isSelected ? 1.6 : 1
        card.stroke()

        drawHeaderIcon()

        let shortTitle: String
        switch theme {
        case .viewfinder: shortTitle = "A · 取景框"
        case .crosshair: shortTitle = "B · 十字准星"
        case .stack: shortTitle = "C · 叠层卡片"
        }
        (shortTitle as NSString).draw(
            at: CGPoint(x: 32, y: 10),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: isSelected ? tokens.accentText : PrefsTheme.primaryText,
            ]
        )
        (kind.subtitle(for: theme) as NSString).draw(
            at: CGPoint(x: 8, y: 34),
            withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .regular), .foregroundColor: PrefsTheme.secondaryText]
        )

        let strip = NSRect(x: 8, y: 55, width: bounds.width - 16, height: 30)
        switch kind {
        case .menuBar: drawMenuPreview(in: strip)
        case .settings: drawSettingsPreview(in: strip)
        case .toolbar: drawToolbarPreview(in: strip)
        }
        drawFocusIndicatorIfNeeded()
    }

    override func mouseDown(with event: NSEvent) {
        suppressFocusRingForMouse = true
        window?.makeFirstResponder(self)
        suppressFocusRingForMouse = false
        hasKeyboardFocusRing = false
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            onSelect?(theme)
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?(theme)
        return true
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { hasKeyboardFocusRing = !suppressFocusRingForMouse }
        needsDisplay = true
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { hasKeyboardFocusRing = false }
        needsDisplay = true
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hasKeyboardFocusRing = false }
    }

    private func drawFocusIndicatorIfNeeded() {
        guard hasKeyboardFocusRing, window != nil else { return }
        // Primer Focus Management：焦点指示需与选中描边区分；用系统焦点色、外晕和内缩间隔避免误读为第二张选中卡
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let haloRect = bounds.insetBy(dx: 3.5, dy: 3.5)
            let radius = max(3, min(tokens.controlCornerRadius + 3, 12) - 2.5)
            NSColor.controlAccentColor.withAlphaComponent(0.28).setStroke()
            let halo = NSBezierPath(roundedRect: haloRect, xRadius: radius, yRadius: radius)
            halo.lineWidth = 4
            halo.stroke()

            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(roundedRect: haloRect, xRadius: radius, yRadius: radius)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    private func drawHeaderIcon() {
        switch kind {
        case .menuBar:
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.translateBy(x: 9, y: 8)
                context.scaleBy(x: 1.2, y: 1.2)
                (isSelected ? tokens.accent : PrefsTheme.primaryText).set()
                MenuBarIcon.draw(in: context, theme: theme)
                context.restoreGState()
            }
        case .settings:
            let pt = PrefsTheme.tokens(for: theme)
            let box = NSRect(x: 8, y: 8, width: 22, height: 21)
            PrefsTheme.cardBackground.setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            (pt.navSelectedFill).setFill()
            NSBezierPath(roundedRect: NSRect(x: box.minX + 3, y: box.minY + 5, width: 8, height: 7), xRadius: 2, yRadius: 2).fill()
            pt.navSelectedText.setFill()
            NSRect(x: box.minX + 5, y: box.minY + 8, width: 4, height: 1.5).fill()
            PrefsTheme.controlBorder.setStroke()
            let border = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            border.lineWidth = 1
            border.stroke()
            PrefsTheme.secondaryText.setFill()
            NSRect(x: box.minX + 13, y: box.minY + 6, width: 6, height: 2).fill()
            NSRect(x: box.minX + 13, y: box.minY + 12, width: 5, height: 2).fill()
        case .toolbar:
            let t = UITheme.tokens(for: theme)
            let box = NSRect(x: 8, y: 8, width: 22, height: 21)
            UITheme.panelFill.setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            t.selectedFill.setFill()
            NSBezierPath(roundedRect: NSRect(x: box.minX + 3, y: box.minY + 5, width: 8, height: 11), xRadius: 2, yRadius: 2).fill()
            NSColor.white.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: NSRect(x: box.minX + 13, y: box.minY + 5, width: 6, height: 11), xRadius: 2, yRadius: 2).fill()
        }
    }

    private func drawMenuPreview(in strip: NSRect) {
        let t = UITheme.tokens(for: theme)
        t.menuPanelFill.setFill()
        NSBezierPath(roundedRect: strip, xRadius: 5, yRadius: 5).fill()
        if t.menuUsesCards {
            NSColor.white.setFill()
            NSBezierPath(roundedRect: strip.insetBy(dx: 2, dy: 2), xRadius: UITheme.menuCardCornerRadius, yRadius: UITheme.menuCardCornerRadius).fill()
        }
        for index in 0..<3 {
            let rowY = strip.minY + 4 + CGFloat(index) * 7.5
            UITheme.menuPrimaryTextColor.withAlphaComponent(index == 0 ? 0.85 : 0.55).setFill()
            NSRect(x: strip.minX + 8, y: rowY, width: 32, height: 4).fill()
            UITheme.keycapFill.setFill()
            NSBezierPath(roundedRect: NSRect(x: strip.maxX - 22, y: rowY - 1, width: 14, height: 6), xRadius: 2, yRadius: 2).fill()
        }
        UITheme.menuCardStroke.setStroke()
        let stroke = NSBezierPath(roundedRect: strip.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        stroke.lineWidth = 1
        stroke.stroke()
    }

    private func drawSettingsPreview(in strip: NSRect) {
        let pt = PrefsTheme.tokens(for: theme)
        let framePath = NSBezierPath(roundedRect: strip, xRadius: min(pt.cardCornerRadius * 0.5, 7), yRadius: min(pt.cardCornerRadius * 0.5, 7))
        PrefsTheme.cardBackground.setFill()
        framePath.fill()
        pt.navSelectedFill.setFill()
        NSBezierPath(roundedRect: NSRect(x: strip.minX + 5, y: strip.minY + 6, width: 30, height: 9), xRadius: min(pt.navItemCornerRadius * 0.5, 5), yRadius: min(pt.navItemCornerRadius * 0.5, 5)).fill()
        pt.navSelectedText.setFill()
        NSRect(x: strip.minX + 10, y: strip.minY + 9.5, width: 18, height: 2).fill()
        PrefsTheme.secondaryText.setFill()
        NSRect(x: strip.minX + 10, y: strip.minY + 20, width: 16, height: 2).fill()
        PrefsTheme.windowBackground.setFill()
        NSBezierPath(roundedRect: NSRect(x: strip.minX + 42, y: strip.minY + 5, width: strip.width - 49, height: strip.height - 10), xRadius: 3, yRadius: 3).fill()
        (pt.accentSoft).setFill()
        NSBezierPath(roundedRect: NSRect(x: strip.minX + 48, y: strip.minY + 10, width: 20, height: 8), xRadius: 3, yRadius: 3).fill()
        PrefsTheme.controlBorder.setStroke()
        let border = NSBezierPath(roundedRect: strip.insetBy(dx: 0.5, dy: 0.5), xRadius: min(pt.cardCornerRadius * 0.5, 7), yRadius: min(pt.cardCornerRadius * 0.5, 7))
        border.lineWidth = 1
        border.stroke()
    }

    private func drawToolbarPreview(in strip: NSRect) {
        let t = UITheme.tokens(for: theme)
        UITheme.panelFill.setFill()
        NSBezierPath(roundedRect: strip, xRadius: min(t.panelCornerRadius * 0.5, 7), yRadius: min(t.panelCornerRadius * 0.5, 7)).fill()
        if t.groupsToolsInPods {
            UITheme.podFill.setFill()
            NSBezierPath(roundedRect: NSRect(x: strip.minX + 4, y: strip.minY + 3, width: 78, height: strip.height - 6), xRadius: 6, yRadius: 6).fill()
        }
        for index in 0..<3 {
            let bRect = NSRect(x: strip.minX + 8 + CGFloat(index) * 24, y: strip.minY + 6, width: 16, height: 16)
            (index == 0 ? t.selectedFill : NSColor.white.withAlphaComponent(0.10)).setFill()
            NSBezierPath(roundedRect: bRect, xRadius: min(t.iconButtonCornerRadius * 0.4, 6), yRadius: min(t.iconButtonCornerRadius * 0.4, 6)).fill()
        }
        let accentRect = NSRect(x: strip.maxX - 38, y: strip.minY + 5, width: 32, height: 18)
        t.accentFill.setFill()
        let accentPath = NSBezierPath(roundedRect: accentRect, xRadius: min(t.labeledButtonCornerRadius * 0.5, 9), yRadius: min(t.labeledButtonCornerRadius * 0.5, 9))
        accentPath.fill()
        if t.accentOutlineWidth > 0, let outline = t.accentOutlineColor {
            outline.setStroke()
            accentPath.lineWidth = 1
            accentPath.stroke()
        }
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

    init(selected: InterfaceTheme, kind: ThemePreviewKind, tokens: PrefsTokens, onSelect: @escaping (InterfaceTheme) -> Void) {
        self.selectedTheme = selected
        cards = InterfaceTheme.allCases.map { ThemeOptionCardView(theme: $0, kind: kind, tokens: tokens) }
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 96))
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "点击卡片切换\(kind.groupTitle)样式，立即生效"
        for card in cards {
            card.translatesAutoresizingMaskIntoConstraints = true
            card.isSelected = card.theme == selected
            card.onSelect = onSelect
            addSubview(card)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let spacing: CGFloat = 12
        let cardWidth = max(80, (bounds.width - spacing * 2) / 3)
        for (index, card) in cards.enumerated() {
            card.frame = NSRect(x: CGFloat(index) * (cardWidth + spacing), y: 0, width: cardWidth, height: bounds.height)
        }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 380, height: 96) }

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
        PrefsTheme.secondaryFill.setFill()
        NSBezierPath(roundedRect: capRect, xRadius: 5, yRadius: 5).fill()
        PrefsTheme.controlBorder.setStroke()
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

private final class PreferencesPaneViewController: NSViewController {
    private let rootView: NSView

    init(rootView: NSView) {
        self.rootView = rootView
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = rootView
    }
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
    /// internal：测试需要断言侧栏走 NSSplitViewItem(sidebarWithViewController:)
    private(set) var splitViewController: NSSplitViewController?
    /// internal：回归测试需要模拟录制完成
    private(set) var captureRecorder: ShortcutRecorderButton?
    private var pinRecorder: ShortcutRecorderButton?
    private var fullScreenRecorder: ShortcutRecorderButton?
    /// internal：回归测试需要模拟录制完成
    private(set) var recordRecorder: ShortcutRecorderButton?
    private(set) var fullRecordRecorder: ShortcutRecorderButton?
    private var hotkeyWarningLabels: [NSTextField] = []
    private var resolutionPopup: NSPopUpButton?
    private var recordDelayPopup: NSPopUpButton?
    private var recordMenuBarSwitch: NSSwitch?
    private var recordFolderLabel: NSTextField?
    private var soundSwitch: NSSwitch?
    private var magnifierSwitch: NSSwitch?
    private var autoSaveSwitch: NSSwitch?
    private var launchSwitch: NSSwitch?
    private var glassSwitch: NSSwitch?
    private var folderLabel: NSTextField?
    private var historyPopup: NSPopUpButton?
    private var historyDiskPopup: NSPopUpButton?
    private var saveFormatPopup: NSPopUpButton?
    private var jpegQualityPopup: NSPopUpButton?
    private var delayPopup: NSPopUpButton?
    private var mosaicModePopup: NSPopUpButton?
    private var mosaicWidthPopup: NSPopUpButton?
    private var menuBarThemePicker: ThemePickerView?
    private var settingsThemePicker: ThemePickerView?
    private var toolbarThemePicker: ThemePickerView?
    private var prefsTokens: PrefsTokens { PrefsTheme.tokens(for: settings.settingsTheme) }
    private var usageGlobalGrid: UsageGridView?
    private var permissionLabel: NSTextField?
    private var permissionButton: NSButton?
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
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MyPaste 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        // 缩到 880 以下内容区的固定宽度约束会互相打架，底限就是初始尺寸
        window.contentMinSize = NSSize(width: 880, height: 620)
        // 最小化与缩放按钮置灰：只保留拖边缩放，窗口不会缩成图标也不会被一键放大
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.center()

        let splitViewController = NSSplitViewController()
        self.splitViewController = splitViewController
        self.window = window
        window.contentViewController = splitViewController
        window.setContentSize(NSSize(width: 880, height: 620))
        installPanes(selectedPage: PreferencesPage(rawValue: settings.preferencesPage) ?? .hotkeys, animated: false)
    }

    /// 用当前 `settings.settingsTheme` 重建侧栏与详情面板；切设置皮肤时保留同一个窗口实例、当前页与滚动位置。
    private func installPanes(selectedPage: PreferencesPage, animated: Bool) {
        guard let splitViewController else { return }
        let scrollOffsets = pageScrollViews.mapValues { $0.contentView.bounds.origin }
        for item in splitViewController.splitViewItems {
            splitViewController.removeSplitViewItem(item)
        }
        pageScrollViews.removeAll()
        navItems.removeAll()
        hotkeyWarningLabels.removeAll()

        let content = PreferencesRootView()
        content.fillColor = PrefsTheme.windowBackground

        let footerBar = FillView(fill: PrefsTheme.windowBackground)
        content.addSubview(footerBar)

        let footerRule = FillView(fill: PrefsTheme.separator)
        footerBar.addSubview(footerRule)

        let footer = NSTextField(labelWithString: "MyPaste 常驻菜单栏；屏幕录制权限变更后需要重新启动应用。")
        footer.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        footer.textColor = PrefsTheme.tertiaryText
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footer)

        let done = NSButton(title: "完成", target: self, action: #selector(closeWindow))
        done.bezelStyle = .rounded
        done.tintProminence = .primary
        done.keyEquivalent = "\r"
        done.translatesAutoresizingMaskIntoConstraints = false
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

        let sideItem = NSSplitViewItem(
            sidebarWithViewController: PreferencesPaneViewController(rootView: makeSidebar())
        )
        sideItem.minimumThickness = Self.sidebarWidth
        sideItem.maximumThickness = Self.sidebarWidth
        sideItem.canCollapse = false
        splitViewController.addSplitViewItem(sideItem)
        splitViewController.addSplitViewItem(
            NSSplitViewItem(viewController: PreferencesPaneViewController(rootView: content))
        )
        syncState()
        selectPage(selectedPage, animated: animated)
        if let origin = scrollOffsets[selectedPage], let scrollView = pageScrollViews[selectedPage] {
            scrollView.contentView.scroll(to: origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    // MARK: - 侧边栏

    /// 侧栏容器保持透明：NSSplitViewItem(sidebarWithViewController:) 在 macOS 26 上自带玻璃材质，
    /// 不能铺 FillView 或 NSVisualEffectView 把材质盖住。
    private func makeSidebar() -> NSView {
        let sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false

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
            let item = SettingsNavItem(title: page.title, symbolName: page.symbolName, tokens: prefsTokens)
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
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        // 覆盖式：不占布局宽度，文档宽度始终等于可视区宽度
        scrollView.scrollerStyle = .overlay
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
        window?.title = "MyPaste 设置 · \(page.title)"
        settings.preferencesPage = page.rawValue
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
        guard !UITheme.Motion.reduceMotion else { return }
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
        guard !UITheme.Motion.reduceMotion else { return }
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
        let capture = ShortcutRecorderButton(shortcut: settings.captureShortcut, settingsTheme: settings.settingsTheme)
        let pin = ShortcutRecorderButton(shortcut: settings.pinShortcut, settingsTheme: settings.settingsTheme)
        let fullScreen = ShortcutRecorderButton(shortcut: settings.fullScreenShortcut, settingsTheme: settings.settingsTheme)
        let record = ShortcutRecorderButton(shortcut: settings.recordShortcut, settingsTheme: settings.settingsTheme)
        let fullRecord = ShortcutRecorderButton(shortcut: settings.fullRecordShortcut, settingsTheme: settings.settingsTheme)
        captureRecorder = capture
        pinRecorder = pin
        fullScreenRecorder = fullScreen
        recordRecorder = record
        fullRecordRecorder = fullRecord
        capture.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .capture) }
        pin.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .pin) }
        fullScreen.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .fullScreen) }
        record.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .record) }
        fullRecord.onRecord = { [weak self] shortcut in self?.setShortcut(shortcut, kind: .fullRecord) }

        capture.setAccessibilityLabel("录制截图快捷键")
        pin.setAccessibilityLabel("录制贴图剪贴板快捷键")
        fullScreen.setAccessibilityLabel("录制全屏截图快捷键")
        record.setAccessibilityLabel("录制框选录屏快捷键")
        fullRecord.setAccessibilityLabel("录制全屏录屏快捷键")
        record.toolTip = "进入框选选择录制范围，选好后按倒计时开录；录制或倒计时中按下会停止或取消"
        fullRecord.toolTip = "录制鼠标所在的整块屏幕；录制或倒计时中按下会停止或取消"

        let warning = makeHotkeyWarningLabel()

        let resetHotkeys = NSButton(title: "恢复默认快捷键", target: self, action: #selector(resetHotkeys))
        resetHotkeys.bezelStyle = .regularSquare
        resetHotkeys.tintProminence = .none

        let card = SettingsCardView(tokens: prefsTokens)
        card.addRow(makeRow(title: "截图", control: capture))
        card.addRow(makeRow(title: "贴图剪贴板", control: pin))
        card.addRow(makeRow(title: "全屏截图到剪贴板", control: fullScreen))
        card.addRow(makeRow(title: "框选录屏", control: record))
        card.addRow(makeRow(title: "全屏录屏", control: fullRecord))
        card.addRow(makeRow(title: "", control: resetHotkeys, isCompact: true))
        return [card, warning]
    }

    private func makeHotkeyWarningLabel() -> NSTextField {
        let warning = NSTextField(labelWithString: "")
        warning.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        warning.textColor = prefsTokens.accentText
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
        let resolutionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for resolution in RecordingResolution.allCases {
            resolutionPopup.addItem(withTitle: resolution.title)
            resolutionPopup.lastItem?.representedObject = resolution.rawValue
        }
        resolutionPopup.target = self
        resolutionPopup.action = #selector(recordingResolutionChanged(_:))
        resolutionPopup.setAccessibilityLabel("分辨率")
        resolutionPopup.toolTip = "按屏幕宽高比缩小，不会放大超过屏幕原始像素"
        self.resolutionPopup = resolutionPopup

        let delayPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for seconds in AppSettings.recordDelays {
            delayPopup.addItem(withTitle: seconds == 0 ? "立即" : "\(seconds) 秒")
            delayPopup.lastItem?.tag = seconds
        }
        delayPopup.target = self
        delayPopup.action = #selector(recordDelayChanged(_:))
        delayPopup.setAccessibilityLabel("开始前倒计时")
        delayPopup.toolTip = "倒计时期间按 Esc 或点击倒计时取消；再按一次录屏快捷键也会取消"
        self.recordDelayPopup = delayPopup

        let menuBarSwitch = NSSwitch()
        menuBarSwitch.state = settings.recordIncludeMenuBar ? .on : .off
        menuBarSwitch.target = self
        menuBarSwitch.action = #selector(recordMenuBarSwitchChanged(_:))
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

        let resetRecordFolder = NSButton(title: "恢复默认", target: self, action: #selector(resetRecordFolder))
        resetRecordFolder.bezelStyle = .regularSquare
        resetRecordFolder.tintProminence = .none
        let chooseRecordFolder = NSButton(title: "选择…", target: self, action: #selector(chooseRecordFolder))
        chooseRecordFolder.bezelStyle = .regularSquare
        chooseRecordFolder.tintProminence = .none
        let recordFolderStack = NSStackView(views: [recordFolder, resetRecordFolder, chooseRecordFolder])
        recordFolderStack.orientation = .horizontal
        recordFolderStack.alignment = .centerY
        recordFolderStack.spacing = 10

        let card = SettingsCardView(tokens: prefsTokens)
        card.addRow(makeRow(title: "保存位置", control: recordFolderStack))
        card.addRow(makeRow(title: "分辨率", control: resolutionPopup))
        card.addRow(makeRow(title: "开始前倒计时", control: delayPopup))
        card.addRow(makeRow(title: "录制系统菜单栏", control: menuBarSwitch))

        let hint = NSTextField(wrappingLabelWithString: "框选录屏与全屏录屏的快捷键在「快捷键」页统一修改。框选支持拖框、点选窗口与手柄微调，Return 或双击确认，Esc 取消；确认后按上方倒计时开录。MP4 存到上方「保存位置」（默认 ~/Movies/MyPaste），与截图目录分开，不录音频。默认不录系统菜单栏（红点计时也不进成片）。")
        hint.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        hint.textColor = PrefsTheme.secondaryText
        hint.preferredMaxLayoutWidth = Self.contentWidth - 32
        hint.translatesAutoresizingMaskIntoConstraints = false
        return [card, hint]
    }

    // MARK: - 截图

    private func makeCaptureRows() -> [NSView] {
        let sound = NSSwitch()
        sound.state = settings.playSound ? .on : .off
        sound.target = self
        sound.action = #selector(soundSwitchChanged(_:))
        sound.setAccessibilityLabel("复制后播放声音")
        let magnifier = NSSwitch()
        magnifier.state = settings.showMagnifier ? .on : .off
        magnifier.target = self
        magnifier.action = #selector(magnifierSwitchChanged(_:))
        magnifier.setAccessibilityLabel("显示放大镜与像素取色")
        let autoSave = NSSwitch()
        autoSave.state = settings.autoSave ? .on : .off
        autoSave.target = self
        autoSave.action = #selector(autoSaveSwitchChanged(_:))
        autoSave.setAccessibilityLabel("复制后自动保存到文件夹")
        let clickOutside = NSSwitch()
        clickOutside.state = settings.clickOutsideSelectionSelectsFullScreen ? .on : .off
        clickOutside.target = self
        clickOutside.action = #selector(clickOutsideSwitchChanged(_:))
        clickOutside.setAccessibilityLabel("已有选区时单击选区外改为全屏")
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
        let chooseFolder = NSButton(title: "选择…", target: self, action: #selector(chooseFolder))
        chooseFolder.bezelStyle = .regularSquare
        chooseFolder.tintProminence = .none
        let folderStack = NSStackView(views: [folder, chooseFolder])
        folderStack.orientation = .horizontal
        folderStack.alignment = .centerY
        folderStack.spacing = 10

        let historyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for limit in [20, 50, 100, 200] {
            historyPopup.addItem(withTitle: "\(limit) 张")
            historyPopup.lastItem?.tag = limit
        }
        historyPopup.target = self
        historyPopup.action = #selector(historyLimitChanged(_:))
        historyPopup.setAccessibilityLabel("保留历史记录")
        self.historyPopup = historyPopup

        let historyDiskPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for limit in [200, 500, 1024, 2048] {
            historyDiskPopup.addItem(withTitle: "\(limit) MB")
            historyDiskPopup.lastItem?.tag = limit
        }
        historyDiskPopup.target = self
        historyDiskPopup.action = #selector(historyDiskLimitChanged(_:))
        historyDiskPopup.setAccessibilityLabel("历史磁盘上限")
        self.historyDiskPopup = historyDiskPopup

        let saveFormatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for format in SaveFormat.allCases {
            saveFormatPopup.addItem(withTitle: format.displayName)
            saveFormatPopup.lastItem?.representedObject = format.rawValue
        }
        saveFormatPopup.target = self
        saveFormatPopup.action = #selector(saveFormatChanged(_:))
        saveFormatPopup.setAccessibilityLabel("默认保存格式")
        self.saveFormatPopup = saveFormatPopup

        // 档位含默认 0.92，避免 syncState 找不到对应项
        let jpegQualityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for quality in [100, 92, 85, 75, 60] {
            jpegQualityPopup.addItem(withTitle: quality == 92 ? "92%（默认）" : "\(quality)%")
            jpegQualityPopup.lastItem?.tag = quality
        }
        jpegQualityPopup.target = self
        jpegQualityPopup.action = #selector(jpegQualityChanged(_:))
        jpegQualityPopup.setAccessibilityLabel("JPEG 质量")
        self.jpegQualityPopup = jpegQualityPopup

        let delayPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (title, seconds) in [("立即", 0), ("3 秒", 3), ("5 秒", 5)] {
            delayPopup.addItem(withTitle: title)
            delayPopup.lastItem?.tag = seconds
        }
        delayPopup.target = self
        delayPopup.action = #selector(captureDelayChanged(_:))
        delayPopup.setAccessibilityLabel("截图倒计时")
        delayPopup.toolTip = "倒计时期间可先打开菜单或提示，按 Esc 取消"
        self.delayPopup = delayPopup

        let mosaicModePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for mode in MosaicMode.allCases {
            mosaicModePopup.addItem(withTitle: mode.title)
            mosaicModePopup.lastItem?.representedObject = mode.rawValue
        }
        mosaicModePopup.target = self
        mosaicModePopup.action = #selector(mosaicModeChanged(_:))
        mosaicModePopup.setAccessibilityLabel("马赛克默认模式")
        mosaicModePopup.toolTip = "像素马赛克使用原图色块遮挡；彩色涂鸦使用色板颜色实心涂抹"
        self.mosaicModePopup = mosaicModePopup

        let mosaicWidthPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for lineWidth in Annotation.mosaicLineWidthPresets {
            let brush = Int(Annotation.mosaicBrushWidth(lineWidth: lineWidth).rounded())
            mosaicWidthPopup.addItem(withTitle: "\(brush) pt")
            mosaicWidthPopup.lastItem?.tag = Int(lineWidth)
        }
        mosaicWidthPopup.target = self
        mosaicWidthPopup.action = #selector(mosaicWidthChanged(_:))
        mosaicWidthPopup.setAccessibilityLabel("马赛克笔刷粗细")
        self.mosaicWidthPopup = mosaicWidthPopup

        // 抓取行为与保存分两张卡片：一组是「截图时」，一组是「存到哪里」
        let captureCard = SettingsCardView(tokens: prefsTokens)
        captureCard.addRow(makeRow(title: "复制后播放声音", control: sound))
        captureCard.addRow(makeRow(title: "显示放大镜与像素取色", control: magnifier))
        captureCard.addRow(makeRow(title: "截图倒计时", control: delayPopup))
        captureCard.addRow(makeRow(title: "已有选区时单击选区外改为全屏", control: clickOutside))

        let mosaicCard = SettingsCardView(tokens: prefsTokens)
        mosaicCard.addRow(makeRow(title: "马赛克默认模式", control: mosaicModePopup))
        mosaicCard.addRow(makeRow(title: "马赛克笔刷粗细", control: mosaicWidthPopup))

        let saveCard = SettingsCardView(tokens: prefsTokens)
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
        let launch = NSSwitch()
        launch.state = .off
        launch.target = self
        launch.action = #selector(launchSwitchChanged(_:))
        launch.setAccessibilityLabel("开机自动启动")
        launchSwitch = launch

        let glass = NSSwitch()
        glass.state = settings.glassEnabled ? .on : .off
        glass.target = self
        glass.action = #selector(glassSwitchChanged(_:))
        glass.setAccessibilityLabel("浮层玻璃材质")
        glass.toolTip = "开启后截图工具栏使用系统毛玻璃面板；开启系统「减少透明度」或「增加对比度」时自动使用不透明面板"
        glassSwitch = glass

        let permissionLabel = NSTextField(labelWithString: "")
        permissionLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        self.permissionLabel = permissionLabel
        let openPermission = NSButton(title: "打开系统设置", target: self, action: #selector(openPermissionSettings))
        openPermission.bezelStyle = .regularSquare
        openPermission.tintProminence = .none
        permissionButton = openPermission
        let permissionStack = NSStackView(views: [permissionLabel, openPermission])
        permissionStack.orientation = .horizontal
        permissionStack.alignment = .centerY
        permissionStack.spacing = 12

        let card = SettingsCardView(tokens: prefsTokens)
        card.addRow(makeRow(title: "开机自动启动", control: launch))
        card.addRow(makeRow(title: "屏幕录制权限", control: permissionStack))
        card.addRow(makeRow(title: "浮层玻璃材质", control: glass))

        let themeCard = SettingsCardView(tokens: prefsTokens)
        themeCard.addRow(makeCardTitleRow("样式主题（三组独立设置）"))
        let menuRow = makeThemeAxisRow(title: "菜单栏与下拉菜单", caption: "图标与菜单面板样式", kind: .menuBar, selected: settings.menuBarTheme) { [weak self] theme in
            guard let self else { return }
            self.settings.menuBarTheme = theme
            self.syncState()
        }
        menuBarThemePicker = menuRow.picker

        let settingsRow = makeThemeAxisRow(title: "设置界面", caption: "当前窗口皮肤，即点即换", kind: .settings, selected: settings.settingsTheme) { [weak self] theme in
            guard let self, theme != self.settings.settingsTheme else { return }
            self.settings.settingsTheme = theme
            self.installPanes(selectedPage: self.selectedPage, animated: false)
        }
        settingsThemePicker = settingsRow.picker

        let toolbarRow = makeThemeAxisRow(title: "截图工具栏", caption: "标注工具条布局与配色", kind: .toolbar, selected: settings.toolbarTheme) { [weak self] theme in
            guard let self else { return }
            self.settings.toolbarTheme = theme
            self.syncState()
        }
        toolbarThemePicker = toolbarRow.picker

        themeCard.addRow(menuRow.view)
        themeCard.addRow(settingsRow.view)
        themeCard.addRow(toolbarRow.view)
        return [themeCard, card]
    }

    private func makeThemeAxisRow(
        title: String,
        caption: String,
        kind: ThemePreviewKind,
        selected: InterfaceTheme,
        onSelect: @escaping (InterfaceTheme) -> Void
    ) -> (view: NSView, picker: ThemePickerView) {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: 114).isActive = true

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = PrefsTheme.primaryText
        let captionLabel = NSTextField(labelWithString: caption)
        captionLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        captionLabel.textColor = PrefsTheme.secondaryText
        let labelStack = NSStackView(views: [titleLabel, captionLabel])
        labelStack.orientation = .vertical
        labelStack.alignment = .leading
        labelStack.spacing = 3
        labelStack.translatesAutoresizingMaskIntoConstraints = false

        let picker = ThemePickerView(selected: selected, kind: kind, tokens: prefsTokens, onSelect: onSelect)
        container.addSubview(labelStack)
        container.addSubview(picker)
        NSLayoutConstraint.activate([
            labelStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            labelStack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            labelStack.widthAnchor.constraint(equalToConstant: 136),

            picker.leadingAnchor.constraint(equalTo: labelStack.trailingAnchor, constant: 14),
            picker.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            picker.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
            picker.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9),
        ])
        return (container, picker)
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
        let introCard = SettingsCardView(tokens: prefsTokens)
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
        let globalCard = SettingsCardView(tokens: prefsTokens)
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
        let editorCard = SettingsCardView(tokens: prefsTokens)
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
        let pinCard = SettingsCardView(tokens: prefsTokens)
        pinCard.addRow(makeCardTitleRow("03  贴图窗口"))
        pinCard.addRow(makePaddedRow(pinBody))

        // 04 使用说明与注意事项
        let notesCard = SettingsCardView(tokens: prefsTokens)
        notesCard.addRow(makeCardTitleRow("04  使用说明与注意事项"))
        notesCard.addRow(makePaddedRow(Self.makeNotesList(tokens: prefsTokens)))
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

    private static func makeNotesList(tokens: PrefsTokens) -> NSView {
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
            let tagView = FillView(fill: tokens.accentSoft, cornerRadius: 6)
            let tagLabel = NSTextField(labelWithString: note.lead)
            tagLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            tagLabel.textColor = tokens.accentText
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
        menuBarThemePicker?.setSelected(settings.menuBarTheme)
        settingsThemePicker?.setSelected(settings.settingsTheme)
        toolbarThemePicker?.setSelected(settings.toolbarTheme)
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
        soundSwitch?.state = settings.playSound ? .on : .off
        magnifierSwitch?.state = settings.showMagnifier ? .on : .off
        autoSaveSwitch?.state = settings.autoSave ? .on : .off
        recordMenuBarSwitch?.state = settings.recordIncludeMenuBar ? .on : .off
        glassSwitch?.state = settings.glassEnabled ? .on : .off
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
        permissionLabel?.textColor = granted ? .systemGreen : prefsTokens.accentText
        permissionButton?.title = granted ? "系统设置" : "去开启"
    }

    private func refreshLaunchAtLoginState() {
        let status = SMAppService.mainApp.status
        launchSwitch?.state = status == .enabled ? .on : .off
    }

    // MARK: - 开关

    @objc private func soundSwitchChanged(_ sender: NSSwitch) {
        settings.playSound = sender.state == .on
    }

    @objc private func magnifierSwitchChanged(_ sender: NSSwitch) {
        settings.showMagnifier = sender.state == .on
    }

    @objc private func autoSaveSwitchChanged(_ sender: NSSwitch) {
        settings.autoSave = sender.state == .on
    }

    @objc private func clickOutsideSwitchChanged(_ sender: NSSwitch) {
        settings.clickOutsideSelectionSelectsFullScreen = sender.state == .on
    }

    @objc private func recordMenuBarSwitchChanged(_ sender: NSSwitch) {
        settings.recordIncludeMenuBar = sender.state == .on
    }

    @objc private func launchSwitchChanged(_ sender: NSSwitch) {
        applyLaunchAtLogin(sender.state == .on)
    }

    @objc private func glassSwitchChanged(_ sender: NSSwitch) {
        settings.glassEnabled = sender.state == .on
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
            launchSwitch?.state = enable ? .off : .on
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
