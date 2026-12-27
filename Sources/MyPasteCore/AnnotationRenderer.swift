import AppKit
import CoreGraphics
import CoreImage
import CoreText

public struct RenderSource {
    public let image: CGImage
    public let originInImage: CGPoint
    public let pixelsPerPoint: CGFloat
    let selectionPixelSize: CGSize

    public init(
        image: CGImage,
        originInImage: CGPoint = .zero,
        pixelsPerPoint: CGFloat = 2,
        selectionPixelSize: CGSize? = nil
    ) {
        self.image = image
        self.originInImage = originInImage
        self.pixelsPerPoint = max(0.01, pixelsPerPoint)
        self.selectionPixelSize = selectionPixelSize ?? CGSize(width: image.width, height: image.height)
    }
}

/// 马赛克/模糊效果图缓存：拖动预览时同一 rect 每帧重算代价高，按图像 + 区域 + 线宽缓存。
/// 会话级实例（由画布持有，生命周期与源图一致），避免全局静态缓存的跨会话地址复用串用
/// 与跨线程共享问题。限定单渲染线程使用，非线程安全。
public final class AnnotationEffectCache {
    public struct Key: Hashable {
        let imageID: ObjectIdentifier
        let originX: CGFloat
        let originY: CGFloat
        let scale: CGFloat
        let isBlur: Bool
        let rect: CGRect
        let lineWidth: CGFloat
        /// 是否为拖动期的近似结果。
        ///
        /// 拖动期用纯 CoreGraphics 降采样近似模糊，正式路径用 CoreImage 高斯模糊，
        /// 两者像素不同 —— 所以键**必须**区分它们：否则拖动时缓存的近似结果会被
        /// 结束后的正式路径命中，最终预览就变成了近似值，与导出不一致。
        let isPreview: Bool

        public init(
            image: CGImage,
            origin: CGPoint,
            scale: CGFloat,
            isBlur: Bool,
            rect: CGRect,
            lineWidth: CGFloat,
            isPreview: Bool = false,
            selectionPixelSize: CGSize = .zero
        ) {
            self.imageID = ObjectIdentifier(image)
            self.originX = origin.x
            self.originY = origin.y
            self.scale = scale
            self.isBlur = isBlur
            self.rect = rect
            self.lineWidth = lineWidth
            self.isPreview = isPreview
            self.selectionPixelWidth = selectionPixelSize.width
            self.selectionPixelHeight = selectionPixelSize.height
        }

        let selectionPixelWidth: CGFloat
        let selectionPixelHeight: CGFloat
    }

    public struct Effect {
        public let image: CGImage
        public let localRect: CGRect

        public init(image: CGImage, localRect: CGRect) {
            self.image = image
            self.localRect = localRect
        }
    }

    private var storage: [Key: Effect] = [:]
    private var order: [Key] = []
    private let limit: Int

    public init(limit: Int = 12) {
        self.limit = max(1, limit)
    }

    public func effect(for key: Key, make: () -> Effect?) -> Effect? {
        if let hit = storage[key] {
            if let index = order.firstIndex(of: key), index != order.count - 1 {
                order.remove(at: index)
                order.append(key)
            }
            return hit
        }
        guard let effect = make() else { return nil }
        if order.count >= limit, let oldest = order.first {
            storage.removeValue(forKey: oldest)
            order.removeFirst()
        }
        storage[key] = effect
        order.append(key)
        return effect
    }
}

public enum AnnotationRenderer {
    /// 预览与导出各持一份 `CIContext`。
    ///
    /// `CIContext` 内部有跨线程同步与缓存，共用一份会让后台导出（composeQueue）
    /// 阻塞主线程预览。两者本来就在不同线程跑，各持一份即可去掉全局锁。
    public static let previewCIContext = CIContext()
    public static let exportCIContext = CIContext()

    private static let blurContextProbeLock = NSLock()
    private static var blurContextProbe: CIContext?

    /// 测试探针：最近一次真正执行高斯模糊的 `CIContext`。
    /// 拖动期走降采样时不会写入；导出必须是 `exportCIContext`。
    static var testingLastBlurCIContext: CIContext? {
        blurContextProbeLock.lock()
        defer { blurContextProbeLock.unlock() }
        return blurContextProbe
    }

    static func testingResetBlurCIContextProbe() {
        blurContextProbeLock.lock()
        blurContextProbe = nil
        blurContextProbeLock.unlock()
    }

