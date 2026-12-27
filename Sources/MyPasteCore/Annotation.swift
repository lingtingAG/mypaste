import AppKit
import CoreGraphics
import Foundation

public enum Tool: String, CaseIterable, Sendable {
    case move
    case rectangle
    case ellipse
    case arrow
    case pen
    case marker
    case text
    case mosaic
    case blur
    case number
    case eraser

    public var title: String {
        switch self {
        case .move: return "移动选区"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .marker: return "荧光笔"
        case .text: return "文字"
        case .mosaic: return "马赛克"
        case .blur: return "高斯模糊"
        case .number: return "序号"
        case .eraser: return "橡皮擦"
        }
    }
}

public enum AnnotationKind: Equatable, Sendable {
    case rectangle(CGRect)
    case ellipse(CGRect)
    case arrow(from: CGPoint, to: CGPoint)
    case pen(points: [CGPoint])
    case marker(points: [CGPoint])
    case text(origin: CGPoint, string: String, fontSize: CGFloat, wrapWidth: CGFloat?)
    case mosaic(points: [CGPoint])
    case blur(CGRect)
    case number(center: CGPoint, value: Int)

    public var tool: Tool {
        switch self {
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .arrow: return .arrow
        case .pen: return .pen
        case .marker: return .marker
        case .text: return .text
        case .mosaic: return .mosaic
        case .blur: return .blur
        case .number: return .number
        }
    }
}

public enum TextMetrics {
    public static let padding = CGSize(width: 6, height: 4)
    public static let minFontSize: CGFloat = 10
    public static let maxFontSize: CGFloat = 120

    /// 排版结果缓存。
    /// 文本标注的 bounds / contentBounds / hitTest / clamped 每帧都会被重算，
    /// 每次都重新走一遍 CTTypesetter（实测四行折行文本约 0.21 ms/次，10 条文本标注就是每帧数毫秒）。
    /// 排版只依赖 (string, fontSize, wrapWidth)，是纯函数，缓存后同一帧内多次访问只排一次版。
    private static let layoutCache = TextLayoutCache()

    public static func clampedFontSize(_ size: CGFloat) -> CGFloat {
        min(maxFontSize, max(minFontSize, size))
    }

