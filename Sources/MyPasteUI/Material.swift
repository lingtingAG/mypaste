import AppKit
import MyPasteCore

/// 承载材质面板的内容视图：玻璃/材质开启时不画自己的底色与描边，关闭时保持原画法。
protocol MaterialPanelContent: AnyObject {
    var drawsPanelBackground: Bool { get set }
}

/// 浮层材质的单一入口：界面只问 Material 要面板，不自己判断开关与无障碍降级。
enum Material {
    /// 开关打开、且系统未开启「减少透明度」或「增加对比度」时为 true。
    static var usesGlass: Bool {
        usesGlass(
            glassEnabled: AppSettings.shared.glassEnabled,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    static func usesGlass(glassEnabled: Bool, reduceTransparency: Bool, increaseContrast: Bool) -> Bool {
        glassEnabled && !reduceTransparency && !increaseContrast
    }

    /// 返回可直接加进父视图的浮层面板。
    /// 关闭路径直接返回 content 原视图（几何与像素与旧版完全一致）；
    /// 材质路径用 `NSVisualEffectView`（`.menu` + `.withinWindow` + `darkAqua`）包装 content，
    /// content 放在面板内，不再画自己的底色与描边。
    ///
    /// 为什么不用 `NSGlassEffectView`：实测 macOS 27.2.1 真屏合成下，常规玻璃在白底上保持高明度
    /// （即使 `tintColor` 深色 alpha 1.0，背景仍约 #d7d7d7，白色工具图标对比度约 1.4:1，远低于 4.5:1）。
    /// `.menu` 材质在同条件下背景约 #686967，工具图标与标签对比度实测均过 4.5:1。
    static func panel(
        content: NSView,
        cornerRadius: CGFloat,
        material: NSVisualEffectView.Material = .menu,
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
        appearanceName: NSAppearance.Name? = .darkAqua,
        drawsShadow: Bool = true,
        passesMouseThrough: Bool = false
    ) -> NSView {
        panel(
            content: content,
            cornerRadius: cornerRadius,
            usesMaterial: usesGlass,
            material: material,
            blendingMode: blendingMode,
            appearanceName: appearanceName,
            drawsShadow: drawsShadow,
            passesMouseThrough: passesMouseThrough
        )
    }

    static func panel(
        content: NSView,
        cornerRadius: CGFloat,
        usesMaterial: Bool,
        material: NSVisualEffectView.Material = .menu,
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
        appearanceName: NSAppearance.Name? = .darkAqua,
        drawsShadow: Bool = true,
        passesMouseThrough: Bool = false
    ) -> NSView {
        (content as? MaterialPanelContent)?.drawsPanelBackground = !usesMaterial
        guard usesMaterial else {
            content.translatesAutoresizingMaskIntoConstraints = true
            return content
        }

        let container = MaterialContainerView(cornerRadius: cornerRadius, drawsShadow: drawsShadow, passesMouseThrough: passesMouseThrough)
        let effect = NSVisualEffectView(frame: .zero)
        effect.material = material
        effect.blendingMode = blendingMode
        effect.state = .active
        if let appearanceName {
            effect.appearance = NSAppearance(named: appearanceName)
        }
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(effect)

        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            effect.topAnchor.constraint(equalTo: container.topAnchor),
            effect.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return container
    }
}

/// 材质外层容器：阴影画在不裁切的容器上，材质圆角裁切放在内层，避免阴影被 `masksToBounds` 切掉。
private final class MaterialContainerView: NSView {
    private let radius: CGFloat
    private let drawsShadow: Bool
    private let passesMouseThrough: Bool

    init(cornerRadius: CGFloat, drawsShadow: Bool, passesMouseThrough: Bool = false) {
        self.radius = cornerRadius
        self.drawsShadow = drawsShadow
        self.passesMouseThrough = passesMouseThrough
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        if drawsShadow, let layer {
            UITheme.applyPanelShadow(to: layer)
        } else {
            layer?.shadowOpacity = 0
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        passesMouseThrough ? nil : super.hitTest(point)
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
    }
}
