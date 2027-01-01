import AppKit
import MyPasteCore
import QuartzCore

/// 截图覆盖层与编辑器浮层的**共享视觉规范**。
///
/// 覆盖层始终是深色（画布与工具栏都固定 `darkAqua`），所以这里用固定色值而不是
/// 语义色，保证编辑器工具栏、尺寸徽标、放大镜信息条、提示条、窗口高亮标签
/// 看起来是同一套设计语言。改动圆角 / 底色 / 描边请只改这里，不要在各个绘制函数里写魔法数字。
enum UITheme {
    // MARK: - 面板

    /// 浮层面板圆角（工具栏、提示条、放大镜信息条共用）
    static let panelCornerRadius: CGFloat = 11
    /// 小控件圆角（按钮悬停底、尺寸徽标、窗口标题标签）
    static let controlCornerRadius: CGFloat = 6

    /// 浮层面板底色：近黑、略透，叠在任意截图内容上都保持对比
    static var panelFill: NSColor {
        NSColor(calibratedRed: 0.075, green: 0.08, blue: 0.09, alpha: 0.95)
    }
    /// 浮层面板描边：1pt 半透明白，勾勒边界又不抢内容
    static var panelStroke: NSColor { NSColor.white.withAlphaComponent(0.16) }
    /// 面板内的分隔线（工具栏分区、信息条内部分隔）
    static var panelSeparator: NSColor { NSColor.white.withAlphaComponent(0.16) }