    public static func font(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: max(8, size), weight: .medium)
    }

    public static func textSize(_ string: String, fontSize: CGFloat, wrapWidth: CGFloat? = nil) -> CGSize {
        layoutCache.size(
            TextLayoutCache.Key(string: string, fontSize: fontSize, wrapWidth: wrapWidth)
        ) {
            textSizeUncached(string, fontSize: fontSize, wrapWidth: wrapWidth)
        }
    }

    /// 不走缓存的排版尺寸；缓存与测试共用同一份实现。
    static func textSizeUncached(_ string: String, fontSize: CGFloat, wrapWidth: CGFloat? = nil) -> CGSize {
        guard !string.isEmpty else { return CGSize(width: 1, height: fontSize) }
        let lines = wrappedLines(string, fontSize: fontSize, wrapWidth: wrapWidth)
        return textSize(lines: lines, fontSize: fontSize, wrapWidth: wrapWidth)
    }

    /// 已排好版的行 → 尺寸。与 `textSize(_:fontSize:wrapWidth:)` 同口径，
    /// 让调用方只排版一次（绘制每帧都走，避免重复 typesetting）。
    public static func textSize(lines: [String], fontSize: CGFloat, wrapWidth: CGFloat?) -> CGSize {
        let font = font(size: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let step = lineHeight(for: font, fontSize: fontSize)
        if wrapWidth == nil, lines.count == 1, let line = lines.first {
            let measured = (line as NSString).size(withAttributes: attributes)
            return CGSize(width: ceil(measured.width), height: ceil(max(measured.height, fontSize)))
        }
        var width: CGFloat = 1
        for line in lines {
            let measured = (line as NSString).size(withAttributes: attributes)
            width = max(width, ceil(measured.width))
        }
        if let wrapWidth, wrapWidth > 0 {
            width = min(width, ceil(wrapWidth))
        }
        return CGSize(width: width, height: ceil(step * CGFloat(max(1, lines.count))))
    }

    /// 仅在确实需要折行时返回 wrap 宽度：存在显式换行，或未折行宽度超过 layoutWidth。
    public static func wrapWidthIfNeeded(_ string: String, fontSize: CGFloat, layoutWidth: CGFloat) -> CGFloat? {
        guard layoutWidth > 1, !string.isEmpty else { return nil }
        if paragraphs(in: string).count > 1 {
            return layoutWidth
        }
        let unwrapped = textSize(string, fontSize: fontSize).width
        if unwrapped > layoutWidth + 0.5 {
            return layoutWidth
        }
        return nil
    }

    /// 按显式换行分段；CRLF / CR 视为一个换行，避免多出空行。
    public static func paragraphs(in string: String) -> [String] {
        let normalized = string
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n")
    }

    /// 与编辑器、命中、导出共用的折行结果：先按显式换行分段，再按 wrapWidth 做字词折行。
    public static func wrappedLines(_ string: String, fontSize: CGFloat, wrapWidth: CGFloat?) -> [String] {
        layoutCache.lines(
            TextLayoutCache.Key(string: string, fontSize: fontSize, wrapWidth: wrapWidth)
        ) {
            layoutLines(string, fontSize: fontSize, wrapWidth: wrapWidth)
        }
    }

    /// 不走缓存的折行实现；缓存与测试共用同一份实现。
    static func layoutLines(_ string: String, fontSize: CGFloat, wrapWidth: CGFloat?) -> [String] {
        let paragraphs = paragraphs(in: string)
        guard let wrapWidth, wrapWidth > 1 else { return paragraphs }
        let font = font(size: fontSize)
        var lines: [String] = []
        for paragraph in paragraphs {
            if paragraph.isEmpty {
                lines.append("")
                continue
            }
            let attributed = NSAttributedString(string: paragraph, attributes: [.font: font])
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            var start = 0
            let length = (paragraph as NSString).length
            while start < length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(wrapWidth)))
                let range = NSRange(location: start, length: min(count, length - start))
                lines.append((paragraph as NSString).substring(with: range))
                start += range.length
            }
        }
        return lines
    }

    public static func lineHeight(for font: NSFont, fontSize: CGFloat) -> CGFloat {
        max(fontSize, ceil(font.ascender - font.descender + max(0, font.leading)))
    }

    public static func textRect(origin: CGPoint, string: String, fontSize: CGFloat, wrapWidth: CGFloat? = nil) -> CGRect {
        let size = textSize(string, fontSize: fontSize, wrapWidth: wrapWidth)
        return CGRect(
            x: origin.x,
            y: origin.y,
            width: size.width + padding.width * 2,
            height: size.height + padding.height * 2
        )
    }
}

/// 文本排版结果的进程内缓存。
/// 渲染在主线程、导出在后台队列，两边都会读，所以加锁；值本身不可变。
private final class TextLayoutCache: @unchecked Sendable {
    struct Key: Hashable {
        let string: String
        let fontSize: CGFloat
        let wrapWidth: CGFloat?
    }

    private let lock = NSLock()
    private var linesStore: [Key: [String]] = [:]
    private var sizeStore: [Key: CGSize] = [:]
    /// 超过上限整体清空：标注数量有界，整清比维护 LRU 便宜，也避免无限增长。
    private let limit = 512

