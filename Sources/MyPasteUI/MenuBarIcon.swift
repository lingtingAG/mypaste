import AppKit
import MyPasteCore

/// 菜单栏图标：三套可切换主题（取景框 / 十字准星 / 叠层卡片）。
/// 单色绘制且是**模板图**：菜单栏会自动把它渲染成当前前景色（浅色栏深色、深色/高亮栏浅色）。
///
/// 应用图标与菜单栏标记共用 `draw(in:theme:)`，运行时切主题会同步更新 `NSApp.applicationIconImage`；
/// 打包进 `AppIcon.icns` 的静态图标使用默认主题 `.viewfinder`。
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    /// 18pt 画布内的标记外沿盒，三套主题都在这个盒内展开，应用图标换算时大小一致。
    static let markBox = CGRect(x: 2.6, y: 2.6, width: 12.8, height: 12.8)

    static func image(theme: InterfaceTheme = AppSettings.shared.interfaceTheme) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // 模板图只看 alpha 遮罩，这里用黑色填充即可（.set 同时设置填充与描边色）
            NSColor.black.set()
            draw(in: context, theme: theme)
            return true
        }
        image.isTemplate = true
        return image
    }

    static func draw(in context: CGContext, theme: InterfaceTheme = AppSettings.shared.interfaceTheme) {
        context.saveGState()
        context.setAllowsAntialiasing(true)
        switch theme {
        case .viewfinder:
            drawViewfinder()
        case .crosshair:
            drawCrosshair()
        case .stack:
            drawStack()
        }
        context.restoreGState()
    }

    // MARK: - 三套标记几何（18×18 网格）

    private static func drawViewfinder() {
        // 四角取景括号 + 中心实心方框：一眼对应「截图取景」
        let stroke = lineWidthStyle(1.55)
        let b = markBox
        let arm: CGFloat = 3.0
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: b.minX, y: b.minY + arm), CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.minX + arm, y: b.minY)),
            (CGPoint(x: b.maxX - arm, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.minY + arm)),
            (CGPoint(x: b.maxX, y: b.maxY - arm), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.maxX - arm, y: b.maxY)),
            (CGPoint(x: b.minX + arm, y: b.maxY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY - arm)),
        ]
        for (p1, corner, p2) in corners {
            stroke.lineCapStyle = .round
            stroke.lineJoinStyle = .round
            stroke.move(to: p1)
            stroke.line(to: corner)
            stroke.line(to: p2)
            stroke.stroke()
        }
        NSBezierPath(roundedRect: NSRect(x: 6.2, y: 6.2, width: 5.6, height: 5.6), xRadius: 1.3, yRadius: 1.3).fill()
    }

    private static func drawCrosshair() {
        // 断角方框 + 十字准星：纯线条、最轻盈的原生感
        let path = lineWidthStyle(1.5)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let b = markBox
        let arm: CGFloat = 3.4
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: b.minX + arm, y: b.minY), CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.minX, y: b.minY + arm)),
            (CGPoint(x: b.maxX - arm, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.minY + arm)),
            (CGPoint(x: b.maxX, y: b.maxY - arm), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.maxX - arm, y: b.maxY)),
            (CGPoint(x: b.minX + arm, y: b.maxY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY - arm)),
        ]
        for (p1, corner, p2) in corners {
            path.move(to: p1)
            path.line(to: corner)
            path.line(to: p2)
        }
        path.move(to: CGPoint(x: 5.5, y: 9))
        path.line(to: CGPoint(x: 12.5, y: 9))
        path.move(to: CGPoint(x: 9, y: 5.5))
        path.line(to: CGPoint(x: 9, y: 12.5))
        path.stroke()
    }

    private static func drawStack() {
        // 后卡描边 + 前卡实心错位叠放：贴图叠层意象
        let back = NSBezierPath(roundedRect: NSRect(x: 2.8, y: 2.8, width: 9.4, height: 9.4), xRadius: 2, yRadius: 2)
        back.lineWidth = 1.5
        back.stroke()
        NSBezierPath(roundedRect: NSRect(x: 5.8, y: 5.8, width: 9.4, height: 9.4), xRadius: 2.2, yRadius: 2.2).fill()
    }

    private static func lineWidthStyle(_ width: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = width
        return path
    }

    // MARK: - 应用图标（与菜单栏同一标记几何）

    static func appIconImage(theme: InterfaceTheme = AppSettings.shared.interfaceTheme) -> NSImage? {
        guard let image = OffscreenRenderer.render(size: CGSize(width: 1024, height: 1024), scale: 1, draw: { context in
            drawAppIconBody(in: context, canvas: 1024, theme: theme)
        }) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: 512, height: 512))
    }

    static func drawAppIconBody(in context: CGContext, canvas: CGFloat, theme: InterfaceTheme) {
        // macOS 图标网格：1024 画布里 824 的圆角方块，四周留白由系统统一处理
        let inset = canvas * 0.0977
        let body = NSRect(x: inset, y: inset, width: canvas - inset * 2, height: canvas - inset * 2)
        let radius = body.width * 0.225

        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: canvas * 0.012),
            blur: canvas * 0.028,
            color: NSColor.black.withAlphaComponent(0.32).cgColor
        )
        NSColor.black.setFill()
        NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius).fill()
        context.restoreGState()

        let bodyPath = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        bodyPath.addClip()
        // 深青 → 墨色渐变：与应用内主题强调色（#0B6E69）同源
        NSGradient(colors: [
            NSColor(srgbRed: 0.086, green: 0.318, blue: 0.349, alpha: 1),
            NSColor(srgbRed: 0.055, green: 0.243, blue: 0.278, alpha: 1),
            NSColor(srgbRed: 0.031, green: 0.145, blue: 0.180, alpha: 1),
        ])?.draw(
            from: CGPoint(x: body.minX, y: body.minY),
            to: CGPoint(x: body.maxX, y: body.maxY),
            options: []
        )
        NSGradient(colors: [
            NSColor.white.withAlphaComponent(0.2),
            NSColor.white.withAlphaComponent(0),
        ])?.draw(
            from: CGPoint(x: body.midX, y: body.minY),
            to: CGPoint(x: body.midX, y: body.minY + body.height * 0.62),
            options: []
        )
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.24).setStroke()
        let border = NSBezierPath(
            roundedRect: body.insetBy(dx: 1, dy: 1),
            xRadius: radius - 1,
            yRadius: radius - 1
        )
        border.lineWidth = 2
        border.stroke()

        // 标记整体占图标方块约 59% 见方，三套主题视觉分量接近
        let markSide = body.width * 0.69
        context.saveGState()
        context.translateBy(x: body.midX - markSide / 2, y: body.midY - markSide / 2)
        context.scaleBy(x: markSide / MenuBarIcon.size.width, y: markSide / MenuBarIcon.size.height)
        NSColor(srgbRed: 0.953, green: 0.973, blue: 0.988, alpha: 1).set()
        MenuBarIcon.draw(in: context, theme: theme)
        context.restoreGState()
    }
}