    private static func noteBlurCIContext(_ context: CIContext) {
        blurContextProbeLock.lock()
        blurContextProbe = context
        blurContextProbeLock.unlock()
    }

    /// 渲染质量：正式路径与拖动期预览路径。
    ///
    /// 正式路径用 CoreImage 高斯模糊，输出即最终导出的像素。
    /// 拖动期预览用纯 CoreGraphics 的降采样近似，省掉 CI 的 GPU 回读
    /// （实测单帧成本 99% 在 `createCGImage` 的回读上，滤波本身只占 0.024ms）。
    public enum Quality {
        /// 正式质量：CoreImage 高斯模糊，结果与导出逐像素一致
        case final
        /// 拖动期预览：降采样近似模糊，便宜但与最终结果不完全相同
        case preview
    }

    /// Draws annotations into a context whose current coordinate system is top-left
    /// origin, y-down, and measured in points. The caller is responsible for the
    /// selection clip and for positioning origin at (0, 0).
    /// - Parameter effectCache: 会话级效果缓存；导出等一次性渲染传 nil（不缓存）
    public static func draw(
        annotations: [Annotation],
        in context: CGContext,
        selectionSize: CGSize,
        source: RenderSource?,
        effectCache: AnnotationEffectCache? = nil,
        ciContext: CIContext = previewCIContext,
        quality: Quality = .final
    ) {
        guard !annotations.isEmpty else { return }
        context.saveGState()
        context.clip(to: CGRect(origin: .zero, size: selectionSize))
        for annotation in annotations {
            draw(
                annotation: annotation,
                in: context,
                source: source,
                effectCache: effectCache,
                ciContext: ciContext,
                quality: quality
            )
        }
        context.restoreGState()
    }