    func lines(_ key: Key, _ compute: () -> [String]) -> [String] {
        lock.lock()
        if let cached = linesStore[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let value = compute()
        lock.lock()
        if linesStore.count >= limit { linesStore.removeAll(keepingCapacity: true) }
        linesStore[key] = value
        lock.unlock()
        return value
    }

    func size(_ key: Key, _ compute: () -> CGSize) -> CGSize {
        lock.lock()
        if let cached = sizeStore[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let value = compute()
        lock.lock()
        if sizeStore.count >= limit { sizeStore.removeAll(keepingCapacity: true) }
        sizeStore[key] = value
        lock.unlock()
        return value
    }
}

public struct Annotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var kind: AnnotationKind
    public var color: RGBAColor
    public var lineWidth: CGFloat
    /// 仅对 `.mosaic` 有意义：像素马赛克采样底图，彩色涂鸦用 `color` 实心涂抹。
    public var mosaicMode: MosaicMode

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: RGBAColor = .red,
        lineWidth: CGFloat = 4,
        /// 默认与 AppSettings 一致为彩色涂鸦；非马赛克标注忽略此字段
        mosaicMode: MosaicMode = .doodle
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
        self.mosaicMode = mosaicMode
    }

    /// 三种包围盒只在 `geometry` 里算一次：
    /// `content` 是几何本体（缩放手柄与钳位用），`hit` 是命中与缓存用，
    /// `painted` 是实际绘制范围（脏区用，必须覆盖 `hit`）。
    /// 三者曾经各写一遍 switch，改一处忘另一处就会在画布上留下残影或让标注点不中。
    public var geometry: AnnotationGeometry {
        Annotation.geometry(for: kind, lineWidth: lineWidth)
    }

    /// 命中与缓存用包围盒（含线宽外扩）。
    public var bounds: CGRect { geometry.hit }

    /// 实际绘制范围（含描边 / 箭头翼 / 荧光笔线宽外扩），用于局部重绘脏区。
    /// 脏区取小会在画布上残留旧笔画的边缘，所以 `painted` 必须覆盖 `hit`。
    public var drawnBounds: CGRect { geometry.painted }

    public func hitTest(_ point: CGPoint, tolerance: CGFloat = 6) -> Bool {
        switch kind {
        case let .rectangle(rect), let .ellipse(rect), let .blur(rect):
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case let .arrow(from, to):
            return Geometry.distance(from: point, toSegment: from, to) <= max(6, lineWidth + tolerance)
        case let .pen(points):
            return Geometry.distance(from: point, toPolyline: points) <= max(6, lineWidth / 2 + tolerance)
        case let .marker(points):
            return Geometry.distance(from: point, toPolyline: points) <= max(8, lineWidth * 2 + tolerance)
        case let .mosaic(points):
            let width = Self.mosaicBrushWidth(lineWidth: lineWidth) + 2 * tolerance
            return Self.mosaicPath(points, width: width)?.contains(point) ?? false
        case let .text(origin, string, fontSize, wrapWidth):
            return TextMetrics.textRect(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth)
                .insetBy(dx: -tolerance, dy: -tolerance)
                .contains(point)
        case let .number(center, _):
            let radius = Annotation.numberRadius(lineWidth: lineWidth)
            return hypot(point.x - center.x, point.y - center.y) <= radius + tolerance
        }
    }

    /// 选中用命中：矩形 / 椭圆只画边框，所以只有描边处才算命中。
    /// 马赛克按涂抹路径命中，模糊按整块命中。
    /// 否则后画的透明框会抢走内部标注的点击（框内的箭头反而永远选不中）。
    public func hitTestForSelection(_ point: CGPoint, tolerance: CGFloat = 6) -> Bool {
        switch kind {
        case let .rectangle(rect):
            return Geometry.distanceToRectOutline(point, rect: rect) <= tolerance + lineWidth / 2
        case let .ellipse(rect):
            return Geometry.distanceToEllipseOutline(point, rect: rect) <= tolerance + lineWidth / 2
        default:
            return hitTest(point, tolerance: tolerance)
        }
    }

    public static func numberRadius(lineWidth: CGFloat) -> CGFloat {
        max(11, 7 + lineWidth * 2.1)
    }

    /// 马赛克 4 档笔刷对应的 `lineWidth` 存储值（细 / 中 / 粗 / 特粗）。
    public static let mosaicLineWidthPresets: [CGFloat] = [5, 8, 12, 16]

