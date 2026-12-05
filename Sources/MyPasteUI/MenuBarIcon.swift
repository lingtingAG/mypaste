import AppKit

/// 菜单栏图标：2×2 四块标记（上方两块为方块，下方两块带斜切的三角）。
/// 单色绘制且是**模板图**：菜单栏会自动把它渲染成当前前景色（浅色栏深色、深色/高亮栏浅色）。
///
/// 应用图标（`DebugSnapshots.renderAppIcon`）直接复用这里的 `draw(in:)`，
/// 所以改形状只动这个文件，菜单栏与 Dock / Finder 图标会一起变。
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    /// 四块标记在 18pt 画布里的包围盒（应用图标按它换算缩放）
    static let markBox = CGRect(x: 2.1, y: 2.1, width: 13.8, height: 13.8)
    /// 块间间隙：18pt 下 1.4pt 才能稳定分出四块，更小会糊成一团
    private static let gap: CGFloat = 1.4
    /// 圆角：偏大的统一圆角让四块更柔和，与暖色主题的圆润语气一致
    private static let cornerRadius: CGFloat = 1.7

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
        _ = context
        let side = (markBox.width - gap) / 2

        // 上排：两块方块
        let topLeft = CGRect(x: markBox.minX, y: markBox.minY, width: side, height: side)
        let topRight = CGRect(x: markBox.minX + side + gap, y: markBox.minY, width: side, height: side)
        // 下排：两块带斜切的三角，直角在各自外侧上方
        let bottomLeft = CGRect(x: markBox.minX, y: markBox.minY + side + gap, width: side, height: side)
        let bottomRight = CGRect(x: markBox.minX + side + gap, y: markBox.minY + side + gap, width: side, height: side)

        fill(roundedPolygon([
            CGPoint(x: topLeft.minX, y: topLeft.minY),
            CGPoint(x: topLeft.maxX, y: topLeft.minY),
            CGPoint(x: topLeft.maxX, y: topLeft.maxY),
            CGPoint(x: topLeft.minX, y: topLeft.maxY),
        ]))
        fill(roundedPolygon([
            CGPoint(x: topRight.minX, y: topRight.minY),
            CGPoint(x: topRight.maxX, y: topRight.minY),
            CGPoint(x: topRight.maxX, y: topRight.maxY),
            CGPoint(x: topRight.minX, y: topRight.maxY),
        ]))
        // 左下：上边 → 斜边收到左下尖角 → 左边竖边
        fill(roundedPolygon([
            CGPoint(x: bottomLeft.minX, y: bottomLeft.minY),
            CGPoint(x: bottomLeft.maxX, y: bottomLeft.minY),
            CGPoint(x: bottomLeft.minX, y: bottomLeft.maxY),
        ]))
        // 右下：上边 → 右边竖边 → 斜边收到右下尖角
        fill(roundedPolygon([
            CGPoint(x: bottomRight.minX, y: bottomRight.minY),
            CGPoint(x: bottomRight.maxX, y: bottomRight.minY),
            CGPoint(x: bottomRight.maxX, y: bottomRight.maxY),
        ]))
    }

    private static func fill(_ path: NSBezierPath) {
        path.fill()
    }

    /// 把任意凸多边形的每个顶点都倒成小圆角。
    /// 四块标记统一走这里，方块与三角的圆角半径完全一致，18pt 下边缘更柔和。
    private static func roundedPolygon(_ points: [CGPoint], radius: CGFloat = cornerRadius) -> NSBezierPath {
        let path = NSBezierPath()
        guard points.count >= 3 else { return path }

        for index in points.indices {
            let current = points[index]
            let previous = points[(index + points.count - 1) % points.count]
            let next = points[(index + 1) % points.count]

            // 尖角处圆角半径按邻边长度收敛，避免短边被圆角吃掉
            let inLength = distance(from: current, to: previous)
            let outLength = distance(from: current, to: next)
            let effective = min(radius, inLength / 2, outLength / 2)

            let entry = point(from: current, toward: previous, distance: effective)
            let exit = point(from: current, toward: next, distance: effective)

            if index == 0 {
                path.move(to: entry)
            } else {
                path.line(to: entry)
            }
            path.curve(to: exit, controlPoint1: current, controlPoint2: current)
        }
        path.close()
        return path
    }

    private static func distance(from lhs: CGPoint, to rhs: CGPoint) -> CGFloat {
        hypot(lhs.x - rhs.x, lhs.y - rhs.y)
    }

    private static func point(from origin: CGPoint, toward target: CGPoint, distance: CGFloat) -> CGPoint {
        let length = self.distance(from: origin, to: target)
        guard length > 0 else { return origin }
        let ratio = distance / length
        return CGPoint(
            x: origin.x + (target.x - origin.x) * ratio,
            y: origin.y + (target.y - origin.y) * ratio
        )
    }
}
