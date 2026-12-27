import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 本轮性能与动效改造的回归测试。
///
/// 守住三件事：
/// 1. **拖动期不整屏重绘** —— 局部脏区是 v1.3 起的硬约束，本轮把残留的几处整屏标脏也改掉了。
/// 2. **像素一致性不被破坏** —— 预览与导出必须逐像素一致，任何"为了快"的近似只能出现在拖动期。
/// 3. **缓存不改变结果** —— 指纹比较、排版缓存、字体缓存都只能省掉重复计算，不能改像素。
@MainActor
final class PerformanceRegressionTests: XCTestCase {
    private var window: NSWindow!
    private var canvas: SelectionCanvasView!
    private var captured: CapturedScreen!
    private var originalLastTool: Tool = .move
    private var originalShowMagnifier = true
    private var originalLineWidth: CGFloat = 4

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        originalLastTool = AppSettings.shared.lastTool
        originalShowMagnifier = AppSettings.shared.showMagnifier
        originalLineWidth = AppSettings.shared.toolLineWidth
        AppSettings.shared.lastTool = .move
        AppSettings.shared.showMagnifier = true
        AppSettings.shared.toolLineWidth = 4
        let screen = NSScreen.main ?? NSScreen.screens[0]
        captured = CapturedScreen(screen: screen, image: Self.makeImage(width: 1600, height: 1200), scale: 2)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        canvas = SelectionCanvasView(captured: captured, mode: .edit)
        canvas.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = canvas
    }

    override func tearDown() {
        AppSettings.shared.lastTool = originalLastTool
        AppSettings.shared.showMagnifier = originalShowMagnifier
        AppSettings.shared.toolLineWidth = originalLineWidth
        window?.close()
        canvas = nil
        window = nil
        captured = nil
        super.tearDown()
    }

    // MARK: - 拖动期不整屏重绘

    func testMouseEnteredDoesNotInvalidateWholeScreen() throws {
        // mouseEntered 之前走的是整屏 needsDisplay：每次进入画布都重绘全屏
        canvas.mouseEntered(with: try mouseEvent(.mouseMoved, at: CGPoint(x: 400, y: 300)))
        let rects = canvas.lastCursorInvalidationRects
        XCTAssertFalse(rects.isEmpty, "进入画布应标脏光标相关区域")
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertLessThan(
            area,
            canvas.bounds.width * canvas.bounds.height * 0.5,
            "进入画布只应重绘十字线与放大镜区域，不该整屏"
        )
    }

    func testMouseExitedDoesNotInvalidateWholeScreen() throws {
        canvas.mouseEntered(with: try mouseEvent(.mouseMoved, at: CGPoint(x: 400, y: 300)))
        canvas.mouseExited(with: try mouseEvent(.mouseMoved, at: CGPoint(x: 400, y: 300)))
        let rects = canvas.lastCursorInvalidationRects
        XCTAssertFalse(rects.isEmpty, "离开画布要清掉旧十字线")
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertLessThan(area, canvas.bounds.width * canvas.bounds.height * 0.5)
    }

    func testMouseExitedClearsWindowHighlight() throws {
        canvas.mouseEntered(with: try mouseEvent(.mouseMoved, at: CGPoint(x: 200, y: 200)))
        let highlight = CGRect(x: 40, y: 50, width: 120, height: 80)
        canvas.hoveredWindow = DetectedWindow(
            windowID: 1,
            ownerName: "Test",
            windowName: "Window",
            localRect: highlight,
            cocoaRect: .zero
        )
        canvas.mouseExited(with: try mouseEvent(.mouseMoved, at: CGPoint(x: 200, y: 200)))
        XCTAssertNil(canvas.hoveredWindow)
        XCTAssertTrue(
            canvas.lastDragInvalidationRects.contains { $0.intersects(highlight) },
            "离开画布要标脏旧窗口高亮，否则高亮会留在画面上"
        )
        let area = canvas.lastDragInvalidationRects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertLessThan(area, canvas.bounds.width * canvas.bounds.height * 0.5)
    }

    func testUpdatePointerFromSystemDoesNotInvalidateWholeScreen() throws {
        // updatePointerFromSystem 用的是系统真实鼠标位置：把画布铺满主屏才能命中
        let screen = NSScreen.main ?? NSScreen.screens[0]
        canvas.frame = screen.frame
        window.setContentSize(screen.frame.size)
        canvas.updatePointerFromSystem()
        let rects = canvas.lastCursorInvalidationRects
        XCTAssertFalse(rects.isEmpty)
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        XCTAssertLessThan(area, canvas.bounds.width * canvas.bounds.height * 0.5)
    }

    // MARK: - draw 尊重 dirtyRect

    func testDrawSkipsAnnotationLayerOutsideDirtyRect() throws {
        // 脏区落在选区之外时，不该重建标注位图（这是本轮 P2 的核心收益）
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        canvas.configureForSnapshot(
            selection: CGRect(x: 100, y: 100, width: 400, height: 300),
            annotations: [Annotation(kind: .rectangle(CGRect(x: 10, y: 10, width: 50, height: 40)), color: .red)],
            tool: .move,
            color: .red,
            lineWidth: 4,
            withToolbar: false
        )
        let before = canvas.annotationLayerRenderCount
        // 脏区在选区外的角落
        render(dirtyRect: CGRect(x: 600, y: 500, width: 40, height: 40))
        XCTAssertEqual(
            canvas.annotationLayerRenderCount,
            before,
            "脏区与选区不相交时不应重建标注位图"
        )
        // 脏区落进选区内则要重建
        render(dirtyRect: CGRect(x: 120, y: 120, width: 40, height: 40))
        XCTAssertGreaterThan(canvas.annotationLayerRenderCount, before)
    }

    func testDrawStillRendersFullCanvasWhenDirtyRectCoversEverything() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        canvas.configureForSnapshot(
            selection: CGRect(x: 100, y: 100, width: 400, height: 300),
            annotations: [Annotation(kind: .rectangle(CGRect(x: 10, y: 10, width: 50, height: 40)), color: .red)],
            tool: .move,
            color: .red,
            lineWidth: 4,
            withToolbar: false
        )
        let before = canvas.annotationLayerRenderCount
        render(dirtyRect: canvas.bounds)
        XCTAssertGreaterThan(canvas.annotationLayerRenderCount, before)
    }

    // MARK: - 拖动期模糊用近似、提交后用精确

    func testCommittedBlurStillMatchesFinalQuality() throws {
        // 拖动期用近似模糊换速度，但**提交后**必须回到与导出一致的高斯模糊
        let selection = CGRect(x: 50, y: 50, width: 300, height: 200)
        let blur = Annotation(kind: .blur(CGRect(x: 20, y: 20, width: 120, height: 80)), color: .red, lineWidth: 4)
        canvas.configureForSnapshot(
            selection: selection,
            annotations: [blur],
            tool: .move,
            color: .red,
            lineWidth: 4,
            withToolbar: false
        )
        let pixels = Geometry.pixelRect(for: selection, scale: captured.scale)
        let source = RenderSource(
            image: captured.image,
            originInImage: pixels.origin,
            pixelsPerPoint: captured.scale,
            selectionPixelSize: pixels.size
        )
        let committed = try XCTUnwrap(canvas.committedAnnotationLayer(for: selection, visibleAnnotations: [blur]))
        let direct = try XCTUnwrap(canvas.renderAnnotationCache([blur], selection: selection, source: source))
        XCTAssertEqual(committed.width, direct.width)
        XCTAssertEqual(committed.height, direct.height)
        // 提交结果与直接渲染必须逐像素一致（近似只允许出现在拖动期）
        let committedSampler = PixelSampler(image: committed)
        let directSampler = PixelSampler(image: direct)
        for y in stride(from: 0, to: committed.height, by: 7) {
            for x in stride(from: 0, to: committed.width, by: 7) {
                let a = committedSampler.color(at: CGPoint(x: x, y: y))
                let b = directSampler.color(at: CGPoint(x: x, y: y))
                XCTAssertEqual(a?.red ?? 0, b?.red ?? 0, accuracy: 0.02)
                XCTAssertEqual(a?.green ?? 0, b?.green ?? 0, accuracy: 0.02)
                XCTAssertEqual(a?.blue ?? 0, b?.blue ?? 0, accuracy: 0.02)
            }
        }
    }

    func testPreviewQualityBlurDiffersFromFinalQuality() throws {
        // 反向确认：两条路径确实不同（否则"拖动期用近似"就是没接上）
        // 底图必须有细节：纯色区域降采样与高斯模糊结果相同，测不出差异
        let detailed = Self.makeDetailedImage(width: 1600, height: 1200)
        let selection = CGRect(x: 0, y: 0, width: 300, height: 200)
        let blur = Annotation(kind: .blur(CGRect(x: 20, y: 20, width: 120, height: 80)), color: .red, lineWidth: 4)
        let source = RenderSource(
            image: detailed,
            originInImage: .zero,
            pixelsPerPoint: captured.scale
        )
        let preview = try XCTUnwrap(renderAnnotations([blur], selection: selection, source: source, quality: .preview))
        let final = try XCTUnwrap(renderAnnotations([blur], selection: selection, source: source, quality: .final))
        XCTAssertEqual(preview.width, final.width)
        XCTAssertEqual(preview.height, final.height)
        let previewSampler = PixelSampler(image: preview)
        let finalSampler = PixelSampler(image: final)
        var differences = 0
        for y in stride(from: 0, to: preview.height, by: 5) {
            for x in stride(from: 0, to: preview.width, by: 5) {
                let a = previewSampler.color(at: CGPoint(x: x, y: y))
                let b = finalSampler.color(at: CGPoint(x: x, y: y))
                if abs((a?.red ?? 0) - (b?.red ?? 0)) > 0.01 { differences += 1 }
            }
        }
        XCTAssertGreaterThan(differences, 0, "preview 与 final 应产生不同像素（拖动期走近似路径）")
    }

    // MARK: - 缓存不改变结果

    func testTextLayoutCacheMatchesTextMetrics() {
        let text = "这是一段用于测试排版缓存的中文文本"
        let fontSize: CGFloat = 18
        let wrapped = AnnotationRenderer.textLayout(for: text, fontSize: fontSize, wrapWidth: 120)
        let expectedLines = TextMetrics.wrappedLines(text, fontSize: fontSize, wrapWidth: 120)
        XCTAssertEqual(wrapped.lines, expectedLines)
        let expectedSize = TextMetrics.textSize(lines: expectedLines, fontSize: fontSize, wrapWidth: 120)
        XCTAssertEqual(wrapped.size.width, expectedSize.width, accuracy: 0.001)
        XCTAssertEqual(wrapped.size.height, expectedSize.height, accuracy: 0.001)
        // 再次取用必须命中同一结果
        let again = AnnotationRenderer.textLayout(for: text, fontSize: fontSize, wrapWidth: 120)
        XCTAssertEqual(again.lines, wrapped.lines)
        XCTAssertEqual(again.size, wrapped.size)
    }

    func testTextLayoutCacheSeparatesDifferentWrapWidths() {
        let text = "折行宽度不同则结果不同"
        let narrow = AnnotationRenderer.textLayout(for: text, fontSize: 16, wrapWidth: 60)
        let wide = AnnotationRenderer.textLayout(for: text, fontSize: 16, wrapWidth: 240)
        XCTAssertNotEqual(narrow.lines, wide.lines)
    }

    func testPreviewAndExportUseIndependentCIContexts() {
        // 预览与导出各持一份 CIContext：共用会互相阻塞
        XCTAssertFalse(
            AnnotationRenderer.previewCIContext === AnnotationRenderer.exportCIContext,
            "预览与导出不应共用同一个 CIContext"
        )
    }

    func testComposeBlurUsesExportCIContext() {
        AnnotationRenderer.testingResetBlurCIContextProbe()
        let image = Self.makeImage(width: 200, height: 120)
        let blur = Annotation(
            kind: .blur(CGRect(x: 10, y: 10, width: 80, height: 50)),
            color: .white,
            lineWidth: 4
        )
        let composed = ImageComposer.compose(
            baseImage: image,
            selectionRect: CGRect(x: 0, y: 0, width: 100, height: 60),
            screenScale: 2,
            annotations: [blur]
        )
        XCTAssertNotNil(composed)
        XCTAssertTrue(
            AnnotationRenderer.testingLastBlurCIContext === AnnotationRenderer.exportCIContext,
            "导出合成必须把高斯模糊交给 exportCIContext"
        )
    }

    func testDrawingBlurSkipsCIContextUntilCommit() throws {
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 420))
        canvas.tool = .blur
        AnnotationRenderer.testingResetBlurCIContextProbe()
        sendMouse(.leftMouseDown, at: CGPoint(x: 140, y: 140))
        sendMouse(.leftMouseDragged, at: CGPoint(x: 360, y: 300))
        render(dirtyRect: canvas.bounds)
        XCTAssertNil(
            AnnotationRenderer.testingLastBlurCIContext,
            "拖动绘制模糊应走降采样，不能调用 CIContext"
        )

        sendMouse(.leftMouseUp, at: CGPoint(x: 360, y: 300))
        AnnotationRenderer.testingResetBlurCIContextProbe()
        render(dirtyRect: canvas.bounds)
        XCTAssertTrue(
            AnnotationRenderer.testingLastBlurCIContext === AnnotationRenderer.previewCIContext,
            "松手提交后画布正式质量应走预览 CIContext，而不是导出那一份"
        )
    }

    func testMovingBlurSkipsCIContextWhileDragging() throws {
        drag(from: CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 420))
        canvas.tool = .move
        canvas.annotations = [
            Annotation(
                kind: .blur(CGRect(x: 40, y: 40, width: 120, height: 80)),
                color: .white,
                lineWidth: 4
            )
        ]
        AnnotationRenderer.testingResetBlurCIContextProbe()
        // 选区原点 (80, 80)，模糊在视图里的中心大约是 (180, 160)
        sendMouse(.leftMouseDown, at: CGPoint(x: 180, y: 160))
        sendMouse(.leftMouseDragged, at: CGPoint(x: 220, y: 190))
        render(dirtyRect: canvas.bounds)
        XCTAssertNotNil(canvas.movingAnnotationOverlay, "应在拖动这块模糊，而不是在挪选区")
        XCTAssertNil(
            AnnotationRenderer.testingLastBlurCIContext,
            "拖动已有模糊应走降采样，不能调用 CIContext"
        )
    }

    func testGeometryHandleHitMatchesDictionaryBasedHitTest() {
        // 手柄命中改成无分配实现后，结果必须与原口径一致
        let rect = CGRect(x: 100, y: 100, width: 200, height: 150)
        let expected = Geometry.handleRects(for: rect, size: 7)
        for handle in ResizeHandle.allCasesForTesting {
            let anchor: CGPoint
            switch handle {
            case .topLeft: anchor = CGPoint(x: rect.minX, y: rect.minY)
            case .top: anchor = CGPoint(x: rect.midX, y: rect.minY)
            case .topRight: anchor = CGPoint(x: rect.maxX, y: rect.minY)
            case .right: anchor = CGPoint(x: rect.maxX, y: rect.midY)
            case .bottomRight: anchor = CGPoint(x: rect.maxX, y: rect.maxY)
            case .bottom: anchor = CGPoint(x: rect.midX, y: rect.maxY)
            case .bottomLeft: anchor = CGPoint(x: rect.minX, y: rect.maxY)
            case .left: anchor = CGPoint(x: rect.minX, y: rect.midY)
            }
            guard let expectedRect = expected[handle] else { continue }
            let center = CGPoint(x: expectedRect.midX, y: expectedRect.midY)
            XCTAssertEqual(
                Geometry.handleHit(at: center, in: rect, tolerance: 8),
                handle,
                "\(handle) 的命中中心应命中自身"
            )
            // 锚点也在热区内
            XCTAssertEqual(
                Geometry.handleHit(at: anchor, in: rect, tolerance: 8),
                handle,
                "\(handle) 的锚点应命中自身"
            )
        }
    }

    // MARK: - 历史网格增量更新

    func testHistoryGridReusesCardViewsOnIncrementalRebuild() {
        let grid = HistoryGridView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let entries = (0..<5).map { makeEntry(index: $0) }
        grid.rebuild(entries: entries) { _ in nil }
        XCTAssertEqual(grid.cards.count, 5)
        let originalIdentities = grid.cards.map { ObjectIdentifier($0) }

        // 只在尾部追加一条：前 5 张卡片应当被复用
        var appended = entries
        appended.append(makeEntry(index: 5))
        grid.rebuild(entries: appended) { _ in nil }
        XCTAssertEqual(grid.cards.count, 6)
        XCTAssertEqual(
            grid.cards.prefix(5).map { ObjectIdentifier($0) },
            originalIdentities,
            "增量刷新应复用已有卡片视图，而不是全部重建"
        )
        XCTAssertEqual(grid.cards.count, grid.subviews.count, "视图树里不该残留已移除的卡片")
    }

    func testHistoryGridRemovesStaleCards() {
        let grid = HistoryGridView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let entries = (0..<4).map { makeEntry(index: $0) }
        grid.rebuild(entries: entries) { _ in nil }
        // 删掉中间一条：其余卡片应复用，被删的卡片应移出视图树
        var remaining = entries
        remaining.remove(at: 1)
        grid.rebuild(entries: remaining) { _ in nil }
        XCTAssertEqual(grid.cards.count, 3)
        XCTAssertEqual(grid.subviews.count, 3, "被删除的卡片应移出视图树")
        XCTAssertEqual(grid.cards.map { $0.entry.id }, remaining.map { $0.id })
        // 复用卡片的序号要跟着更新
        XCTAssertEqual(grid.cards.map { $0.index }, [0, 1, 2])
    }

    // MARK: - 工具栏与文字框动效

    func testToolbarAppearanceAnimationEndsAtOpaque() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        let toolbar = try XCTUnwrap(canvas.toolbar)
        XCTAssertEqual(toolbar.layer?.opacity, 1, "模型终态必须是不透明，否则淡入后工具栏会看不见")
        XCTAssertNotNil(
            toolbar.layer?.animation(forKey: "mypaste.fadeIn"),
            "工具栏出现应播放淡入动画"
        )
    }

    func testTextEditorAppearanceAnimationEndsAtOpaque() throws {
        drag(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400))
        // ⌘T 只是选中文字工具，再点一下画布才会出现输入框
        press("t", keyCode: 17, modifiers: [.command])
        XCTAssertEqual(canvas.tool, .text)
        sendMouse(.leftMouseDown, at: CGPoint(x: 200, y: 200))
        sendMouse(.leftMouseUp, at: CGPoint(x: 200, y: 200))
        let box = try XCTUnwrap(canvas.textEditingBox)
        XCTAssertEqual(box.layer?.opacity, 1)
        XCTAssertNotNil(box.layer?.animation(forKey: "mypaste.fadeIn"))
    }

    // MARK: - 辅助

    private func makeEntry(index: Int) -> HistoryEntry {
        HistoryEntry(
            id: "entry-\(index)",
            url: URL(fileURLWithPath: "/tmp/mypaste-test-\(index).png"),
            thumbnailURL: URL(fileURLWithPath: "/tmp/mypaste-test-\(index)-thumb.jpg"),
            createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
            pixelSize: CGSize(width: 100, height: 80),
            fileSize: 1024
        )
    }

    /// 在指定脏区内渲染画布
    private func render(dirtyRect: CGRect) {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(canvas.bounds.width * 2),
            pixelsHigh: Int(canvas.bounds.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = canvas.bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        canvas.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 用指定质量渲染一段标注
    private func renderAnnotations(
        _ annotations: [Annotation],
        selection: CGRect,
        source: RenderSource,
        quality: AnnotationRenderer.Quality
    ) -> CGImage? {
        let pixelSize = Geometry.pixelRect(for: selection, scale: source.pixelsPerPoint)
        let width = max(1, Int(pixelSize.width))
        let height = max(1, Int(pixelSize.height))
        let colorSpace = source.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.scaleBy(x: source.pixelsPerPoint, y: source.pixelsPerPoint)
        AnnotationRenderer.draw(
            annotations: annotations,
            in: context,
            selectionSize: selection.size,
            source: source,
            quality: quality
        )
        return context.makeImage()
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        let windowPoint = CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 600) - point.y)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
    }

    private func drag(from: CGPoint, to: CGPoint) {
        sendMouse(.leftMouseDown, at: from)
        sendMouse(.leftMouseDragged, at: to)
        sendMouse(.leftMouseUp, at: to)
    }

    private func sendMouse(_ type: NSEvent.EventType, at point: CGPoint) {
        let windowPoint = CGPoint(x: point.x, y: (window.contentView?.bounds.height ?? 600) - point.y)
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else { return }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: break
        }
    }

    private func press(_ character: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: String(character),
            charactersIgnoringModifiers: String(character),
            isARepeat: false,
            keyCode: keyCode
        ) else { return }
        canvas.keyDown(with: event)
    }

    /// 有高频细节的底图：降采样近似与高斯模糊在纯色区结果相同，测差异必须用这种
    private static func makeDetailedImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                let isEven = ((x / 8) + (y / 8)) % 2 == 0
                context.setFillColor((isEven ? NSColor.black : NSColor.white).cgColor)
                context.fill(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
        return context.makeImage()!
    }

    private static func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.systemRed.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        return context.makeImage()!
    }
}

private extension ResizeHandle {
    /// 供测试枚举全部手柄
    static var allCasesForTesting: [ResizeHandle] {
        [.topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left]
    }
}