    /// 实际笔刷直径（pt）：四档预设精确映射为 20 / 32 / 48 / 64 pt；
    /// 渲染、命中、几何外扩与工具栏数值标签共用这一个口径。
    public static func mosaicBrushWidth(lineWidth: CGFloat) -> CGFloat {
        max(20, lineWidth * 4)
    }

    /// 渲染与命中共用平滑后的笔迹；转弯处的控制点不一定落在笔迹上。
    static func mosaicPath(_ points: [CGPoint], width: CGFloat, cache: StrokePathCache? = nil) -> CGPath? {
        guard let first = points.first else { return nil }
        if points.count == 1 {
            return CGPath(
                ellipseIn: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width),
                transform: nil
            )
        }
        let stroke = cache?.smoothPath(for: points) ?? smoothStrokePath(points)
        return stroke?.copy(
            strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10
        )
    }

    static func smoothStrokePath(_ points: [CGPoint]) -> CGPath? {
        guard let first = points.first else { return nil }
        let path = CGMutablePath()
        path.move(to: first)
        appendSmoothStroke(points, to: path, from: 1)
        return path
    }

    /// 把平滑曲线从 `from` 追加到已有路径。`from == 1` 时写出整条笔迹。
    static func appendSmoothStroke(_ points: [CGPoint], to path: CGMutablePath, from: Int) {
        if points.count == 2 {
            if from <= 1 { path.addLine(to: points[1]) }
            return
        }
        guard points.count > 2 else { return }
        appendSmoothStrokePrefix(points, to: path, from: from, upTo: points.count - 1)
        if from <= points.count - 2 {
            path.addQuadCurve(to: points[points.count - 1], control: points[points.count - 2])
        }
    }

    /// 不含线宽外扩的几何包围盒，用于选中后的移动 / 缩放。
    public var contentBounds: CGRect { geometry.content }

    public var supportsResize: Bool {
        switch kind {
        case .number: return false
        default: return true
        }
    }

    public var isText: Bool {
        if case .text = kind { return true }
        return false
    }

    public func translated(by delta: CGPoint) -> Annotation {
        mapped { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
    }

    public func mapped(from oldBounds: CGRect, to newBounds: CGRect) -> Annotation {
        let sx = newBounds.width / max(oldBounds.width, 0.001)
        let sy = newBounds.height / max(oldBounds.height, 0.001)
        let originalTextOrigin: CGPoint? = {
            if case let .text(origin, _, _, _) = kind { return origin }
            return nil
        }()
        var result = mapped { point in
            CGPoint(
                x: newBounds.minX + (point.x - oldBounds.minX) * sx,
                y: newBounds.minY + (point.y - oldBounds.minY) * sy
            )
        }
        if let originalTextOrigin, case let .text(_, string, fontSize, wrapWidth) = result.kind {
            // 文字：字号随纵向比例缩放；折行宽度只随横向比例变化。
            // 纵向放大不重新判断折行，否则单词会被撕成多行（字号变大但盒宽没变）。
            let scaled = TextMetrics.clampedFontSize(fontSize * sy)
            let candidate: CGFloat?
            if let wrapWidth {
                candidate = max(8, wrapWidth * sx)
            } else if sx < 1 {
                // 收窄到装不下才折行；拉宽不改变单行文字的几何
                candidate = max(8, newBounds.width - TextMetrics.padding.width * 2)
            } else {
                candidate = nil
            }
            let stored = candidate.flatMap {
                TextMetrics.wrapWidthIfNeeded(string, fontSize: scaled, layoutWidth: $0)
            }
            // 原点只按盒子位移平移，不随比例缩放：
            // 左侧手柄要带着文字一起走，右侧手柄则保持原位。
            let moved = CGPoint(
                x: originalTextOrigin.x + (newBounds.minX - oldBounds.minX),
                y: originalTextOrigin.y + (newBounds.minY - oldBounds.minY)
            )
            result.kind = .text(origin: moved, string: string, fontSize: scaled, wrapWidth: stored)
        }
        return result
    }

    /// 限制在选区内。比选区宽 / 高时锚定最小边：
    /// 否则右边界规则会把标注反向推出选区（文字整段落到选区外，导出时被裁掉）。
    public func clamped(to selectionSize: CGSize) -> Annotation {
        let box = contentBounds
        var delta = CGPoint.zero
        if box.width > selectionSize.width {
            delta.x = -box.minX
        } else {
            if box.minX < 0 { delta.x = -box.minX }
            if box.maxX + delta.x > selectionSize.width { delta.x = selectionSize.width - box.maxX }
        }
        if box.height > selectionSize.height {
            delta.y = -box.minY
        } else {
            if box.minY < 0 { delta.y = -box.minY }
            if box.maxY + delta.y > selectionSize.height { delta.y = selectionSize.height - box.maxY }
        }
        if delta == .zero { return self }
        return translated(by: delta)
    }

    private func mapped(_ transform: (CGPoint) -> CGPoint) -> Annotation {
        var copy = self
        switch kind {
        case let .rectangle(rect):
            copy.kind = .rectangle(Self.mapRect(rect, transform))
        case let .ellipse(rect):
            copy.kind = .ellipse(Self.mapRect(rect, transform))
        case let .mosaic(points):
            copy.kind = .mosaic(points: points.map(transform))
        case let .blur(rect):
            copy.kind = .blur(Self.mapRect(rect, transform))
        case let .arrow(from, to):
            copy.kind = .arrow(from: transform(from), to: transform(to))
        case let .pen(points):
            copy.kind = .pen(points: points.map(transform))
        case let .marker(points):
            copy.kind = .marker(points: points.map(transform))
        case let .text(origin, string, fontSize, wrapWidth):
            copy.kind = .text(origin: transform(origin), string: string, fontSize: fontSize, wrapWidth: wrapWidth)
        case let .number(center, value):
            copy.kind = .number(center: transform(center), value: value)
        }
        return copy
    }

    private static func mapRect(_ rect: CGRect, _ transform: (CGPoint) -> CGPoint) -> CGRect {
        Geometry.normalizedRect(from: transform(rect.origin), to: transform(CGPoint(x: rect.maxX, y: rect.maxY)))
    }
}