    public static func draw(
        annotation: Annotation,
        in context: CGContext,
        source: RenderSource?,
        effectCache: AnnotationEffectCache? = nil,
        ciContext: CIContext = previewCIContext,
        quality: Quality = .final,
        strokePathCache: StrokePathCache? = nil
    ) {
        let color = annotation.color

        switch annotation.kind {
        case let .rectangle(rect):
            context.setStrokeColor(color.nsColor.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            // 矩形 / 椭圆只画边框：用于框选，实心会盖住被框住的内容
            let path = CGPath(roundedRect: rect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            context.addPath(path)
            context.strokePath()

        case let .ellipse(rect):
            context.setStrokeColor(color.nsColor.cgColor)
            context.setLineWidth(annotation.lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokeEllipse(in: rect)

        case let .arrow(from, to):
            drawArrow(from: from, to: to, lineWidth: annotation.lineWidth, color: color, in: context)

        case let .pen(points):
            drawSmoothStroke(points, lineWidth: annotation.lineWidth, color: color, cache: strokePathCache, in: context)

        case let .marker(points):
            drawSmoothStroke(
                points,
                lineWidth: max(8, annotation.lineWidth * 3.6),
                color: color.withAlpha(0.32),
                cache: strokePathCache,
                in: context
            )

        case let .text(origin, string, fontSize, wrapWidth):
            drawText(string, origin: origin, fontSize: fontSize, color: color, wrapWidth: wrapWidth, in: context)

        case let .mosaic(points):
            if annotation.mosaicMode == .doodle {
                drawSmoothStroke(
                    points,
                    lineWidth: Annotation.mosaicBrushWidth(lineWidth: annotation.lineWidth),
                    color: color,
                    cache: strokePathCache,
                    in: context
                )
            } else {
                drawMosaic(
                    points,
                    lineWidth: annotation.lineWidth,
                    source: source,
                    effectCache: effectCache,
                    quality: quality,
                    strokePathCache: strokePathCache,
                    in: context
                )
            }

        case let .blur(rect):
            drawBlur(
                rect,
                lineWidth: annotation.lineWidth,
                source: source,
                effectCache: effectCache,
                ciContext: ciContext,
                quality: quality,
                in: context
            )

        case let .number(center, value):
            drawNumber(value, center: center, lineWidth: annotation.lineWidth, color: color, in: context)
        }
    }

    public static func drawImageTopLeft(_ image: CGImage, in rect: CGRect, in context: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    // MARK: - Primitives

    private static func drawSmoothStroke(
        _ points: [CGPoint],
        lineWidth: CGFloat,
        color: RGBAColor,
        cache: StrokePathCache?,
        in context: CGContext
    ) {
        guard let first = points.first else { return }
        context.setStrokeColor(color.nsColor.cgColor)
        context.setFillColor(color.nsColor.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        if points.count == 1 {
            let radius = lineWidth / 2
            context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            return
        }

        guard let path = cache?.smoothPath(for: points) ?? Annotation.smoothStrokePath(points) else { return }
        context.addPath(path)
        context.strokePath()
    }

    private static func drawArrow(from: CGPoint, to: CGPoint, lineWidth: CGFloat, color: RGBAColor, in context: CGContext) {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = hypot(dx, dy)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setFillColor(color.nsColor.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)

        guard length > 1 else {
            let radius = max(2, lineWidth / 2)
            context.fillEllipse(in: CGRect(x: from.x - radius, y: from.y - radius, width: radius * 2, height: radius * 2))
            return
        }

        let angle = atan2(dy, dx)
        let headLength = min(max(11, lineWidth * 4.2), length)
        let halfWidth = headLength * 0.46
        let baseCenter = CGPoint(x: to.x - cos(angle) * headLength, y: to.y - sin(angle) * headLength)
        let left = CGPoint(
            x: baseCenter.x + cos(angle + .pi / 2) * halfWidth,
            y: baseCenter.y + sin(angle + .pi / 2) * halfWidth
        )
        let right = CGPoint(
            x: baseCenter.x + cos(angle - .pi / 2) * halfWidth,
            y: baseCenter.y + sin(angle - .pi / 2) * halfWidth
        )

        context.move(to: from)
        context.addLine(to: baseCenter)
        context.strokePath()

        let head = CGMutablePath()
        head.move(to: to)
        head.addLine(to: left)
        head.addLine(to: right)
        head.closeSubpath()
        context.addPath(head)
        context.fillPath()
    }

    private static func drawText(_ string: String, origin: CGPoint, fontSize: CGFloat, color: RGBAColor, wrapWidth: CGFloat?, in context: CGContext) {
        guard !string.isEmpty else { return }
        let font = TextMetrics.font(size: fontSize)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color.nsColor,
        ]
        // 折行与尺寸走缓存：选区几何变化时同一段文字会被反复重排
        let layout = textLayout(for: string, fontSize: fontSize, wrapWidth: wrapWidth)
        let rect = CGRect(
            x: origin.x,
            y: origin.y,
            width: layout.size.width + TextMetrics.padding.width * 2,
            height: layout.size.height + TextMetrics.padding.height * 2
        )
        var baseline = rect.minY + TextMetrics.padding.height + font.ascender
        for line in layout.lines {
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
            drawTextLine(ctLine, x: rect.minX + TextMetrics.padding.width, baselineY: baseline, in: context)
            baseline += layout.step
        }
    }

    /// 文字排版结果缓存：折行文字在选区几何变化时会被反复重排。
    ///
    /// 实测 `CTTypesetterCreate` + `SuggestLineBreak` ≈ 0.022 ms/次，
    /// 而「折行结果」只取决于「文本 + 字号 + 折行宽度」，与颜色、位置无关，
    /// 所以可以按这三个量缓存；绘制时再套颜色与原点。
    ///
    /// 缓存的是**折行后的行**（不是 CTLine）：CTLine 带颜色，
    /// 按颜色缓存会让同一段文字因颜色不同而重复排版。
    struct TextLayout: Equatable {
        let lines: [String]
        let size: CGSize
        let step: CGFloat
    }

    private static let textLayoutLock = NSLock()
    private static var textLayoutCache: [TextLayoutKey: TextLayout] = [:]
    private static let textLayoutCacheLimit = 256

    private struct TextLayoutKey: Hashable {
        let text: String
        let fontSize: CGFloat
        let wrapWidth: CGFloat?
    }

    /// 折行结果与尺寸的缓存入口；缓存未命中时按 `TextMetrics` 的口径现算，结果逐值相同。
    static func textLayout(for string: String, fontSize: CGFloat, wrapWidth: CGFloat?) -> TextLayout {
        let key = TextLayoutKey(text: string, fontSize: fontSize, wrapWidth: wrapWidth)
        textLayoutLock.lock()
        if let hit = textLayoutCache[key] {
            textLayoutLock.unlock()
            return hit
        }
        textLayoutLock.unlock()

        let lines = TextMetrics.wrappedLines(string, fontSize: fontSize, wrapWidth: wrapWidth)
        let size = TextMetrics.textSize(lines: lines, fontSize: fontSize, wrapWidth: wrapWidth)
        let font = TextMetrics.font(size: fontSize)
        let step = TextMetrics.lineHeight(for: font, fontSize: fontSize)
        let layout = TextLayout(lines: lines, size: size, step: step)

        textLayoutLock.lock()
        if textLayoutCache.count >= textLayoutCacheLimit {
            textLayoutCache.removeAll(keepingCapacity: true)
        }
        textLayoutCache[key] = layout
        textLayoutLock.unlock()
        return layout
    }

    private static func drawNumber(_ value: Int, center: CGPoint, lineWidth: CGFloat, color: RGBAColor, in context: CGContext) {
        let radius = Annotation.numberRadius(lineWidth: lineWidth)
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(color.nsColor.cgColor)
        context.fillEllipse(in: circleRect)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(max(1, lineWidth * 0.35))
        context.strokeEllipse(in: circleRect)

        let fontSize = max(11, radius * 1.05)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(value)", attributes: attributes))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        drawTextLine(
            line,
            x: center.x - width / 2,
            baselineY: center.y + (ascent - descent) / 2,
            in: context
        )
    }

    private static func drawTextLine(_ line: CTLine, x: CGFloat, baselineY: CGFloat, in context: CGContext) {
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: x, y: baselineY)
        context.scaleBy(x: 1, y: -1)
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // MARK: - Effects

    private static func mosaicBlockPixels(lineWidth: CGFloat, scale: CGFloat) -> Int {
        max(3, Int((max(4, lineWidth * 1.2) * scale).rounded()))
    }

    private static func drawMosaic(
        _ points: [CGPoint],
        lineWidth: CGFloat,
        source: RenderSource?,
        effectCache: AnnotationEffectCache?,
        quality: Quality = .final,
        strokePathCache: StrokePathCache? = nil,
        in context: CGContext
    ) {
        guard let source else { return }
        let brushWidth = Annotation.mosaicBrushWidth(lineWidth: lineWidth)
        guard let clipPath = Annotation.mosaicPath(points, width: brushWidth, cache: strokePathCache) else { return }
        let bounds = clipPath.boundingBox.insetBy(dx: -1, dy: -1)
        let scale = source.pixelsPerPoint
        let block = CGFloat(mosaicBlockPixels(lineWidth: lineWidth, scale: scale))
        // 预览和导出都只采选区内的像素。边缘不足一格的部分单独降采样，
        // 否则拖到右/下边缘时整条笔迹的网格都会被拉伸，而画布只重绘笔尾。
        func ranges(_ start: CGFloat, _ end: CGFloat, limit: CGFloat) -> [Range<CGFloat>] {
            let lo = max(0, floor(start * scale / block) * block)
            let hi = min(limit, ceil(end * scale / block) * block)
            guard lo < hi else { return [] }
            let split = floor(hi / block) * block
            return lo < split && split < hi ? [lo..<split, split..<hi] : [lo..<hi]
        }
        let columns = ranges(bounds.minX, bounds.maxX, limit: source.selectionPixelSize.width)
        let rows = ranges(bounds.minY, bounds.maxY, limit: source.selectionPixelSize.height)
        context.saveGState()
        context.addPath(clipPath)
        context.clip()
        context.interpolationQuality = .none
        for x in columns {
            for y in rows {
                let pixels = CGRect(x: x.lowerBound, y: y.lowerBound,
                                    width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
                let rect = Geometry.pointRect(for: pixels, scale: scale)
                drawMosaicRegion(rect, lineWidth: lineWidth, source: source, effectCache: effectCache, quality: quality, in: context)
            }
        }
        context.restoreGState()
    }

    private static func drawMosaicRegion(
        _ rect: CGRect,
        lineWidth: CGFloat,
        source: RenderSource,
        effectCache: AnnotationEffectCache?,
        quality: Quality,
        in context: CGContext
    ) {
        let make = { makeMosaicEffect(rect, lineWidth: lineWidth, source: source) }
        let effect: AnnotationEffectCache.Effect?
        if let effectCache {
            let key = AnnotationEffectCache.Key(
                image: source.image,
                origin: source.originInImage,
                scale: source.pixelsPerPoint,
                isBlur: false,
                rect: rect,
                lineWidth: lineWidth,
                isPreview: quality == .preview,
                selectionPixelSize: source.selectionPixelSize
            )
            effect = effectCache.effect(for: key, make: make)
        } else {
            effect = make()
        }
        guard let effect else { return }
        drawImageTopLeft(effect.image, in: effect.localRect, in: context)
    }

    static func makeMosaicEffect(_ rect: CGRect, lineWidth: CGFloat, source: RenderSource) -> AnnotationEffectCache.Effect? {
        let scale = source.pixelsPerPoint
        let pixelRect = Geometry.pixelRect(for: rect, scale: scale)
            .offsetBy(dx: source.originInImage.x, dy: source.originInImage.y)
        let imageBounds = CGRect(x: 0, y: 0, width: source.image.width, height: source.image.height)
        let clipped = pixelRect.intersection(imageBounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        guard let crop = source.image.cropping(to: clipped) else { return nil }

        let blockPixels = mosaicBlockPixels(lineWidth: lineWidth, scale: scale)
        let smallWidth = max(1, Int(clipped.width) / blockPixels)
        let smallHeight = max(1, Int(clipped.height) / blockPixels)
        let colorSpace = source.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let smallContext = BitmapContext.make(width: smallWidth, height: smallHeight, colorSpace: colorSpace) else { return nil }
        smallContext.interpolationQuality = .low
        smallContext.draw(crop, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let smallImage = smallContext.makeImage() else { return nil }
        // 采样区域被图像边界裁剪时同步收缩绘制矩形，避免小块图被拉伸铺满原 rect
        let clippedLocal = Geometry.pointRect(for: clipped, scale: scale)
            .offsetBy(dx: -source.originInImage.x / scale, dy: -source.originInImage.y / scale)
        return AnnotationEffectCache.Effect(image: smallImage, localRect: clippedLocal)
    }

    private static func drawBlur(
        _ rect: CGRect,
        lineWidth: CGFloat,
        source: RenderSource?,
        effectCache: AnnotationEffectCache?,
        ciContext: CIContext,
        quality: Quality = .final,
        in context: CGContext
    ) {
        guard let source, rect.width >= 1, rect.height >= 1 else { return }
        let make = {
            quality == .preview
                ? makeBlurPreviewEffect(rect, lineWidth: lineWidth, source: source)
                : makeBlurEffect(rect, lineWidth: lineWidth, source: source, ciContext: ciContext)
        }
        let effect: AnnotationEffectCache.Effect?
        if let effectCache {
            let key = AnnotationEffectCache.Key(
                image: source.image,
                origin: source.originInImage,
                scale: source.pixelsPerPoint,
                isBlur: true,
                rect: rect,
                lineWidth: lineWidth,
                isPreview: quality == .preview,
                selectionPixelSize: source.selectionPixelSize
            )
            effect = effectCache.effect(for: key, make: make)
        } else {
            effect = make()
        }
        guard let effect else { return }
        context.saveGState()
        context.clip(to: rect)
        context.interpolationQuality = .high
        drawImageTopLeft(effect.image, in: effect.localRect, in: context)
        context.restoreGState()
    }

    /// 拖动期的模糊近似：降采样 + 放大，纯 CoreGraphics，不碰 CoreImage。
    ///
    /// 实测（5K 源图、1200×800 区域）单帧成本拆解：
    /// `createCGImage` 的 GPU 回读占 **99%**（2.7~3.3 ms），高斯滤波本身只占 0.024 ms。
    /// 所以「在 CI 内降采样」救不了（回读有 ~1.5 ms 固定地板），
    /// 必须绕开 CI 的回读路径 —— 这里的降采样放大只需 ~0.07 ms。
    ///
    /// 只在**拖动期**使用：正式路径（缓存命中、导出）始终走 `makeBlurEffect`，
    /// 保证最终预览与导出逐像素一致。
    private static func makeBlurPreviewEffect(
        _ rect: CGRect,
        lineWidth: CGFloat,
        source: RenderSource
    ) -> AnnotationEffectCache.Effect? {
        let scale = source.pixelsPerPoint
        let padPoints = max(8, lineWidth * 5)
        let expanded = rect.insetBy(dx: -padPoints, dy: -padPoints)
        let pixelRect = CGRect(
            x: source.originInImage.x + expanded.minX * scale,
            y: source.originInImage.y + expanded.minY * scale,
            width: expanded.width * scale,
            height: expanded.height * scale
        ).integral
        let clipped = pixelRect.intersection(Self.blurSampleBounds(source))
        guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { return nil }
        guard let crop = source.image.cropping(to: clipped) else { return nil }

        // 降采样倍数按模糊半径取：半径越大需要的平滑越强，倍数相应加大。
        // 8 倍已能把 1200px 宽的区域压到 150px，肉眼看是柔和的模糊块而非硬边。
        let radius = max(4, lineWidth * 2 * scale)
        let divisor = max(4, min(16, Int(radius)))
        let smallWidth = max(1, Int(clipped.width) / divisor)
        let smallHeight = max(1, Int(clipped.height) / divisor)
        let colorSpace = source.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let smallContext = BitmapContext.make(width: smallWidth, height: smallHeight, colorSpace: colorSpace) else { return nil }
        // 降采样用 .high：块内也要平滑，否则放大后会看到马赛克硬边
        smallContext.interpolationQuality = .high
        smallContext.draw(crop, in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        guard let smallImage = smallContext.makeImage() else { return nil }

        let clippedLocal = Geometry.pointRect(for: clipped, scale: scale)
            .offsetBy(dx: -source.originInImage.x / scale, dy: -source.originInImage.y / scale)
        return AnnotationEffectCache.Effect(image: smallImage, localRect: clippedLocal)
    }

    private static func makeBlurEffect(
        _ rect: CGRect,
        lineWidth: CGFloat,
        source: RenderSource,
        ciContext: CIContext
    ) -> AnnotationEffectCache.Effect? {
        let scale = source.pixelsPerPoint
        let padPoints = max(8, lineWidth * 5)
        let expanded = rect.insetBy(dx: -padPoints, dy: -padPoints)
        let pixelRect = CGRect(
            x: source.originInImage.x + expanded.minX * scale,
            y: source.originInImage.y + expanded.minY * scale,
            width: expanded.width * scale,
            height: expanded.height * scale
        ).integral
        let clipped = pixelRect.intersection(Self.blurSampleBounds(source))
        guard !clipped.isNull, clipped.width >= 2, clipped.height >= 2 else { return nil }
        guard let crop = source.image.cropping(to: clipped) else { return nil }

        let ciImage = CIImage(cgImage: crop).clampedToExtent()
        let radius = max(4, lineWidth * 2 * scale)
        guard let output = ciImage
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: CGRect(x: 0, y: 0, width: crop.width, height: crop.height)) as CIImage?
        else { return nil }
        // 用调用方给的 CIContext（预览一份、导出一份），不再抢全局锁
        noteBlurCIContext(ciContext)
        let blurred = ciContext.createCGImage(output, from: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        guard let blurred else { return nil }

        let clippedLocal = Geometry.pointRect(for: clipped, scale: scale)
            .offsetBy(dx: -source.originInImage.x / scale, dy: -source.originInImage.y / scale)
        return AnnotationEffectCache.Effect(image: blurred, localRect: clippedLocal)
    }

    /// 模糊采样只取选区内像素：画布源图是整屏，导出源图是裁切后的选区，两边必须同一边界。
    private static func blurSampleBounds(_ source: RenderSource) -> CGRect {
        let imageBounds = CGRect(x: 0, y: 0, width: source.image.width, height: source.image.height)
        let selectionBounds = CGRect(origin: source.originInImage, size: source.selectionPixelSize)
        return imageBounds.intersection(selectionBounds)
    }

    public static func averageColor(of image: CGImage, at point: CGPoint) -> RGBAColor? {
        // 先判负再截断：Int() 向零截断会让 -0.5 通过边界检查并误采样第 0 列
        guard point.x >= 0, point.y >= 0 else { return nil }
        let x = Int(point.x)
        let y = Int(point.y)
        guard x < image.width, y < image.height else { return nil }
        // 高频取色请用 PixelSampler；这里先裁剪 1px，避免把整图 draw 进 1×1 上下文
        guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let alpha = Double(rgba[3]) / 255.0
        let unpremultiply: (UInt8) -> Double = { component in
            let value = Double(component) / 255.0
            return alpha > 0 ? min(1, value / alpha) : value
        }
        return RGBAColor(
            red: unpremultiply(rgba[0]),
            green: unpremultiply(rgba[1]),
            blue: unpremultiply(rgba[2]),
            alpha: alpha
        )
    }
}
