import AppKit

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

    /// 悬停底色
    static var hoverFill: NSColor { NSColor.white.withAlphaComponent(0.12) }
    /// 选中底色（当前工具、当前线宽）
    static var selectedFill: NSColor { NSColor.white.withAlphaComponent(0.24) }
    /// 选中态的强调描边（色块外圈）
    static var selectedStroke: NSColor { NSColor.white.withAlphaComponent(0.95) }
    /// 不可用控件的不透明度
    static let disabledAlpha: CGFloat = 0.35

    // MARK: - 文字

    /// 浮层主文字
    static var primaryText: NSColor { NSColor.white.withAlphaComponent(0.95) }
    /// 浮层次要文字（坐标、RGB、提示）
    static var secondaryText: NSColor { NSColor.white.withAlphaComponent(0.56) }
    /// 等宽数字字体：尺寸 / 坐标 / 颜色值等需要稳定排版的文字
    static func monospacedFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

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
}