/// 只供单次拖笔的追加式预览使用；新笔画开始或替换点列时必须 reset。
/// 不持有画布的点数组，否则每次 append 都会触发整条笔迹的写时复制。
public final class StrokePathCache {
    private var prefix: CGMutablePath?
    private var stableCount = 0
    private var boundary: CGPoint?

    public init() {}

    public func reset() {
        prefix = nil
        stableCount = 0
        boundary = nil
    }

    func smoothPath(for points: [CGPoint]) -> CGPath? {
        guard let first = points.first else { return nil }
        if points.count < 6 {
            reset()
            return Annotation.smoothStrokePath(points)
        }
        let nextStable = points.count - 3
        // 最后一段的终点是 points[stableCount - 1] 与 points[stableCount] 的中点。
        if prefix == nil || nextStable < stableCount || points[stableCount] != boundary {
            let built = CGMutablePath()
            built.move(to: first)
            prefix = built
            stableCount = 1
        }
        guard let prefix else { return nil }
        Annotation.appendSmoothStrokePrefix(points, to: prefix, from: stableCount, upTo: nextStable)
        stableCount = nextStable
        boundary = points[stableCount]
        guard let path = prefix.mutableCopy() else { return nil }
        Annotation.appendSmoothStroke(points, to: path, from: stableCount)
        return path
    }
}

extension Annotation {
    /// 只追加稳定前缀曲线，停在 `upTo` 之前，不写最终落到末点的那一段。
    static func appendSmoothStrokePrefix(_ points: [CGPoint], to path: CGMutablePath, from: Int, upTo: Int) {
        guard points.count > 2, upTo > 1 else { return }
        let start = max(1, from)
        let end = min(upTo, points.count - 1)
        guard start < end else { return }
        for index in start..<end {
            let mid = CGPoint(
                x: (points[index].x + points[index + 1].x) / 2,
                y: (points[index].y + points[index + 1].y) / 2
            )
            path.addQuadCurve(to: mid, control: points[index])
        }
    }
}

