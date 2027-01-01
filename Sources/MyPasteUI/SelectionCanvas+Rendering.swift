import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawDimming(context)
        if mode == .colorPicker {
            if let cursorPoint {
                drawCrosshair(at: cursorPoint, in: context)
                if shouldDrawMagnifier {
                    drawMagnifier(at: cursorPoint, in: context)
                }
            }
            drawToast(in: context)
            return
        }

        if let hoveredWindow, selection == nil {
            // 窗口高亮的标题胶囊宽度依赖标题测量，绘制与脏区判交复用同一份几何
            if let highlight = windowHighlightGeometry(hoveredWindow) {
                let highlightBounds = highlight.rect.union(highlight.pill).insetBy(dx: -2, dy: -2)
                if dirtyRect.intersects(highlightBounds) {
                    drawWindowHighlight(hoveredWindow, geometry: highlight, in: context)
                }
            }
        }

        if let selection {
            // 选区外的内容与本次重绘无关时整块跳过：标注位图的重建是这里最贵的一步
            if dirtyRect.intersects(selection) {
                drawSelectionAnnotations(selection, in: context)
            }
            if dirtyRect.intersects(selection.insetBy(dx: -10, dy: -10)) {
                drawSelectionChrome(selection, in: context)
                drawSelectedTextChrome(in: context)
            }
            // 拖选 / 手柄缩放 / 移动过程中也要看到实时尺寸与坐标，松手前就能对齐
            if tool != .text {
                let badgeLayout = sizeBadgeLayout(for: selection)
                if dirtyRect.intersects(badgeLayout.pill.insetBy(dx: -2, dy: -2)) {
                    drawSizeBadge(layout: badgeLayout, in: context)
                }
            }
        }

        if let cursorPoint {
            if selection == nil {
                drawCrosshair(at: cursorPoint, in: context)
            }
            if shouldDrawMosaicCursorRing {
                let ringRect = mosaicCursorRingRect(at: cursorPoint)
                if dirtyRect.intersects(ringRect) {
                    drawMosaicCursorRing(at: cursorPoint, in: context)
                }
            }
            if shouldDrawMagnifier {
                let loupe = Self.magnifierUnionRect(for: cursorPoint, in: bounds.size)
                if dirtyRect.intersects(loupe.insetBy(dx: -2, dy: -2)) {
                    drawMagnifier(at: cursorPoint, union: loupe, in: context)
                }
            }
        }

        drawToast(in: context)
    }

    /// 窗口高亮的判交包围盒：填充矩形 + 标题胶囊的精确并集。
    /// 胶囊宽度由标题实测得出、且可能被右缘 clamp 左移，不能用固定余量估算。
    func conservativeWindowHighlightRect(_ window: DetectedWindow) -> CGRect {
        guard let geometry = windowHighlightGeometry(window) else { return .null }
        return geometry.rect.union(geometry.pill).insetBy(dx: -2, dy: -2)
    }

    /// 窗口高亮的填充矩形与标题胶囊：绘制与脏区判交共用同一套几何，避免常量漂移漏画。
    private func windowHighlightGeometry(_ window: DetectedWindow) -> (rect: CGRect, pill: CGRect)? {
        let rect = window.localRect.intersection(bounds)
        guard !rect.isNull else { return nil }
        let font = RenderFontCache.systemFont(size: 11, weight: .medium)
        let size = RenderFontCache.measure(window.title, font: font)
        let pill = CGRect(
            x: rect.minX + 8,
            y: rect.minY + 8,
            width: min(size.width + 18, bounds.width - 12),
            height: size.height + 9
        )
        var pillOrigin = pill.origin
        if pill.maxX > bounds.maxX - 6 {
            pillOrigin.x = bounds.maxX - pill.width - 6
        }
        return (rect, CGRect(origin: pillOrigin, size: pill.size))
    }

    var isCreatingSelection: Bool {
        if case .creating = dragState { return true }
        return false
    }

    var shouldDrawMosaicCursorRing: Bool {
        tool == .mosaic && selection != nil && !isCreatingSelection
    }

    /// 马赛克笔刷光标外沿：绘制与光标脏区共用同一个函数，保证拖动光标不留圆环残影。
    func mosaicCursorRingRect(at point: CGPoint) -> CGRect {
        let width = Annotation.mosaicBrushWidth(lineWidth: displayedMosaicLineWidth)
        return CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width)
            .insetBy(dx: -3, dy: -3)
    }

    private func drawMosaicCursorRing(at point: CGPoint, in context: CGContext) {
        let width = Annotation.mosaicBrushWidth(lineWidth: displayedMosaicLineWidth)
        context.saveGState()
        let circle = NSBezierPath(ovalIn: CGRect(x: point.x - width / 2, y: point.y - width / 2, width: width, height: width))
        NSColor.white.withAlphaComponent(0.92).setStroke()
        circle.lineWidth = 1.4
        circle.stroke()
        NSColor.black.withAlphaComponent(0.45).setStroke()
        let outer = NSBezierPath(ovalIn: CGRect(x: point.x - width / 2 - 1, y: point.y - width / 2 - 1, width: width + 2, height: width + 2))
        outer.lineWidth = 0.8
        outer.stroke()
        context.restoreGState()
    }

    /// 绘制与脏区共用：取色模式始终显示放大镜（含信息条），编辑模式跟随设置。
    var shouldDrawMagnifier: Bool {
        if mode == .colorPicker { return true }
        return (selection == nil || isCreatingSelection) && AppSettings.shared.showMagnifier
    }

    func drawDimming(_ context: CGContext) {
        NSColor.black.withAlphaComponent(selection == nil ? UITheme.dimmingUnselected : UITheme.dimmingSelected).setFill()
        guard let selection else {
            bounds.fill()
            return
        }
        let top = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, selection.minY))
        let bottom = CGRect(
            x: 0,
            y: selection.maxY,
            width: bounds.width,
            height: max(0, bounds.height - selection.maxY)
        )
        let left = CGRect(x: 0, y: selection.minY, width: max(0, selection.minX), height: selection.height)
        let right = CGRect(
            x: selection.maxX,
            y: selection.minY,
            width: max(0, bounds.width - selection.maxX),
            height: selection.height
        )
        for rect in [top, bottom, left, right] where rect.width > 0 && rect.height > 0 {
            rect.fill()
        }
        _ = context
    }

    private func renderSource(for selection: CGRect) -> RenderSource {
        let pixels = Geometry.pixelRect(for: selection, scale: captured.scale)
        return RenderSource(
            image: captured.image,
            originInImage: pixels.origin,
            pixelsPerPoint: captured.scale,
            selectionPixelSize: pixels.size
        )
    }

    func drawSelectionAnnotations(_ selection: CGRect, in context: CGContext) {
        context.saveGState()
        context.clip(to: selection)
        context.translateBy(x: selection.minX, y: selection.minY)
        let source = renderSource(for: selection)
        var visibleAnnotations = annotations
        if let editingTextID {
            visibleAnnotations.removeAll { $0.id == editingTextID }
        }
        // 已提交标注缓存为位图层，鼠标移动/画笔拖动时不再全量重渲染；
        // 缓存仍由 AnnotationRenderer 生成，保证与导出一致
        let localRect = CGRect(origin: .zero, size: selection.size)

        if isSelectionGeometryChanging {
            // 选区移动/缩放中：缓存键必然失配（马赛克/模糊按 origin 采样底图），
            // 直接实时绘制，省掉每个鼠标事件重建整张选区位图的分配与拷贝；
            // 绘制顺序与像素输出与缓存路径完全一致（都走 AnnotationRenderer）
            //
            // 模糊走 preview 质量：正式的高斯模糊每帧要付一次 CoreImage 的 GPU 回读
            // （实测占单帧成本 99%），拖动期用降采样近似，停止拖动后自动切回正式质量。
            AnnotationRenderer.draw(
                annotations: visibleAnnotations,
                in: context,
                selectionSize: selection.size,
                source: source,
                effectCache: effectCache,
                quality: .preview
            )
        } else if let movingText = movingAnnotationOverlay {
            // 拖动中的文字：已提交集合切成前后两段分别缓存，
            // 拖动过程中两段保持有效，整场拖动不重建位图；层叠顺序与提交后一致
            let index = visibleAnnotations.firstIndex { $0.id == movingText.id }
            let head = index.map { Array(visibleAnnotations[..<$0]) } ?? visibleAnnotations
            let tail = index.map { Array(visibleAnnotations[visibleAnnotations.index(after: $0)...]) } ?? []
            // 拖动期不再使用整张选区位图：释放它，常驻内存只与标注自身范围有关
            annotationCache = nil
            let (headTile, headCache) = annotationTileLayer(
                for: selection,
                annotations: head,
                cached: annotationCacheHead
            )
            annotationCacheHead = headCache
            if let headTile {
                drawAnnotationTile(headTile.image, origin: headTile.origin, in: context)
            }
            // 拖动中的标注走像素空间渲染：与已提交位图、导出同一 CTM，
            // 否则字形抗锯齿会有细微差异（所见即所得要求逐像素一致）。
            // 模糊在拖动期用 preview：矩形每帧都在变，正式高斯模糊的回读会落在拖动帧上。
            // 文字不看 quality，松手后模糊由正式缓存重绘，与导出一致。
            if let textTile = renderAnnotationTile(
                [movingText],
                selection: selection,
                source: source,
                quality: .preview
            ) {
                drawAnnotationTile(textTile.image, origin: textTile.origin, in: context)
            }
            let (tailTile, tailCache) = annotationTileLayer(
                for: selection,
                annotations: tail,
                cached: annotationCacheTail
            )
            annotationCacheTail = tailCache
            if let tailTile {
                drawAnnotationTile(tailTile.image, origin: tailTile.origin, in: context)
            }
        } else {
            let (layer, cache) = annotationLayer(for: selection, annotations: visibleAnnotations, cached: annotationCache)
            annotationCache = cache
            if let layer {
                AnnotationRenderer.drawImageTopLeft(layer, in: localRect, in: context)
            }
        }
        if let previewAnnotation {
            // 正在画的模糊矩形每帧都变，走 preview，松手提交后再用正式质量
            AnnotationRenderer.draw(
                annotation: previewAnnotation,
                in: context,
                source: source,
                effectCache: effectCache,
                quality: .preview,
                strokePathCache: strokePathCache
            )
        }
        context.restoreGState()
    }

    /// 撤销栈深度（回归测试：编辑中「全选整屏」不得清空撤销栈）
    var undoStackCount: Int { undoStack.count }

    /// 重做栈深度（回归测试：点选区外不得丢掉可重做的记录）
    var redoStackCount: Int { redoStack.count }

    /// 当前非模态提示文案（回归测试用）
    var currentToastText: String? { toastText }

    static let cannotChangeSelectionMessage = "编辑中不能改选区，请按 Esc 重新截图"

    /// 选区几何正在变化：位图缓存的键包含完整选区，此时命中不了，直接实时绘制
    var isSelectionGeometryChanging: Bool {
        switch dragState {
        case .moving, .resizing: return true
        default: return false
        }
    }

    // 缓存键必须覆盖渲染结果依赖的全部输入：完整选区（马赛克/模糊按 origin 采样底图，
    // 仅尺寸不变也会改变结果）与标注集合；captured 的图像和 scale 在画布生命周期内不变
    func committedAnnotationLayer(for selection: CGRect, visibleAnnotations: [Annotation]) -> CGImage? {
        let (image, cache) = annotationLayer(for: selection, annotations: visibleAnnotations, cached: annotationCache)
        annotationCache = cache
        return image
    }

    /// 渲染并缓存一段标注的位图层；返回新的缓存槽，由调用方持有
    func annotationLayer(
        for selection: CGRect,
        annotations: [Annotation],
        cached: AnnotationCache?
    ) -> (image: CGImage?, cache: AnnotationCache?) {
        if let cached, cached.selection == selection, cached.annotations == annotations {
            return (cached.image, cached)
        }
        guard !annotations.isEmpty else {
            return (nil, nil)
        }
        let source = renderSource(for: selection)
        guard let image = renderAnnotationCache(annotations, selection: selection, source: source) else {
            return (nil, nil)
        }
        annotationLayerRenderCount += 1
        return (
            image,
            AnnotationCache(image: image, selection: selection, annotations: annotations, origin: .zero)
        )
    }

    /// 渲染并缓存一段标注的**瓦片**（按标注自身包围盒裁剪）。
    /// 常驻内存与标注实际范围成正比，而不是整张选区；瓦片原点对齐选区像素网格，
    /// 像素空间 CTM 与整图位图一致 → 与提交结果逐像素一致。
    func annotationTileLayer(
        for selection: CGRect,
        annotations: [Annotation],
        cached: AnnotationCache?
    ) -> (tile: AnnotationCache?, cache: AnnotationCache?) {
        if let cached, cached.selection == selection, cached.annotations == annotations {
            return (cached, cached)
        }
        guard !annotations.isEmpty else {
            return (nil, nil)
        }
        let source = renderSource(for: selection)
        guard let rendered = renderAnnotationTile(annotations, selection: selection, source: source) else {
            return (nil, nil)
        }
        annotationLayerRenderCount += 1
        let cache = AnnotationCache(
            image: rendered.image,
            selection: selection,
            annotations: annotations,
            origin: rendered.origin
        )
        return (cache, cache)
    }

    /// 把瓦片按其选区局部原点贴回画布（上下文已平移到选区原点）
    func drawAnnotationTile(_ image: CGImage, origin: CGPoint, in context: CGContext) {
        let scale = captured.scale
        let rect = CGRect(
            x: origin.x,
            y: origin.y,
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
        AnnotationRenderer.drawImageTopLeft(image, in: rect, in: context)
    }

    /// 把一段标注渲染成小瓦片：与整张选区位图使用同一像素空间 CTM，
    /// 且瓦片原点对齐到选区像素网格，保证光栅化相位一致（逐像素可复现）。
    /// 用于拖动中的文字实时预览与前后两段，避免每个鼠标事件重建整张选区位图。
    func renderAnnotationTile(
        _ annotations: [Annotation],
        selection: CGRect,
        source: RenderSource,
        quality: AnnotationRenderer.Quality = .final
    ) -> (image: CGImage, origin: CGPoint)? {
        guard !annotations.isEmpty else { return nil }
        let scale = captured.scale
        var bounds = CGRect.null
        for annotation in annotations {
            // 必须使用真实绘制范围（drawnBounds），否则粗荧光笔与大箭头翼会被瓦片裁边
            bounds = bounds.union(annotation.drawnBounds)
        }
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0, scale > 0 else { return nil }
        // 外扩一点，避免描边与抗锯齿在瓦片边缘被裁掉
        bounds = bounds.insetBy(dx: -4, dy: -4)
        // 原点对齐到选区像素网格：相对选区原点偏移整像素，保证相位与整图位图一致
        let originX = (bounds.minX * scale).rounded(.down) / scale
        let originY = (bounds.minY * scale).rounded(.down) / scale
        let width = max(1, Int(((bounds.maxX - originX) * scale).rounded(.up)))
        let height = max(1, Int(((bounds.maxY - originY) * scale).rounded(.up)))
        let colorSpace = captured.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = BitmapContext.make(width: width, height: height, colorSpace: colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -originX, y: -originY)
        // translate 之后已是选区局部坐标，裁剪矩形必须从 (0, 0) 起
        context.clip(to: CGRect(x: 0, y: 0, width: selection.width, height: selection.height))
        for annotation in annotations {
            AnnotationRenderer.draw(
                annotation: annotation,
                in: context,
                source: source,
                effectCache: effectCache,
                quality: quality
            )
        }
        guard let image = context.makeImage() else { return nil }
        return (image, CGPoint(x: originX, y: originY))
    }

    func renderAnnotationCache(
        _ annotations: [Annotation],
        selection: CGRect,
        source: RenderSource
    ) -> CGImage? {
        let scale = captured.scale
        // 与导出裁剪（Geometry.pixelRect）逐边舍入一致，避免分数坐标/非整数 scale 下差 1px
        let pixelSize = Geometry.pixelRect(for: selection, scale: scale)
        let width = max(1, Int(pixelSize.width))
        let height = max(1, Int(pixelSize.height))
        let colorSpace = captured.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = BitmapContext.make(width: width, height: height, colorSpace: colorSpace) else { return nil }
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.scaleBy(x: scale, y: scale)
        AnnotationRenderer.draw(
            annotations: annotations,
            in: context,
            selectionSize: selection.size,
            source: source,
            effectCache: effectCache
        )
        return context.makeImage()
    }

    func drawSelectionChrome(_ selection: CGRect, in context: CGContext) {
        let outline = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
        NSColor.black.withAlphaComponent(0.4).setStroke()
        outline.lineWidth = 2
        outline.stroke()
        NSColor.white.withAlphaComponent(0.92).setStroke()
        let crisp = NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5))
        crisp.lineWidth = 1
        crisp.stroke()

        if selection.width > 18, selection.height > 18, dragState.isNotMovingOrResizing {
            for (_, rect) in Geometry.handleRects(for: selection, size: 6.5) {
                let handlePath = NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
                NSColor.white.setFill()
                handlePath.fill()
                NSColor.black.withAlphaComponent(0.35).setStroke()
                handlePath.lineWidth = 1
                handlePath.stroke()
            }
        }
        _ = context
    }
    func drawSelectedTextChrome(in context: CGContext) {
        guard textEditingBox == nil, let selection else { return }
        // 只有移动工具下才画选中框与缩放手柄：绘制工具里画出来也无法操作，
        // 光标还会提示「可缩放」，点了没反应
        guard tool == .move else { return }
        // 拖动中的文字位置以覆盖层为准：虚线选框必须跟随移动，否则会留在原位置
        guard let annotation = movingAnnotationOverlay ?? selectedAnnotation else { return }
        let chrome = annotationSelectionBox(annotation)
        let box = chrome.rect.offsetBy(dx: selection.minX, dy: selection.minY)
        let outline = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        outline.setLineDash([4, 3], count: 2, phase: 0)
        outline.lineWidth = 1.5
        NSColor.controlAccentColor.withAlphaComponent(0.95).setStroke()
        outline.stroke()
        if chrome.showsHandles {
            for rect in Geometry.handleRects(for: box, size: 6).values {
                let handlePath = NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
                NSColor.white.setFill()
                handlePath.fill()
                NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
                handlePath.lineWidth = 1
                handlePath.stroke()
            }
        }
        _ = context
    }

    /// 尺寸角标的排版结果：绘制与局部重绘脏区共用同一套几何。
    /// 角标宽度随文案变化，脏区必须和绘制算得完全一致，否则拖选时会残留旧角标。
    struct SizeBadgeLayout {
        let pill: CGRect
        let sizeText: String
        let originText: String
        let sizeAttributes: [NSAttributedString.Key: Any]
        let originAttributes: [NSAttributedString.Key: Any]
        let sizeSize: CGSize
        let originSize: CGSize
        let gap: CGFloat
        let paddingX: CGFloat
    }

    func sizeBadgeLayout(for selection: CGRect) -> SizeBadgeLayout {
        let pixelRect = Geometry.pixelRect(for: selection, scale: captured.scale)
        let width = max(1, Int(pixelRect.width))
        let height = max(1, Int(pixelRect.height))
        // 尺寸是主信息，坐标是辅助信息：字号与透明度拉开层级
        let sizeText = "\(width) × \(height)"
        let originText = "@ \(Int(pixelRect.origin.x)), \(Int(pixelRect.origin.y))"
        // 字体与测量走缓存：拖选时每帧要算 3 遍，实测每次 ≈ 0.047 ms
        let sizeFont = RenderFontCache.font(size: 11.5, weight: .semibold)
        let originFont = RenderFontCache.font(size: 10.5, weight: .regular)
        let sizeAttributes: [NSAttributedString.Key: Any] = [
            .font: sizeFont,
            .foregroundColor: UITheme.primaryText,
        ]
        let originAttributes: [NSAttributedString.Key: Any] = [
            .font: originFont,
            .foregroundColor: UITheme.secondaryText,
        ]
        let sizeSize = RenderFontCache.measure(sizeText, font: sizeFont)
        let originSize = RenderFontCache.measure(originText, font: originFont)
        let gap: CGFloat = 10
        let paddingX: CGFloat = 9
        let pillSize = CGSize(
            width: sizeSize.width + gap + originSize.width + paddingX * 2,
            height: max(sizeSize.height, originSize.height) + 10
        )
        var x = selection.midX - pillSize.width / 2
        // 文案变长后窄画布也不能把 badge 推到负坐标被裁掉
        x = min(max(6, x), max(6, bounds.width - pillSize.width - 6))
        var y = selection.minY - pillSize.height - 7
        if y < 6 {
            y = selection.minY + 7
        }
        return SizeBadgeLayout(
            pill: CGRect(x: x, y: y, width: pillSize.width, height: pillSize.height),
            sizeText: sizeText,
            originText: originText,
            sizeAttributes: sizeAttributes,
            originAttributes: originAttributes,
            sizeSize: sizeSize,
            originSize: originSize,
            gap: gap,
            paddingX: paddingX
        )
    }

    func drawSizeBadge(layout: SizeBadgeLayout, in context: CGContext) {
        let pill = layout.pill
        UITheme.drawPanel(in: pill, radius: UITheme.controlCornerRadius)
        let textY = pill.minY + (pill.height - layout.sizeSize.height) / 2
        (layout.sizeText as NSString).draw(
            at: CGPoint(x: pill.minX + layout.paddingX, y: textY),
            withAttributes: layout.sizeAttributes
        )
        (layout.originText as NSString).draw(
            at: CGPoint(x: pill.minX + layout.paddingX + layout.sizeSize.width + layout.gap, y: textY),
            withAttributes: layout.originAttributes
        )
        _ = context
    }

    func drawWindowHighlight(
        _ window: DetectedWindow,
        geometry: (rect: CGRect, pill: CGRect),
        in context: CGContext
    ) {
        let rect = geometry.rect
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        rect.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.95).setStroke()
        let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        path.stroke()

        UITheme.drawBadge(
            text: window.title,
            font: RenderFontCache.systemFont(size: 11, weight: .medium),
            textColor: NSColor.white,
            in: geometry.pill,
            fill: NSColor.controlAccentColor.withAlphaComponent(0.94),
            insets: CGSize(width: 9, height: 4.5)
        )
        _ = context
    }

    func drawCrosshair(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.3).cgColor)
        context.setLineWidth(1.5)
        context.move(to: CGPoint(x: point.x, y: 0))
        context.addLine(to: CGPoint(x: point.x, y: bounds.height))
        context.move(to: CGPoint(x: 0, y: point.y))
        context.addLine(to: CGPoint(x: bounds.width, y: point.y))
        context.strokePath()
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.7).cgColor)
        context.setLineWidth(0.75)
        context.move(to: CGPoint(x: point.x + 0.25, y: 0))
        context.addLine(to: CGPoint(x: point.x + 0.25, y: bounds.height))
        context.move(to: CGPoint(x: 0, y: point.y + 0.25))
        context.addLine(to: CGPoint(x: bounds.width, y: point.y + 0.25))
        context.strokePath()
        context.restoreGState()
    }

    /// 放大镜与信息条的联合区域：绘制与局部重绘脏区共用同一套几何，避免常量漂移留下残影。
    static func magnifierUnionRect(for cursor: CGPoint, in size: CGSize) -> CGRect {
        let loupeSize = CGSize(width: 126, height: 126)
        let infoWidth: CGFloat = 210
        let infoHeight: CGFloat = 52
        let offset: CGFloat = 24
        var origin = CGPoint(x: cursor.x + offset, y: cursor.y + offset)
        if origin.x + loupeSize.width + 8 > size.width {
            origin.x = cursor.x - offset - loupeSize.width
        }
        let totalHeight = loupeSize.height + 6 + infoHeight
        if origin.y + totalHeight + 8 > size.height {
            origin.y = cursor.y - offset - totalHeight
        }
        let unionWidth = max(loupeSize.width, infoWidth)
        origin.x = min(max(8, origin.x), size.width - unionWidth - 8)
        origin.y = min(max(8, origin.y), size.height - totalHeight - 8)
        return CGRect(x: origin.x, y: origin.y, width: unionWidth, height: totalHeight)
    }

    /// 十字线横贯全屏，脏区必须包含旧 / 新光标的整行整列；放大镜叠加精确联合区域。
    /// AppKit 会把 draw(_:) 裁剪到这些 rect，绘制逻辑无需改动。
    func cursorDirtyRects(old: CGPoint?, new: CGPoint) -> [CGRect] {
        let band: CGFloat = 3
        var rects: [CGRect] = []
        for point in ([old, new] as [CGPoint?]).compactMap({ $0 }) {
            rects.append(CGRect(x: point.x - band / 2, y: 0, width: band, height: bounds.height))
            rects.append(CGRect(x: 0, y: point.y - band / 2, width: bounds.width, height: band))
            if shouldDrawMagnifier {
                // 放大镜外描边 lineWidth 2，脏区外扩 2pt
                rects.append(Self.magnifierUnionRect(for: point, in: bounds.size).insetBy(dx: -2, dy: -2))
            }
            if shouldDrawMosaicCursorRing {
                rects.append(mosaicCursorRingRect(at: point))
            }
        }
        return rects.map { $0.intersection(bounds) }.filter { !$0.isNull }
    }

    // MARK: - 拖动期局部脏区
    //
    // 整屏 2x 重绘实测约 7ms（遮罩填充 + 标注位图 blit），局部脏区约 0.1~0.2ms。
    // 拖选 / 画笔 / 移动标注的每个鼠标事件都走这里，只标脏真正变化的区域。

    func invalidateRects(_ rects: [CGRect]) {
        var clipped: [CGRect] = []
        for rect in rects {
            let rect = rect.intersection(bounds)
            guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
            clipped.append(rect)
            setNeedsDisplay(rect)
        }
        lastDragInvalidationRects = clipped
    }

    /// 两个矩形的对称差，拆成最多 4 条带；每条带按 margin 外扩以覆盖旧描边与抗锯齿。
    /// 拖选与手柄缩放时旧 / 新选区必然相交，标脏差集比标脏并集省掉整块未变化的选区。
    static func changedBands(from old: CGRect, to new: CGRect, margin: CGFloat) -> [CGRect] {
        let union = old.union(new)
        let intersection = old.intersection(new)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else {
            return [union.insetBy(dx: -margin, dy: -margin)]
        }
        let bands = [
            CGRect(x: union.minX, y: union.minY, width: union.width, height: intersection.minY - union.minY),
            CGRect(x: union.minX, y: intersection.maxY, width: union.width, height: union.maxY - intersection.maxY),
            CGRect(x: union.minX, y: intersection.minY, width: intersection.minX - union.minX, height: intersection.height),
            CGRect(x: intersection.maxX, y: intersection.minY, width: union.maxX - intersection.maxX, height: intersection.height),
        ]
        return bands
            .filter { $0.width > 0 && $0.height > 0 }
            .map { $0.insetBy(dx: -margin, dy: -margin) }
    }

    /// 选区变化（拖选 / 移动 / 缩放）的脏区：变化带 + 旧 / 新尺寸角标 + 放大镜。
    /// 选区描边 2pt、手柄 6.5pt、选中框最多外扩 9pt，统一留 10pt 余量。
    func invalidateSelectionChange(old: CGRect?, new: CGRect?, oldCursor: CGPoint?, newCursor: CGPoint?) {
        var rects: [CGRect] = []
        if let old, let new {
            // 标注坐标相对选区原点：原点一变，标注在画布上整体平移，交集内也在变，
            // 必须标脏并集。只有拖选（原点固定且没有已提交标注）才能只标脏差集。
            if annotations.isEmpty, old.origin == new.origin {
                rects.append(contentsOf: Self.changedBands(from: old, to: new, margin: 4))
            } else {
                rects.append(old.union(new).insetBy(dx: -10, dy: -10))
            }
        } else {
            for rect in [old, new].compactMap({ $0 }) {
                rects.append(rect.insetBy(dx: -10, dy: -10))
            }
        }
        if tool != .text {
            for rect in [old, new].compactMap({ $0 }) {
                rects.append(sizeBadgeLayout(for: rect).pill.insetBy(dx: -2, dy: -2))
            }
        }
        if shouldDrawMagnifier {
            for point in [oldCursor, newCursor].compactMap({ $0 }) {
                rects.append(Self.magnifierUnionRect(for: point, in: bounds.size).insetBy(dx: -2, dy: -2))
            }
        }
        if shouldDrawMosaicCursorRing {
            for point in [oldCursor, newCursor].compactMap({ $0 }) {
                rects.append(mosaicCursorRingRect(at: point))
            }
        }
        invalidateRects(rects)
    }

    /// 标注在画布坐标系下的实际绘制范围（选区原点 + 局部包围盒）。
    func annotationRectInView(_ annotation: Annotation, selection: CGRect) -> CGRect {
        annotation.drawnBounds.offsetBy(dx: selection.minX, dy: selection.minY)
    }

    /// 绘制中的预览标注变化：标脏旧 / 新预览的实际绘制范围。
    func invalidateAnnotationPreviewChange(old: Annotation?, new: Annotation?, selection: CGRect) {
        var rects: [CGRect] = []
        for annotation in [old, new].compactMap({ $0 }) {
            rects.append(annotationRectInView(annotation, selection: selection))
        }
        invalidateRects(rects)
    }

    /// 拖动标注（移动 / 缩放）时的脏区：旧 / 新覆盖层的绘制范围 + 选中框与手柄。
    /// 选中框是虚线 + 6pt 手柄，按 contentBounds 外扩 9pt。
    func invalidateAnnotationOverlayChange(old: Annotation?, new: Annotation?, selection: CGRect) {
        var rects: [CGRect] = []
        for annotation in [old, new].compactMap({ $0 }) {
            rects.append(annotationRectInView(annotation, selection: selection))
            rects.append(
                annotation.contentBounds
                    .offsetBy(dx: selection.minX, dy: selection.minY)
                    .insetBy(dx: -9, dy: -9)
            )
        }
        invalidateRects(rects)
    }

    func drawMagnifier(at cursor: CGPoint, union precomputedUnion: CGRect? = nil, in context: CGContext) {
        let scale = captured.scale
        let image = captured.image
        let imageWidth = CGFloat(image.width)
        let imageHeight = CGFloat(image.height)
        let cursorPixel = CGPoint(
            x: min(max(cursor.x * scale, 0), imageWidth - 1),
            y: min(max(cursor.y * scale, 0), imageHeight - 1)
        )
        let sourcePoints: CGFloat = 18
        var sourcePixels = sourcePoints * scale
        sourcePixels = min(sourcePixels, min(imageWidth, imageHeight))
        guard sourcePixels >= 2 else { return }
        var sourceRect = CGRect(
            x: cursorPixel.x - sourcePixels / 2,
            y: cursorPixel.y - sourcePixels / 2,
            width: sourcePixels,
            height: sourcePixels
        ).integral
        sourceRect.origin.x = min(max(0, sourceRect.minX), imageWidth - sourceRect.width)
        sourceRect.origin.y = min(max(0, sourceRect.minY), imageHeight - sourceRect.height)
        guard let crop = image.cropping(to: sourceRect) else { return }

        // 几何与局部重绘脏区共用 magnifierUnionRect，避免两处常量漂移
        let union = precomputedUnion ?? Self.magnifierUnionRect(for: cursor, in: bounds.size)
        let origin = union.origin
        let loupeSize = CGSize(width: union.width, height: 126)
        let infoHeight = union.height - loupeSize.height - 6
        let loupeRect = CGRect(origin: origin, size: loupeSize)

        context.saveGState()
        context.addPath(CGPath(roundedRect: loupeRect, cornerWidth: 9, cornerHeight: 9, transform: nil))
        context.clip()
        context.interpolationQuality = .none
        AnnotationRenderer.drawImageTopLeft(crop, in: loupeRect, in: context)
        context.restoreGState()

        let scaleFactor = loupeRect.width / sourceRect.width
        let targetX = floor(cursorPixel.x)
        let targetY = floor(cursorPixel.y)
        let cell = CGRect(
            x: loupeRect.minX + (targetX - sourceRect.minX) * scaleFactor,
            y: loupeRect.minY + (targetY - sourceRect.minY) * scaleFactor,
            width: scaleFactor,
            height: scaleFactor
        )
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let cellPath = NSBezierPath(rect: cell.insetBy(dx: 0.25, dy: 0.25))
        cellPath.lineWidth = 1
        cellPath.stroke()

        NSColor.black.withAlphaComponent(0.5).setStroke()
        let shadowBorder = NSBezierPath(roundedRect: loupeRect.insetBy(dx: -1, dy: -1), xRadius: 10, yRadius: 10)
        shadowBorder.lineWidth = 2
        shadowBorder.stroke()
        NSColor.white.withAlphaComponent(0.8).setStroke()
        let border = NSBezierPath(roundedRect: loupeRect, xRadius: 9, yRadius: 9)
        border.lineWidth = 1
        border.stroke()

        // 像素缓冲由 pixelColor 统一预热：首次绘制不阻塞主线程，就绪前走单像素降级采样
        guard let color = pixelColor(at: cursor) else { return }
        let infoRect = CGRect(
            x: union.minX,
            y: loupeRect.maxY + 6,
            width: union.width,
            height: infoHeight
        )
        NSColor(calibratedWhite: 0.07, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: infoRect, xRadius: UITheme.controlCornerRadius + 1, yRadius: UITheme.controlCornerRadius + 1).fill()
        NSColor.white.withAlphaComponent(0.15).setStroke()
        let infoBorder = NSBezierPath(roundedRect: infoRect, xRadius: UITheme.controlCornerRadius + 1, yRadius: UITheme.controlCornerRadius + 1)
        infoBorder.lineWidth = 1
        infoBorder.stroke()

        let swatch = CGRect(x: infoRect.minX + 8, y: infoRect.minY + 9, width: 20, height: 20)
        color.nsColor.setFill()
        NSBezierPath(roundedRect: swatch, xRadius: 4, yRadius: 4).fill()
        NSColor.white.withAlphaComponent(0.3).setStroke()
        let swatchBorder = NSBezierPath(roundedRect: swatch, xRadius: 4, yRadius: 4)
        swatchBorder.lineWidth = 1
        swatchBorder.stroke()

        let textMaxX = infoRect.maxX - 8
        let textMinX = infoRect.minX + 34
        let textWidth = max(40, textMaxX - textMinX)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: infoRect.insetBy(dx: 6, dy: 4)).addClip()
        // 字体与颜色文案走缓存：放大镜跟随光标每帧重绘，
        // 实测字体创建 ≈ 0.018 ms/次、颜色格式化同量级
        let hexFont = RenderFontCache.monospacedSystemFont(size: 11.5, weight: .semibold)
        let hexAttributes: [NSAttributedString.Key: Any] = [
            .font: hexFont,
            .foregroundColor: NSColor.white,
        ]
        let colorText = RenderColorTextCache.displayText(for: color)
        (colorText.hexUpper as NSString).draw(
            in: CGRect(x: textMinX, y: infoRect.minY + 4, width: textWidth, height: 14),
            withAttributes: hexAttributes
        )
        let metaFont = RenderFontCache.monospacedSystemFont(size: 9.5, weight: .regular)
        let metaAttributes: [NSAttributedString.Key: Any] = [
            .font: metaFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.5),
        ]
        let coordinateText = "\(Int(targetX)), \(Int(targetY)) px"
        (coordinateText as NSString).draw(
            in: CGRect(x: textMinX, y: infoRect.minY + 20, width: textWidth, height: 12),
            withAttributes: metaAttributes
        )
        (colorText.rgb as NSString).draw(
            in: CGRect(x: textMinX, y: infoRect.minY + 33, width: textWidth, height: 12),
            withAttributes: metaAttributes
        )
        NSGraphicsContext.restoreGraphicsState()
    }


    func drawToast(in context: CGContext) {
        guard let toastText else { return }
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let textSize = (toastText as NSString).size(withAttributes: attributes)
        let pillSize = CGSize(width: textSize.width + 30, height: textSize.height + 17)
        let rect = CGRect(
            x: (bounds.width - pillSize.width) / 2,
            y: 54,
            width: pillSize.width,
            height: pillSize.height
        )
        UITheme.drawBadge(
            text: toastText,
            font: font,
            textColor: NSColor.white,
            in: rect,
            fill: NSColor.controlAccentColor.withAlphaComponent(0.95),
            radius: 9,
            insets: CGSize(width: 15, height: 8.5)
        )
        _ = context
    }

}