    /// 面板投影：让浮层从截图内容上「浮起来」，与系统菜单层级一致
    static func applyPanelShadow(to layer: CALayer) {
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.42
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)
    }

    // MARK: - 控件状态（工具栏按钮 / 色块 / 线宽）

    /// 品牌深青强调色（与设置页 `PrefsTheme.accent`、应用图标渐变同源）
    static var brandAccent: NSColor {
        NSColor(srgbRed: 0.043, green: 0.431, blue: 0.412, alpha: 1)
    }

    /// 悬停底色
    static var hoverFill: NSColor { NSColor.white.withAlphaComponent(0.12) }
    /// 选中底色（当前工具、当前线宽）：随界面主题变化（方案 B 为反白胶囊）
    static var selectedFill: NSColor {
        tokens(for: AppSettings.shared.interfaceTheme).selectedFill
    }

    // MARK: - 文字

    /// 浮层主文字
    static var primaryText: NSColor { NSColor.white.withAlphaComponent(0.95) }
    /// 浮层次要文字（坐标、RGB、提示）
    static var secondaryText: NSColor { NSColor.white.withAlphaComponent(0.56) }
    /// 等宽数字字体：尺寸 / 坐标 / 颜色值等需要稳定排版的文字
    static func monospacedFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    // MARK: - 工具栏细节（不随主题变化）

    /// 图标 / 线宽圆点的默认墨水色：略透的白
    static var inkDimmed: NSColor { NSColor.white.withAlphaComponent(0.92) }
    /// 文字工具引导描边：强调色随外观解析，必须每次按当前外观取值
    static var hintStrokeColor: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.9) }
    static let hintStrokeWidth: CGFloat = 1
    /// 色板圆点的描边与悬停外环
    static var swatchBorderColor: NSColor { NSColor.black.withAlphaComponent(0.35) }
    static var swatchHoverRingColor: NSColor { NSColor.white.withAlphaComponent(0.55) }
    /// 选项区（马赛克笔刷、字号）的悬停底：比按钮悬停底更淡
    static var softHoverFill: NSColor { NSColor.white.withAlphaComponent(0.1) }
    static let highlightCornerRadius: CGFloat = 5
    static let brushHighlightCornerRadius: CGFloat = 7
    /// 马赛克分段开关的轨道 / 悬停段 / 未选中文字
    static var segmentTrackFill: NSColor { NSColor.white.withAlphaComponent(0.08) }
    static var segmentHoverFill: NSColor { NSColor.white.withAlphaComponent(0.08) }
    static var segmentIdleLabelColor: NSColor { NSColor.white.withAlphaComponent(0.76) }
    static let segmentTrackCornerRadius: CGFloat = 8
    static let segmentCornerRadius: CGFloat = 6
    static var fontSizeLabelColor: NSColor { NSColor.white.withAlphaComponent(0.88) }
    static var chevronStrokeColor: NSColor { NSColor.white.withAlphaComponent(0.42) }
    static var mosaicSizeLabelColor: NSColor { NSColor.white.withAlphaComponent(0.86) }

    // MARK: - 下拉面板配色（不随主题变化）

    static let menuRowCornerRadius: CGFloat = 7
    static let keycapCornerRadius: CGFloat = 5
    static var menuPrimaryTextColor: NSColor { NSColor(srgbRed: 0.078, green: 0.086, blue: 0.102, alpha: 1) }
    static var menuDisabledTextColor: NSColor { NSColor(srgbRed: 0.62, green: 0.65, blue: 0.69, alpha: 1) }
    static var menuWarningTextColor: NSColor { NSColor(srgbRed: 0.78, green: 0.33, blue: 0.02, alpha: 1) }
    static var menuActiveShortcutColor: NSColor { NSColor.white.withAlphaComponent(0.88) }
    static var keycapFill: NSColor { NSColor(srgbRed: 0.949, green: 0.957, blue: 0.969, alpha: 1) }
    static var keycapStroke: NSColor { NSColor(srgbRed: 0.84, green: 0.855, blue: 0.88, alpha: 1) }
    static var menuChevronColor: NSColor { NSColor(srgbRed: 0.55, green: 0.58, blue: 0.63, alpha: 1) }
    static var menuSectionTitleColor: NSColor { NSColor(srgbRed: 0.43, green: 0.47, blue: 0.52, alpha: 1) }
    static var menuSeparatorColor: NSColor { NSColor(srgbRed: 0.89, green: 0.91, blue: 0.93, alpha: 1) }
    static var menuHeaderGradientStart: NSColor { NSColor(srgbRed: 0.086, green: 0.318, blue: 0.349, alpha: 1) }
    static var menuHeaderGradientEnd: NSColor { NSColor(srgbRed: 0.031, green: 0.145, blue: 0.180, alpha: 1) }
    static var menuHeaderShortcutColor: NSColor { NSColor.white.withAlphaComponent(0.78) }

    // MARK: - 界面主题令牌

    /// 一套界面主题的全部外观令牌。
    ///
    /// 工具栏按钮几何、强调 / 选中画法、自绘下拉面板的行高与分区标题位置、卡片与分隔线
    /// 都只从这里取值；视图里不再按 `theme` 分支。改主题外观只改下面三组实例。
    struct ThemeTokens {
        // 工具栏按钮几何
        let labeledButtonWidth: CGFloat
        let labeledButtonHeight: CGFloat
        let labeledButtonCornerRadius: CGFloat
        let labeledSymbolPointSize: CGFloat
        let iconButtonWidth: CGFloat
        let iconButtonHeight: CGFloat
        let iconButtonCornerRadius: CGFloat
        let iconSymbolPointSize: CGFloat
        // 面板与行布局
        let panelCornerRadius: CGFloat
        let toolRowSpacing: CGFloat
        let copyButtonShowsLabel: Bool
        let groupsToolsInPods: Bool
        // 胶囊舱：只在 groupsToolsInPods 为真时构造
        let podCornerRadius: CGFloat
        let podFill: NSColor
        let podInsetX: CGFloat
        let podInsetY: CGFloat
        let podSpacing: CGFloat
        let podHeight: CGFloat
        // 按钮状态：强调按钮画法（实心填充 / 描边）、选中底与选中前景
        let accentFill: NSColor
        let accentHoverFill: NSColor
        let accentOutlineWidth: CGFloat
        let accentOutlineColor: NSColor?
        let selectedFill: NSColor
        let selectedInk: NSColor
        let selectedDotInk: NSColor
        // 自绘下拉面板
        let menuPanelFill: NSColor
        let menuUsesCards: Bool
        let menuTopInset: CGFloat
        let menuRowPitch: CGFloat
        let menuTitleX: CGFloat
        let menuTitleWidth: CGFloat
        let menuTitleHeight: CGFloat
        let menuTitleTopOffset: CGFloat
        let menuFirstRowTopOffset: CGFloat
        let menuRowX: CGFloat
        let menuRowWidthInset: CGFloat
        let menuRowHeight: CGFloat
        let menuSectionSeparatorTopGap: CGFloat
        let menuSectionSeparatorBottomGap: CGFloat
        let menuCardX: CGFloat
        let menuCardWidthInset: CGFloat
        let menuCardBottomPadding: CGFloat
        let menuCardGap: CGFloat
        let menuCardCornerRadius: CGFloat
        let menuCardStroke: NSColor
        let menuWarningRowHeight: CGFloat
        let menuWarningRowStep: CGFloat
        let menuWarningCardTopOffset: CGFloat
        let menuWarningSeparatorOffset: CGFloat
        let menuWarningTopGap: CGFloat
    }

    static func tokens(for theme: InterfaceTheme) -> ThemeTokens {
        switch theme {
        case .viewfinder: return viewfinderTokens
        case .crosshair: return crosshairTokens
        case .stack: return stackTokens
        }
    }

    private static let viewfinderTokens = ThemeTokens(
        labeledButtonWidth: 62, labeledButtonHeight: 28, labeledButtonCornerRadius: 7, labeledSymbolPointSize: 13,
        iconButtonWidth: 30, iconButtonHeight: 28, iconButtonCornerRadius: 7, iconSymbolPointSize: 13.5,
        panelCornerRadius: 11, toolRowSpacing: 2, copyButtonShowsLabel: true, groupsToolsInPods: false,
        podCornerRadius: 15, podFill: NSColor.white.withAlphaComponent(0.07), podInsetX: 4, podInsetY: 2, podSpacing: 2, podHeight: 32,
        accentFill: brandAccent, accentHoverFill: brandAccent.withAlphaComponent(0.95),
        accentOutlineWidth: 0, accentOutlineColor: nil,
        selectedFill: brandAccent, selectedInk: NSColor.white, selectedDotInk: NSColor.white.withAlphaComponent(0.92),
        menuPanelFill: NSColor(srgbRed: 0.973, green: 0.978, blue: 0.984, alpha: 1),
        menuUsesCards: false,
        menuTopInset: 8, menuRowPitch: 33,
        menuTitleX: 16, menuTitleWidth: 220, menuTitleHeight: 20, menuTitleTopOffset: 0,
        menuFirstRowTopOffset: 22, menuRowX: 8, menuRowWidthInset: 16, menuRowHeight: 31,
        menuSectionSeparatorTopGap: 3, menuSectionSeparatorBottomGap: 9,
        menuCardX: 9, menuCardWidthInset: 18, menuCardBottomPadding: 5, menuCardGap: 10,
        menuCardCornerRadius: 9, menuCardStroke: NSColor(srgbRed: 0.906, green: 0.925, blue: 0.945, alpha: 1),
        menuWarningRowHeight: 30, menuWarningRowStep: 32,
        menuWarningCardTopOffset: 5, menuWarningSeparatorOffset: 2, menuWarningTopGap: 10
    )

    private static let crosshairTokens = ThemeTokens(
        labeledButtonWidth: 62, labeledButtonHeight: 28, labeledButtonCornerRadius: 14, labeledSymbolPointSize: 13,
        iconButtonWidth: 28, iconButtonHeight: 28, iconButtonCornerRadius: 8, iconSymbolPointSize: 13,
        panelCornerRadius: 14, toolRowSpacing: 2, copyButtonShowsLabel: false, groupsToolsInPods: false,
        podCornerRadius: 15, podFill: NSColor.white.withAlphaComponent(0.07), podInsetX: 4, podInsetY: 2, podSpacing: 2, podHeight: 32,
        accentFill: NSColor.clear, accentHoverFill: NSColor.white.withAlphaComponent(0.14),
        accentOutlineWidth: 1.2, accentOutlineColor: NSColor.white.withAlphaComponent(0.85),
        selectedFill: NSColor.white.withAlphaComponent(0.95), selectedInk: brandAccent, selectedDotInk: brandAccent.withAlphaComponent(0.92),
        menuPanelFill: NSColor(srgbRed: 0.973, green: 0.978, blue: 0.984, alpha: 1),
        menuUsesCards: false,
        menuTopInset: 8, menuRowPitch: 33,
        menuTitleX: 16, menuTitleWidth: 220, menuTitleHeight: 20, menuTitleTopOffset: 0,
        menuFirstRowTopOffset: 22, menuRowX: 8, menuRowWidthInset: 16, menuRowHeight: 31,
        menuSectionSeparatorTopGap: 3, menuSectionSeparatorBottomGap: 9,
        menuCardX: 9, menuCardWidthInset: 18, menuCardBottomPadding: 5, menuCardGap: 10,
        menuCardCornerRadius: 9, menuCardStroke: NSColor(srgbRed: 0.906, green: 0.925, blue: 0.945, alpha: 1),
        menuWarningRowHeight: 30, menuWarningRowStep: 32,
        menuWarningCardTopOffset: 5, menuWarningSeparatorOffset: 2, menuWarningTopGap: 10
    )

    private static let stackTokens = ThemeTokens(
        labeledButtonWidth: 66, labeledButtonHeight: 30, labeledButtonCornerRadius: 15, labeledSymbolPointSize: 13,
        iconButtonWidth: 28, iconButtonHeight: 28, iconButtonCornerRadius: 12, iconSymbolPointSize: 13,
        panelCornerRadius: 16, toolRowSpacing: 8, copyButtonShowsLabel: true, groupsToolsInPods: true,
        podCornerRadius: 15, podFill: NSColor.white.withAlphaComponent(0.07), podInsetX: 4, podInsetY: 2, podSpacing: 2, podHeight: 32,
        accentFill: brandAccent, accentHoverFill: brandAccent.withAlphaComponent(0.95),
        accentOutlineWidth: 0, accentOutlineColor: nil,
        selectedFill: brandAccent, selectedInk: NSColor.white, selectedDotInk: NSColor.white.withAlphaComponent(0.92),
        menuPanelFill: NSColor(srgbRed: 0.955, green: 0.968, blue: 0.976, alpha: 1),
        menuUsesCards: true,
        menuTopInset: 66, menuRowPitch: 31,
        menuTitleX: 20, menuTitleWidth: 200, menuTitleHeight: 20, menuTitleTopOffset: 5,
        menuFirstRowTopOffset: 26, menuRowX: 14, menuRowWidthInset: 28, menuRowHeight: 29,
        menuSectionSeparatorTopGap: 3, menuSectionSeparatorBottomGap: 9,
        menuCardX: 9, menuCardWidthInset: 18, menuCardBottomPadding: 5, menuCardGap: 10,
        menuCardCornerRadius: 9, menuCardStroke: NSColor(srgbRed: 0.906, green: 0.925, blue: 0.945, alpha: 1),
        menuWarningRowHeight: 30, menuWarningRowStep: 32,
        menuWarningCardTopOffset: 5, menuWarningSeparatorOffset: 2, menuWarningTopGap: 10
    )

    // MARK: - 覆盖层遮罩

    /// 未选区时的遮罩：足够暗以突出十字线，又不至于看不清窗口内容
    static let dimmingUnselected: CGFloat = 0.22
    /// 有选区时的遮罩：选区外压暗，聚焦选区内容
    static let dimmingSelected: CGFloat = 0.42

    // MARK: - 绘制辅助

    /// 画一个带描边的浮层面板。圆角、底色、描边都取自本规范。
    static func drawPanel(in rect: NSRect, radius: CGFloat = panelCornerRadius) {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        panelFill.setFill()
        path.fill()
        panelStroke.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    /// 画一枚胶囊徽标（尺寸、窗口标题、提示条共用），返回文字可用区域。
    @discardableResult
    static func drawBadge(
        text: String,
        font: NSFont,
        textColor: NSColor,
        in rect: NSRect,
        fill: NSColor? = nil,
        radius: CGFloat = controlCornerRadius,
        insets: CGSize = CGSize(width: 9, height: 5)
    ) -> CGRect {
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        (fill ?? panelFill).setFill()
        path.fill()
        panelStroke.setStroke()
        path.lineWidth = 1
        path.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let origin = CGPoint(
            x: rect.minX + insets.width,
            y: rect.minY + (rect.height - textSize.height) / 2
        )
        (text as NSString).draw(at: origin, withAttributes: attributes)
        return CGRect(origin: origin, size: textSize)
    }

    // MARK: - 动效

    /// 全局动效规范：时长与缓动只在这里定义，不要在各处硬编码。
    ///
    /// 语义按「元素在屏幕上的重要性」分档：
    /// - `micro`：状态反馈（按钮底色、选中态），用户视线停留极短
    /// - `control`：浮层出现 / 消失（工具栏、提示条、输入框）
    /// - `panel`：较大面板的入场（设置窗口、贴图窗口）
    ///
    /// 缓动统一走 `easeOut`：入场快、收尾稳，避免线性带来的机械感。
    enum Motion {
        /// 状态反馈：按钮底色、选中态、hover
        static let micro: TimeInterval = 0.16
        /// 浮层出现 / 消失
        static let control: TimeInterval = 0.15
        /// 消失比出现略快：用户已经决定关掉它，不必拖泥带水
        static let controlDismiss: TimeInterval = 0.12
        /// 大面板入场
        static let panel: TimeInterval = 0.18
        /// 设置窗口整页入场：交互过渡统一压在 140–240ms 内，超过就会显得拖
        static let page: TimeInterval = 0.24
        /// 分页错峰步进
        static let stagger: TimeInterval = 0.035

        /// 全局统一缓动
        static let easeOut = CAMediaTimingFunction(name: .easeOut)

        /// 在图层上跑一段淡入 + 位移动画。
        /// 模型值必须是最终状态（调用方先设好），动画只负责过程表现。
        static func fadeIn(
            _ layer: CALayer,
            duration: TimeInterval = Motion.control,
            delay: CFTimeInterval = 0,
            distance: CGFloat = 0
        ) {
            let begin = CACurrentMediaTime() + delay
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.beginTime = begin
            fade.fillMode = .backwards
            fade.timingFunction = easeOut
            layer.add(fade, forKey: "mypaste.fadeIn")

            guard distance != 0 else { return }
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = -distance
            slide.toValue = 0
            slide.duration = duration
            slide.beginTime = begin
            slide.fillMode = .backwards
            slide.timingFunction = easeOut
            layer.add(slide, forKey: "mypaste.slideIn")
        }

        /// 淡出动画；`completion` 在动画真正结束（而非仅被安排）时调用，
        /// 适合把「关窗」「移除视图」这类收尾动作放在动画之后。
        static func fadeOut(
            _ layer: CALayer,
            duration: TimeInterval = Motion.controlDismiss,
            completion: (() -> Void)? = nil
        ) {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.opacity
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = easeOut
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "mypaste.fadeOut")
            guard let completion else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: completion)
        }
    }
}

/// 悬停追踪区域的统一安装方式。
/// 这段代码在 11 处视图里各写了一遍：改一处忘另一处，症状是「悬停没反应」
/// 或「移出去还亮着」，而且没人会去查剩下那几处。
enum HoverTracking {
    static func install(
        on view: NSView,
        options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
    ) -> NSTrackingArea {
        let area = NSTrackingArea(rect: view.bounds, options: options, owner: view, userInfo: nil)
        view.addTrackingArea(area)
        return area
    }
}
