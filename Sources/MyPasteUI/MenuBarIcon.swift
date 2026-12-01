import AppKit

/// 菜单栏图标：2×2 四块标记（上方两块为方块，下方两块带斜切的三角）。
/// 单色绘制且是**模板图**：菜单栏会自动把它渲染成当前前景色（浅色栏深色、深色/高亮栏浅色）。
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    static func image() -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // 模板图只看 alpha 遮罩，这里用黑色填充即可
            NSColor.black.setFill()
            draw(in: context)
            return true
        }
        // 模板图：形状按 alpha 遮罩渲染，颜色交给菜单栏决定
        image.isTemplate = true
        return image
    }

    static func draw(in context: CGContext) {
        context.saveGState()
        context.setAllowsAntialiasing(true)
        // 四块用当前填充色绘制：实际显示颜色由菜单栏前景色决定
        drawTiles(in: context)
        context.restoreGState()
    }

    private static func drawTiles(in context: CGContext) {
        let box = CGRect(x: 2.3, y: 2.3, width: 13.4, height: 13.4)
        let gap: CGFloat = 1.0
        let side = (box.width - gap) / 2
        let radius: CGFloat = 1.15

        // 上排：左蓝、右琥珀，都是方块，只把外侧角做圆角
        let topLeft = CGRect(x: box.minX, y: box.minY, width: side, height: side)
        let topRight = CGRect(x: box.minX + side + gap, y: box.minY, width: side, height: side)
        // 下排：左红、右绿，带斜切的三角，尖角做小圆角
        let bottomLeft = CGRect(x: box.minX, y: box.minY + side + gap, width: side, height: side)
        let bottomRight = CGRect(x: box.minX + side + gap, y: box.minY + side + gap, width: side, height: side)

        fill(topLeft, radius: radius, corner: .topLeft)
        fill(topRight, radius: radius, corner: .topRight)
        fillTriangle(bottomLeft, radius: radius, pointsLeft: true)
        fillTriangle(bottomRight, radius: radius, pointsLeft: false)
    }

    private enum Corner {
        case topLeft
        case topRight
    }

    /// 方块：只把外侧的那个角做圆角，内侧保持直角
    private static func fill(
        _ rect: CGRect,
        radius: CGFloat,
        corner: Corner
    ) {
        let path = NSBezierPath()
        switch corner {
        case .topLeft:
            path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.line(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.line(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            path.curve(
                to: CGPoint(x: rect.minX + radius, y: rect.minY),
                controlPoint1: CGPoint(x: rect.minX, y: rect.minY),
                controlPoint2: CGPoint(x: rect.minX, y: rect.minY)
            )
        case .topRight:
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
            path.curve(
                to: CGPoint(x: rect.maxX, y: rect.minY + radius),
                controlPoint1: CGPoint(x: rect.maxX, y: rect.minY),
                controlPoint2: CGPoint(x: rect.maxX, y: rect.minY)
            )
            path.line(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.line(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.close()
        path.fill()
    }

    /// 三角：上边完整，一边垂直、一边斜切；斜切末端（外侧尖角）做小圆角
    /// - Parameter pointsLeft: true = 尖角在左下（红色），false = 尖角在右下（绿色）
    private static func fillTriangle(
        _ rect: CGRect,
        radius: CGFloat,
        pointsLeft: Bool
    ) {
        let path = NSBezierPath()
        let diagonal = radius * 0.707
        if pointsLeft {
            // 尖角在左下：上边 → 斜边 → 圆角尖角 → 左边竖边
            let tip = CGPoint(x: rect.minX, y: rect.maxY)
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.line(to: CGPoint(x: tip.x + diagonal, y: tip.y - diagonal))
            path.curve(
                to: CGPoint(x: tip.x, y: tip.y - radius),
                controlPoint1: tip,
                controlPoint2: tip
            )
        } else {
            // 尖角在右下：上边 → 右边竖边 → 圆角尖角 → 斜边
            let tip = CGPoint(x: rect.maxX, y: rect.maxY)
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.line(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.line(to: CGPoint(x: tip.x, y: tip.y - radius))
            path.curve(
                to: CGPoint(x: tip.x - diagonal, y: tip.y - diagonal),
                controlPoint1: tip,
                controlPoint2: tip
            )
        }
        path.close()
        path.fill()
    }
}