/// 一个标注的三种包围盒。
/// `painted ⊇ hit ⊇ content` 是硬约束：脏区取小会留残影，命中取小会点不中。
public struct AnnotationGeometry: Equatable, Sendable {
    /// 几何本体：缩放手柄、钳位与映射用，不含任何外扩。
    public let content: CGRect
    /// 命中与缓存用（含线宽外扩）。
    public let hit: CGRect
    /// 实际绘制范围（脏区用）。必须覆盖 `hit`。
    public let painted: CGRect
}

extension Annotation {
    /// 三种包围盒的唯一计算入口。
    /// 新增标注类型或改外扩规则时只能改这里，`bounds` / `drawnBounds` / `contentBounds`
    /// 只是它的三个视图，不会再各算各的。
    public static func geometry(for kind: AnnotationKind, lineWidth: CGFloat) -> AnnotationGeometry {
        let pad = lineWidth + 4
        switch kind {
        case let .rectangle(rect), let .ellipse(rect), let .blur(rect):
            let hit = rect.insetBy(dx: -pad, dy: -pad)
            return AnnotationGeometry(content: rect, hit: hit, painted: hit)

        case let .arrow(from, to):
            let dx = abs(to.x - from.x)
            let dy = abs(to.y - from.y)
            let origin = CGPoint(x: min(from.x, to.x), y: min(from.y, to.y))
            // 命中盒沿用未加 max(1) 的原始宽高，内容盒补到至少 1pt：两者历史上就是这个口径。
            let hit = CGRect(origin: origin, size: CGSize(width: dx, height: dy))
                .insetBy(dx: -pad, dy: -pad)
            let content = CGRect(origin: origin, size: CGSize(width: max(dx, 1), height: max(dy, 1)))
            // 箭头翼按 headLength 展开，线宽大时会超出 hit：脏区必须按翼展外扩。
            let headHalfWidth = min(max(11, lineWidth * 4.2), hypot(dx, dy)) * 0.46 + 2
            return AnnotationGeometry(
                content: content,
                hit: hit,
                painted: hit.insetBy(dx: -headHalfWidth, dy: -headHalfWidth)
            )

        case let .pen(points), let .marker(points), let .mosaic(points):
            var content = CGRect.zero
            var hit = CGRect.zero
            if let first = points.first {
                var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
                for point in points.dropFirst() {
                    minX = min(minX, point.x)
                    maxX = max(maxX, point.x)
                    minY = min(minY, point.y)
                    maxY = max(maxY, point.y)
                }
                content = CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
                hit = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    .insetBy(dx: -pad, dy: -pad)
            }
            switch kind {
            case .marker:
                // 荧光笔按 max(8, lineWidth * 3.6) 画，比 hit 的外扩宽得多。
                let half = max(8, lineWidth * 3.6) / 2 + 2
                return AnnotationGeometry(
                    content: content,
                    hit: hit,
                    painted: hit.insetBy(dx: -half, dy: -half)
                )
            case .mosaic:
                let half = Annotation.mosaicBrushWidth(lineWidth: lineWidth) / 2 + 2
                let expanded = hit.insetBy(dx: -half, dy: -half)
                return AnnotationGeometry(
                    content: content,
                    hit: expanded,
                    painted: expanded
                )
            default:
                return AnnotationGeometry(content: content, hit: hit, painted: hit)
            }

        case let .text(origin, string, fontSize, wrapWidth):
            let rect = TextMetrics.textRect(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth)
            let hit = rect.insetBy(dx: -2, dy: -2)
            return AnnotationGeometry(content: rect, hit: hit, painted: hit)

        case let .number(center, _):
            let radius = Annotation.numberRadius(lineWidth: lineWidth)
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            return AnnotationGeometry(content: rect, hit: rect, painted: rect)
        }
    }
}
