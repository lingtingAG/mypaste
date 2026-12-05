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
    case mosaic(CGRect)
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

    public static func clampedFontSize(_ size: CGFloat) -> CGFloat {
        min(maxFontSize, max(minFontSize, size))
    }

    public static func font(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: max(8, size), weight: .medium)
    }

    public static func textSize(_ string: String, fontSize: CGFloat, wrapWidth: CGFloat? = nil) -> CGSize {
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

public struct Annotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var kind: AnnotationKind
    public var color: RGBAColor
    public var lineWidth: CGFloat

    public init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: RGBAColor = .red,
        lineWidth: CGFloat = 4
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
    }

    public var bounds: CGRect {
        let pad = lineWidth + 4
        switch kind {
        case let .rectangle(rect), let .ellipse(rect):
            return rect.insetBy(dx: -pad, dy: -pad)
        case let .arrow(from, to):
            return CGRect(
                x: min(from.x, to.x),
                y: min(from.y, to.y),
                width: abs(to.x - from.x),
                height: abs(to.y - from.y)
            ).insetBy(dx: -pad, dy: -pad)
        case let .pen(points), let .marker(points):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in points.dropFirst() {
                minX = min(minX, point.x)
                maxX = max(maxX, point.x)
                minY = min(minY, point.y)
                maxY = max(maxY, point.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .insetBy(dx: -pad, dy: -pad)
        case let .text(origin, string, fontSize, wrapWidth):
            return TextMetrics.textRect(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth)
                .insetBy(dx: -2, dy: -2)
        case let .mosaic(rect), let .blur(rect):
            return rect.insetBy(dx: -pad, dy: -pad)
        case let .number(center, _):
            let radius = Annotation.numberRadius(lineWidth: lineWidth)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
    }

    /// 实际绘制范围（含描边 / 箭头翼 / 荧光笔线宽外扩），用于局部重绘脏区。
    /// `bounds` 只按 `lineWidth` 外扩，而荧光笔按 `max(8, lineWidth * 3.6)` 画、
    /// 箭头翼按 `headLength * 0.46` 展开：线宽大时两者都会超出 `bounds`，
    /// 脏区取小会在画布上残留旧笔画的边缘。
    public var drawnBounds: CGRect {
        switch kind {
        case .marker:
            let half = max(8, lineWidth * 3.6) / 2 + 2
            return bounds.insetBy(dx: -half, dy: -half)
        case let .arrow(from, to):
            let length = hypot(to.x - from.x, to.y - from.y)
            let headHalfWidth = min(max(11, lineWidth * 4.2), length) * 0.46 + 2
            return bounds.insetBy(dx: -headHalfWidth, dy: -headHalfWidth)
        default:
            return bounds
        }
    }

    public func hitTest(_ point: CGPoint, tolerance: CGFloat = 6) -> Bool {
        switch kind {
        case let .rectangle(rect), let .ellipse(rect), let .mosaic(rect), let .blur(rect):
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case let .arrow(from, to):
            return Geometry.distance(from: point, toSegment: from, to) <= max(6, lineWidth + tolerance)
        case let .pen(points):
            return Geometry.distance(from: point, toPolyline: points) <= max(6, lineWidth / 2 + tolerance)
        case let .marker(points):
            return Geometry.distance(from: point, toPolyline: points) <= max(8, lineWidth * 2 + tolerance)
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
    /// 马赛克、模糊等实心区域仍按整块命中。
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

    /// 不含线宽外扩的几何包围盒，用于选中后的移动 / 缩放。
    public var contentBounds: CGRect {
        switch kind {
        case let .rectangle(rect), let .ellipse(rect), let .mosaic(rect), let .blur(rect):
            return rect
        case let .arrow(from, to):
            return CGRect(
                x: min(from.x, to.x),
                y: min(from.y, to.y),
                width: max(abs(to.x - from.x), 1),
                height: max(abs(to.y - from.y), 1)
            )
        case let .pen(points), let .marker(points):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in points.dropFirst() {
                minX = min(minX, point.x)
                maxX = max(maxX, point.x)
                minY = min(minY, point.y)
                maxY = max(maxY, point.y)
            }
            return CGRect(x: minX, y: minY, width: max(maxX - minX, 1), height: max(maxY - minY, 1))
        case let .text(origin, string, fontSize, wrapWidth):
            return TextMetrics.textRect(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth)
        case let .number(center, _):
            let radius = Annotation.numberRadius(lineWidth: lineWidth)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
    }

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
        case let .mosaic(rect):
            copy.kind = .mosaic(Self.mapRect(rect, transform))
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
