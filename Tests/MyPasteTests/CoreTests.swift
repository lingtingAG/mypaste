import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MyPasteCore

final class CoreTests: XCTestCase {
    // MARK: - Geometry

    func testNormalizedSelectionRect() {
        let rect = Geometry.selectionRect(
            from: CGPoint(x: 120, y: 80),
            to: CGPoint(x: 20, y: 10),
            in: CGRect(x: 0, y: 0, width: 200, height: 100)
        )
        XCTAssertEqual(rect, CGRect(x: 20, y: 10, width: 100, height: 70))
    }

    func testSelectionRectClampsToBounds() {
        let rect = Geometry.selectionRect(
            from: CGPoint(x: -20, y: -10),
            to: CGPoint(x: 150, y: 200),
            in: CGRect(x: 0, y: 0, width: 100, height: 100)
        )
        XCTAssertEqual(rect, CGRect(x: 0, y: 0, width: 100, height: 100))
    }

    func testHandleHit() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        XCTAssertEqual(Geometry.handleHit(at: CGPoint(x: 100, y: 100), in: rect), .topLeft)
        XCTAssertEqual(Geometry.handleHit(at: CGPoint(x: 300, y: 150), in: rect), .right)
        XCTAssertEqual(Geometry.handleHit(at: CGPoint(x: 200, y: 200), in: rect), .bottom)
        XCTAssertNil(Geometry.handleHit(at: CGPoint(x: 200, y: 150), in: rect))
    }

    func testHandleHitCornerPriorityWithLargeTolerance() {
        // 小选区 + 大 tolerance 时角与边热区重叠，角必须优先且结果稳定
        let rect = CGRect(x: 100, y: 100, width: 20, height: 20)
        for _ in 0..<10 {
            XCTAssertEqual(Geometry.handleHit(at: CGPoint(x: 100, y: 100), in: rect, tolerance: 15), .topLeft)
            XCTAssertEqual(Geometry.handleHit(at: CGPoint(x: 120, y: 120), in: rect, tolerance: 15), .bottomRight)
        }
    }

    func testResizeRectMinimumSizeAndBounds() {
        let rect = CGRect(x: 100, y: 100, width: 100, height: 100)
        let resized = Geometry.resizedRect(
            rect,
            handle: .topLeft,
            to: CGPoint(x: 250, y: 250),
            in: CGRect(x: 0, y: 0, width: 400, height: 400),
            minSize: 8
        )
        XCTAssertEqual(resized, CGRect(x: 192, y: 192, width: 8, height: 8))
    }

    func testMovedRectStaysInsideBounds() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 50)
        let moved = Geometry.movedRect(rect, by: CGPoint(x: -100, y: 500), in: CGRect(x: 0, y: 0, width: 200, height: 100))
        XCTAssertEqual(moved, CGRect(x: 0, y: 50, width: 100, height: 50))
    }

    func testPixelRectRounding() {
        let rect = Geometry.pixelRect(
            for: CGRect(x: 10.2, y: 20.7, width: 100.1, height: 50.2),
            scale: 2
        )
        XCTAssertEqual(rect, CGRect(x: 20, y: 41, width: 201, height: 101))
    }

    func testPointRectInvertsPixelRectWithinHalfPixel() {
        let rect = CGRect(x: 5.25, y: 7.4, width: 100.5, height: 40.25)
        let scale: CGFloat = 1.5
        let pixel = Geometry.pixelRect(for: rect, scale: scale)
        let restored = Geometry.pointRect(for: pixel, scale: scale)
        let tolerance = 0.5 / scale + 1e-9
        XCTAssertEqual(restored.minX, rect.minX, accuracy: tolerance)
        XCTAssertEqual(restored.minY, rect.minY, accuracy: tolerance)
        XCTAssertEqual(restored.maxX, rect.maxX, accuracy: tolerance)
        XCTAssertEqual(restored.maxY, rect.maxY, accuracy: tolerance)
        // scale 非法时退回空矩形，避免除零
        XCTAssertEqual(Geometry.pointRect(for: pixel, scale: 0), .zero)
    }

    func testDistanceToSegment() {
        let distance = Geometry.distance(
            from: CGPoint(x: 0, y: 5),
            toSegment: CGPoint(x: -10, y: 0),
            CGPoint(x: 10, y: 0)
        )
        XCTAssertEqual(distance, 5, accuracy: 0.001)
    }

    // MARK: - Color and clipboard parsing

    func testHexColorParsing() {
        XCTAssertEqual(RGBAColor(hexString: "#FF0000")?.hexString, "#FF0000")
        XCTAssertEqual(RGBAColor(hexString: "#0f0")?.hexString, "#00FF00")
        XCTAssertEqual(try XCTUnwrap(RGBAColor(hexString: "#11223380")).alpha, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertNil(RGBAColor(hexString: "not-a-color"))
    }

    func testClipboardColorParsing() {
        XCTAssertEqual(ClipboardCard.parseColor("#00A3FF")?.hexString, "#00A3FF")
        XCTAssertEqual(ClipboardCard.parseColor("rgb(255, 0, 0)")?.hexString, "#FF0000")
        XCTAssertEqual(ClipboardCard.parseColor("rgba(0, 255, 0, 0.5)")?.alpha ?? 0, 0.5, accuracy: 0.001)
        // CSS 允许 alpha 使用百分比，解析失败不应静默回退为不透明
        XCTAssertEqual(ClipboardCard.parseColor("rgba(0, 255, 0, 50%)")?.alpha ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNil(ClipboardCard.parseColor("rgba(0, 255, 0, abc)"))
        XCTAssertEqual(ClipboardCard.parseColor("0x336699")?.hexString, "#336699")
        XCTAssertEqual(ClipboardCard.parseColor("红色")?.hexString, RGBAColor.red.hexString)
        XCTAssertNil(ClipboardCard.parseColor("123456"))
        XCTAssertNil(ClipboardCard.parseColor("hello world"))
    }

    func testColorCardRendering() throws {
        let card = try XCTUnwrap(ClipboardCard.makeColorCard(color: .blue, rawText: "#0A84FF"))
        XCTAssertEqual(card.image.width, 880)
        XCTAssertEqual(card.image.height, 400)
        XCTAssertEqual(card.displaySize, CGSize(width: 440, height: 200))
        XCTAssertNotNil(ImageExporter.pngData(card.image))
    }

    func testTextCardRendering() throws {
        let card = try XCTUnwrap(ClipboardCard.make(from: "Hello MyPaste\n第二行文本，用于验证自动换行和圆角卡片渲染。"))
        XCTAssertGreaterThan(card.image.width, 200)
        XCTAssertGreaterThan(card.image.height, 40)
        XCTAssertEqual(card.image.width, Int(card.displaySize.width * 2))
    }

    // MARK: - Shortcuts

    func testShortcutDisplayStrings() {
        XCTAssertEqual(Shortcut.capture.displayString, "F1")
        XCTAssertEqual(Shortcut.pin.displayString, "F3")
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: UInt32(cmdKey) | UInt32(shiftKey)).displayString, "⇧⌘A")
    }

    func testShortcutFromEventFiltersInvalidKeys() throws {
        let letter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command, .shift],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_A)
        ))
        let shortcut = try XCTUnwrap(Shortcut.from(event: letter))
        XCTAssertEqual(shortcut.keyCode, UInt32(kVK_ANSI_A))
        XCTAssertTrue(shortcut.hasCommand)
        XCTAssertTrue(shortcut.hasShift)
        XCTAssertFalse(shortcut.hasOption)

        // 纯修饰键不能作为快捷键
        let modifier = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: UInt16(kVK_Command)
        ))
        XCTAssertNil(Shortcut.from(event: modifier))
    }

    func testShortcutCodableRoundTrip() throws {
        let shortcut = Shortcut(keyCode: 15, modifiers: UInt32(optionKey))
        let data = try JSONEncoder().encode(shortcut)
        XCTAssertEqual(try JSONDecoder().decode(Shortcut.self, from: data), shortcut)
    }

    // MARK: - Image composition

    func testAverageColorOrientation() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 20,
            height: 20,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        let topColor = try XCTUnwrap(AnnotationRenderer.averageColor(of: image, at: CGPoint(x: 10, y: 2)))
        let bottomColor = try XCTUnwrap(AnnotationRenderer.averageColor(of: image, at: CGPoint(x: 10, y: 17)))
        XCTAssertGreaterThan(topColor.red, 0.8)
        XCTAssertLessThan(topColor.blue, 0.2)
        XCTAssertGreaterThan(bottomColor.blue, 0.8)
        XCTAssertLessThan(bottomColor.red, 0.2)
    }

    func testComposeWithoutAnnotationsCrops() throws {
        let image = try makeTestImage(width: 800, height: 600)
        let cropped = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: CGRect(x: 50, y: 40, width: 200, height: 100),
            screenScale: 2,
            annotations: []
        ))
        XCTAssertEqual(cropped.width, 400)
        XCTAssertEqual(cropped.height, 200)
    }

    func testComposeFractionalSelectionHasOpaqueEdges() throws {
        let image = try makeTestImage(width: 400, height: 300)
        let annotation = Annotation(
            kind: .rectangle(CGRect(x: 10, y: 10, width: 40, height: 30)),
            color: .green,
            lineWidth: 4
        )
        // 分数选区 + 非整数 scale：pixelRect 比 selection.size*scale 多出的像素不得留透明缝
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: CGRect(x: 10.3, y: 20.7, width: 100.2, height: 50.5),
            screenScale: 1.5,
            annotations: [annotation]
        ))
        let sampler = PixelSampler(image: composed)
        let edgePoints = [
            CGPoint(x: composed.width - 1, y: 0),
            CGPoint(x: 0, y: composed.height - 1),
            CGPoint(x: composed.width - 1, y: composed.height - 1),
            CGPoint(x: composed.width - 1, y: composed.height / 2),
            CGPoint(x: composed.width / 2, y: composed.height - 1),
        ]
        for point in edgePoints {
            let color = try XCTUnwrap(sampler.color(at: point))
            XCTAssertEqual(color.alpha, 1, accuracy: 0.01, "边缘像素 \(point) 不应透明")
        }
    }

    func testCropClampsSelectionToImageBounds() throws {
        let image = try makeTestImage(width: 40, height: 30)
        // 选区越出图像左上角：裁剪结果必须收缩到图像范围内
        let cropped = try XCTUnwrap(ImageComposer.crop(
            image,
            selectionRect: CGRect(x: -10, y: -10, width: 30, height: 20),
            scale: 2
        ))
        XCTAssertEqual(cropped.width, 40)
        XCTAssertEqual(cropped.height, 20)
        // 完全越界返回 nil，而不是空图
        XCTAssertNil(ImageComposer.crop(
            image,
            selectionRect: CGRect(x: 100, y: 100, width: 20, height: 20),
            scale: 1
        ))
    }

    func testComposeRectangleDrawsOutlineOnly() throws {
        let image = try makeTestImage(width: 400, height: 300)
        let annotation = Annotation(
            kind: .rectangle(CGRect(x: 20, y: 20, width: 100, height: 60)),
            color: .green,
            lineWidth: 4
        )
        let selection = CGRect(x: 10, y: 10, width: 200, height: 150)
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: selection,
            screenScale: 2,
            annotations: [annotation]
        ))
        let plain = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: selection,
            screenScale: 2,
            annotations: []
        ))
        XCTAssertEqual(composed.width, 380)
        XCTAssertEqual(composed.height, 280)

        // 矩形用于框选：内部必须与底图逐通道一致，只有描边处有笔迹
        let inside = CGPoint(x: 140, y: 100)
        let insideAnnotated = try XCTUnwrap(AnnotationRenderer.averageColor(of: composed, at: inside))
        let insidePlain = try XCTUnwrap(AnnotationRenderer.averageColor(of: plain, at: inside))
        XCTAssertEqual(insideAnnotated.red, insidePlain.red, accuracy: 0.02)
        XCTAssertEqual(insideAnnotated.green, insidePlain.green, accuracy: 0.02)
        XCTAssertEqual(insideAnnotated.blue, insidePlain.blue, accuracy: 0.02)

        let border = CGPoint(x: 40, y: 60)
        let borderAnnotated = try XCTUnwrap(AnnotationRenderer.averageColor(of: composed, at: border))
        let borderPlain = try XCTUnwrap(AnnotationRenderer.averageColor(of: plain, at: border))
        XCTAssertGreaterThan(
            abs(borderAnnotated.green - borderPlain.green) + abs(borderAnnotated.red - borderPlain.red),
            0.1,
            "描边处必须画上标注颜色"
        )
    }

    func testTextAnnotationHasTransparentBackground() throws {
        let background = RGBAColor(red: 0.12, green: 0.45, blue: 0.78)
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 180,
            height: 90,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(background.nsColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 180, height: 90))
        let image = try XCTUnwrap(context.makeImage())
        let annotation = Annotation(
            kind: .text(origin: CGPoint(x: 20, y: 20), string: "Hi", fontSize: 24, wrapWidth: nil),
            color: .red,
            lineWidth: 4
        )
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: CGRect(x: 0, y: 0, width: 180, height: 90),
            screenScale: 1,
            annotations: [annotation]
        ))
        let padding = try XCTUnwrap(
            AnnotationRenderer.averageColor(of: composed, at: CGPoint(x: 22, y: 35))
        )
        XCTAssertEqual(padding.red, background.red, accuracy: 0.03)
        XCTAssertEqual(padding.green, background.green, accuracy: 0.03)
        XCTAssertEqual(padding.blue, background.blue, accuracy: 0.03)
    }

    func testMultilineTextSizeGrowsByLineAndKeepsSingleLineMetrics() {
        let fontSize: CGFloat = 20
        let single = TextMetrics.textSize("Hello", fontSize: fontSize)
        let manual = ("Hello" as NSString).size(withAttributes: [.font: TextMetrics.font(size: fontSize)])
        XCTAssertEqual(single.width, ceil(manual.width), accuracy: 0.01)
        XCTAssertEqual(single.height, ceil(max(manual.height, fontSize)), accuracy: 0.01)

        let two = TextMetrics.textSize("Hello\nHello", fontSize: fontSize)
        XCTAssertGreaterThan(two.height, single.height + 8)
        XCTAssertEqual(two.width, single.width, accuracy: 0.01)
    }

    func testCRLFParagraphsDoNotInsertExtraBlankLines() {
        let lf = TextMetrics.paragraphs(in: "A\nB")
        let crlf = TextMetrics.paragraphs(in: "A\r\nB")
        let cr = TextMetrics.paragraphs(in: "A\rB")
        XCTAssertEqual(lf, ["A", "B"])
        XCTAssertEqual(crlf, ["A", "B"])
        XCTAssertEqual(cr, ["A", "B"])
        let fontSize: CGFloat = 20
        XCTAssertEqual(
            TextMetrics.textSize("A\r\nB", fontSize: fontSize).height,
            TextMetrics.textSize("A\nB", fontSize: fontSize).height,
            accuracy: 0.01
        )
        XCTAssertEqual(TextMetrics.wrappedLines("A\r\nB", fontSize: fontSize, wrapWidth: nil), ["A", "B"])
    }

    func testWrapWidthIfNeededOnlyWhenTextActuallyWraps() throws {
        let fontSize: CGFloat = 20
        let layout: CGFloat = 200
        XCTAssertNil(TextMetrics.wrapWidthIfNeeded("Hi", fontSize: fontSize, layoutWidth: layout))
        XCTAssertEqual(
            try XCTUnwrap(TextMetrics.wrapWidthIfNeeded("A\nB", fontSize: fontSize, layoutWidth: layout)),
            layout,
            accuracy: 0.01
        )
        let long = String(repeating: "WrappingText ", count: 12)
        XCTAssertEqual(
            try XCTUnwrap(TextMetrics.wrapWidthIfNeeded(long, fontSize: fontSize, layoutWidth: layout)),
            layout,
            accuracy: 0.01
        )
        let tight = TextMetrics.textSize("Hi", fontSize: fontSize)
        let padded = TextMetrics.textSize("Hi", fontSize: fontSize, wrapWidth: layout)
        XCTAssertEqual(tight.width, padded.width, accuracy: 0.01)
        XCTAssertLessThan(tight.width, 80)
    }

    func testWrappedTextMetricsMatchHitTestAndStayNarrow() {
        let text = String(repeating: "HelloWorld ", count: 10)
        let fontSize: CGFloat = 18
        let wrap: CGFloat = 90
        let single = TextMetrics.textSize(text, fontSize: fontSize)
        let wrapped = TextMetrics.textSize(text, fontSize: fontSize, wrapWidth: wrap)
        XCTAssertGreaterThan(wrapped.height, single.height)
        XCTAssertLessThanOrEqual(wrapped.width, ceil(wrap))
        XCTAssertGreaterThan(wrapped.width, wrap * 0.4)
        XCTAssertGreaterThan(TextMetrics.wrappedLines(text, fontSize: fontSize, wrapWidth: wrap).count, 1)

        let annotation = Annotation(
            kind: .text(origin: CGPoint(x: 4, y: 4), string: text, fontSize: fontSize, wrapWidth: wrap),
            color: .red
        )
        let rect = annotation.contentBounds
        XCTAssertLessThanOrEqual(rect.width, wrap + TextMetrics.padding.width * 2 + 0.5)
        XCTAssertGreaterThan(rect.width, wrap * 0.4)
        XCTAssertGreaterThan(rect.height, single.height + TextMetrics.padding.height * 2)
        XCTAssertTrue(annotation.hitTest(CGPoint(x: rect.midX, y: rect.maxY - 6)))
        XCTAssertFalse(annotation.hitTest(CGPoint(x: rect.midX, y: rect.maxY + 20)))
    }

    func testAnnotationTranslateAndResizePreserveKind() {
        let original = Annotation(kind: .rectangle(CGRect(x: 10, y: 20, width: 40, height: 20)), color: .red, lineWidth: 4)
        let moved = original.translated(by: CGPoint(x: 5, y: -3))
        guard case let .rectangle(rect) = moved.kind else {
            return XCTFail("Expected rectangle")
        }
        XCTAssertEqual(rect, CGRect(x: 15, y: 17, width: 40, height: 20))

        let resized = original.mapped(
            from: original.contentBounds,
            to: CGRect(x: 10, y: 20, width: 80, height: 40)
        )
        guard case let .rectangle(bigger) = resized.kind else {
            return XCTFail("Expected rectangle")
        }
        XCTAssertEqual(bigger.width, 80, accuracy: 0.01)
        XCTAssertEqual(bigger.height, 40, accuracy: 0.01)
    }

    func testMappingUnwrappedTextHorizontallyCreatesWrapWidth() throws {
        let text = Annotation(
            kind: .text(origin: CGPoint(x: 10, y: 20), string: "Hello World Hello World", fontSize: 20, wrapWidth: nil),
            color: .red
        )
        let bounds = text.contentBounds
        let wider = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width * 1.4, height: bounds.height)
        XCTAssertEqual(text.mapped(from: bounds, to: wider), text, "拉宽未折行文本应保持原几何")

        let narrower = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width * 0.4, height: bounds.height)
        let resized = text.mapped(from: bounds, to: narrower)
        guard case let .text(origin, string, fontSize, wrapWidth) = resized.kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(string, "Hello World Hello World")
        XCTAssertEqual(origin.x, bounds.minX, accuracy: 0.5)
        let wrap = try XCTUnwrap(wrapWidth)
        XCTAssertLessThan(wrap, bounds.width)
        XCTAssertGreaterThan(
            TextMetrics.textSize(string, fontSize: fontSize, wrapWidth: wrap).height,
            TextMetrics.textSize(string, fontSize: 20).height
        )
    }


    func testAllAnnotationTypesRenderWithoutCrash() throws {
        let image = try makeTestImage(width: 600, height: 400)
        let annotations: [Annotation] = [
            Annotation(kind: .rectangle(CGRect(x: 10, y: 10, width: 80, height: 40)), color: .red),
            Annotation(kind: .ellipse(CGRect(x: 100, y: 10, width: 80, height: 40)), color: .blue),
            Annotation(kind: .arrow(from: CGPoint(x: 10, y: 80), to: CGPoint(x: 140, y: 140)), color: .orange),
            Annotation(kind: .pen(points: [CGPoint(x: 20, y: 150), CGPoint(x: 40, y: 140), CGPoint(x: 80, y: 180)]), color: .purple),
            Annotation(kind: .marker(points: [CGPoint(x: 30, y: 210), CGPoint(x: 160, y: 210)]), color: .yellow),
            Annotation(kind: .text(origin: CGPoint(x: 20, y: 240), string: "Hello 截图", fontSize: 20, wrapWidth: nil), color: .red),
            Annotation(kind: .mosaic(points: [CGPoint(x: 210, y: 50), CGPoint(x: 290, y: 50)]), color: .red, mosaicMode: .pixel),
            Annotation(kind: .blur(CGRect(x: 300, y: 20, width: 100, height: 80)), color: .red),
            Annotation(kind: .number(center: CGPoint(x: 250, y: 160), value: 1), color: .red),
        ]
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: CGRect(x: 0, y: 0, width: 300, height: 200),
            screenScale: 2,
            annotations: annotations
        ))
        XCTAssertEqual(composed.width, 600)
        XCTAssertEqual(composed.height, 400)
        XCTAssertNotNil(ImageExporter.pngData(composed))
    }

    func testMosaicAndBlurSampleCorrectRegion() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 400,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 100, width: 400, height: 100))
        let image = try XCTUnwrap(context.makeImage())

        let annotations = [
            Annotation(kind: .mosaic(points: [CGPoint(x: 20, y: 30), CGPoint(x: 100, y: 30)]), color: .green, lineWidth: 4, mosaicMode: .pixel),
            Annotation(kind: .blur(CGRect(x: 10, y: 110, width: 100, height: 50)), color: .green, lineWidth: 4),
        ]
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: CGRect(x: 0, y: 0, width: 400, height: 200),
            screenScale: 1,
            annotations: annotations
        ))
        XCTAssertEqual(composed.width, 400)
        XCTAssertEqual(composed.height, 200)
        let mosaicCenter = try XCTUnwrap(AnnotationRenderer.averageColor(of: composed, at: CGPoint(x: 50, y: 30)))
        let blurCenter = try XCTUnwrap(AnnotationRenderer.averageColor(of: composed, at: CGPoint(x: 50, y: 130)))
        XCTAssertGreaterThan(mosaicCenter.red, 0.8)
        XCTAssertLessThan(mosaicCenter.blue, 0.2)
        XCTAssertGreaterThan(blurCenter.blue, 0.8)
        XCTAssertLessThan(blurCenter.red, 0.2)
    }

    func testMosaicSelectionFollowsPaintedCurveInsteadOfControlPolygon() throws {
        let stroke = Annotation(
            kind: .mosaic(points: [
                CGPoint(x: 20, y: 20), CGPoint(x: 180, y: 20), CGPoint(x: 180, y: 180),
            ]),
            lineWidth: 4,
            mosaicMode: .pixel
        )
        let context = try XCTUnwrap(BitmapContext.make(width: 200, height: 200, colorSpace: CGColorSpaceCreateDeviceRGB()))
        context.translateBy(x: 0, y: 200)
        context.scaleBy(x: 1, y: -1)
        let source = RenderSource(image: try makeTestImage(width: 200, height: 200), pixelsPerPoint: 1)
        AnnotationRenderer.draw(annotation: stroke, in: context, source: source)
        let sampler = PixelSampler(image: try XCTUnwrap(context.makeImage()))
        let painted = CGPoint(x: 140, y: 40)
        let unpainted = CGPoint(x: 180, y: 20)
        XCTAssertGreaterThan(try XCTUnwrap(sampler.color(at: painted)).alpha, 0.99)
        XCTAssertLessThan(try XCTUnwrap(sampler.color(at: unpainted)).alpha, 0.01)
        XCTAssertTrue(stroke.hitTestForSelection(painted))
        XCTAssertFalse(stroke.hitTestForSelection(unpainted))
    }

    func testComposeFractionalScaleMatchesPixelRect() throws {
        let image = try makeTestImage(width: 600, height: 400)
        let selection = CGRect(x: 10.3, y: 20.7, width: 100.2, height: 50.5)
        let composed = try XCTUnwrap(ImageComposer.compose(
            baseImage: image,
            selectionRect: selection,
            screenScale: 1.5,
            annotations: []
        ))
        let expected = Geometry.pixelRect(for: selection, scale: 1.5)
        XCTAssertEqual(composed.width, Int(expected.width))
        XCTAssertEqual(composed.height, Int(expected.height))
        XCTAssertEqual(composed.width, 151)
    }

    func testAnnotationHitTesting() {
        let annotation = Annotation(kind: .rectangle(CGRect(x: 10, y: 10, width: 100, height: 50)))
        XCTAssertTrue(annotation.hitTest(CGPoint(x: 60, y: 30)))
        XCTAssertFalse(annotation.hitTest(CGPoint(x: 300, y: 300)))

        let arrow = Annotation(kind: .arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 100)))
        XCTAssertTrue(arrow.hitTest(CGPoint(x: 50, y: 52)))
        XCTAssertFalse(arrow.hitTest(CGPoint(x: 10, y: 90)))
    }

    // MARK: - History

    func testHistoryRecordListAndPrune() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 120, height: 80)

        for _ in 0..<3 {
            _ = try store.recordSync(image, limit: 2)
        }

        let entries = store.entries()
        XCTAssertEqual(entries.count, 2)
        for entry in entries {
            XCTAssertTrue(FileManager.default.fileExists(atPath: entry.url.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: entry.thumbnailURL.path))
            XCTAssertEqual(entry.pixelSize, CGSize(width: 120, height: 80))
        }
    }

    func testHistoryThumbnailIsJPEGAndSmallerThanPNG() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        // 带噪点的图才能体现 PNG 与 JPEG 的体积差异
        let image = try makeNoisyTestImage(width: 800, height: 600)
        let entry = try store.recordSync(image, limit: 10)

        XCTAssertEqual(
            entry.thumbnailURL.pathExtension.lowercased(),
            "jpg",
            "缩略图改用 JPEG 落盘"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.thumbnailURL.path))

        // 缩略图长边不超过上限：卡片显示区 2x 下也只需 392px
        let thumb = try XCTUnwrap(NSImage(contentsOf: entry.thumbnailURL))
        XCTAssertLessThanOrEqual(
            max(thumb.size.width, thumb.size.height),
            HistoryStore.thumbnailMaxPixel + 0.5
        )

        // 同尺寸 PNG 缩略图明显更大：这就是本项省下的磁盘空间
        let pixel = try XCTUnwrap(HistoryStore.makeThumbnail(image, maxPixel: HistoryStore.thumbnailMaxPixel))
        let pngData = try XCTUnwrap(ImageExporter.pngData(pixel))
        let jpegData = try Data(contentsOf: entry.thumbnailURL)
        XCTAssertLessThan(jpegData.count, pngData.count / 2, "JPEG 缩略图应显著小于 PNG")
    }

    func testHistoryRecognizesLegacyPNGThumbnail() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 60, height: 40)
        // 正常写入一条（新版是 JPEG 缩略图）
        let entry = try store.recordSync(image, limit: 10)
        XCTAssertEqual(entry.thumbnailURL.pathExtension.lowercased(), "jpg")

        // 模拟旧版本留下的 _thumb.png：把 JPEG 缩略图改名为 legacy PNG
        let legacyThumb = entry.thumbnailURL
            .deletingPathExtension()
            .appendingPathExtension("png")
        try FileManager.default.moveItem(at: entry.thumbnailURL, to: legacyThumb)

        // 列表必须识别出旧版缩略图，并把它的字节计入预算
        let listed = try XCTUnwrap(store.entries().first)
        XCTAssertEqual(listed.thumbnailURL.lastPathComponent, legacyThumb.lastPathComponent)
        XCTAssertGreaterThan(listed.thumbnailFileSize, 0, "旧版缩略图字节必须计入磁盘预算")

        // 删除条目时旧版缩略图也要一起删掉
        store.delete(listed)
        let deleted = expectation(description: "history change after delete")
        let observer = NotificationCenter.default.addObserver(
            forName: .myPasteHistoryDidChange,
            object: store,
            queue: .main
        ) { _ in deleted.fulfill() }
        wait(for: [deleted], timeout: 5)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyThumb.path))
    }

    func testHistorySweepKeepsThumbnailForUppercasePNGExtension() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let entry = try store.recordSync(makeTestImage(width: 40, height: 30), limit: 10)
        let renamed = entry.url.deletingPathExtension().appendingPathExtension("PNG")
        try FileManager.default.moveItem(at: entry.url, to: renamed)
        XCTAssertEqual(store.entries().first?.thumbnailURL, entry.thumbnailURL)
        try store.sweepOrphanThumbnails()
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.thumbnailURL.path))
    }

    func testHistorySweepRemovesOrphanThumbnail() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        let entry = try store.recordSync(image, limit: 10)
        // 手工制造孤儿：原图删掉，只留缩略图
        try FileManager.default.removeItem(at: entry.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.thumbnailURL.path))

        try store.sweepOrphanThumbnails()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: entry.thumbnailURL.path),
            "没有对应原图的孤儿缩略图应被回收"
        )
    }

    func testSweepOrphanThumbnailsReportsDirectoryReadError() throws {
        // 历史根目录被同名普通文件占用：目录读不出来，必须上报而不是伪装成"清理成功"
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: root.path, contents: Data([0]))
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        XCTAssertThrowsError(
            try store.sweepOrphanThumbnails(),
            "目录不可读时必须上报错误，不能静默当作清理成功"
        )
    }

    func testHistoryClearReportsDeletionFailureAndRemovesOrphans() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        let entry = try store.recordSync(image, limit: 10)
        // 孤儿：只留缩略图
        try FileManager.default.removeItem(at: entry.url)
        // 不可变标记让一个文件删不掉：clear 必须上报失败而不是静默
        let blocker = root.appendingPathComponent("blocker.png")
        try Data([0x00]).write(to: blocker)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: blocker.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: blocker.path)
        }

        let failed = expectation(description: "clear error")
        store.clear(onError: { _ in failed.fulfill() })
        wait(for: [failed], timeout: 5)
        // 清理失败也要走孤儿回收：可删的孤儿缩略图不能留下
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.thumbnailURL.path))
    }

    func testHistoryDeleteAndClearAreAsyncAndConsistent() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 60, height: 40)
        _ = try store.recordSync(image, limit: 10)
        _ = try store.recordSync(image, limit: 10)
        XCTAssertEqual(store.entries().count, 2)

        // delete/clear 走内部队列，entries() 与之串行，不会读到竞争状态
        let deleted = expectation(description: "history change after delete")
        let observer = NotificationCenter.default.addObserver(
            forName: .myPasteHistoryDidChange,
            object: store,
            queue: .main
        ) { _ in deleted.fulfill() }
        store.delete(store.entries()[0])
        wait(for: [deleted], timeout: 5)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertEqual(store.entries().count, 1)

        store.clear()
        // clear 异步执行，通过队列串行的 entries() 观察最终状态
        let deadline = Date().addingTimeInterval(5)
        while !store.entries().isEmpty, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(store.entries().count, 0)
    }

    func testHistoryPruneByDiskBudget() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 200, height: 150)

        var entries: [HistoryEntry] = []
        for _ in 0..<4 {
            entries.append(try store.recordSync(image, limit: 100))
        }
        let footprint = entries[0].diskFootprint
        XCTAssertGreaterThan(entries[0].fileSize, 0)
        XCTAssertGreaterThan(entries[0].thumbnailFileSize, 0)
        XCTAssertEqual(footprint, entries[0].fileSize + entries[0].thumbnailFileSize)
        // 预算只够 2 个文件（含缩略图）：从最旧删除，保留最新两条
        try store.prune(limit: 100, diskLimitBytes: footprint * 2)
        let remaining = store.entries()
        XCTAssertEqual(remaining.count, 2)
        XCTAssertEqual(Set(remaining.map(\.id)), Set(entries.suffix(2).map(\.id)))

        // 预算小于单文件时至少保留最新一条
        try store.prune(limit: 100, diskLimitBytes: 1)
        XCTAssertEqual(store.entries().count, 1)
        XCTAssertEqual(store.entries()[0].id, entries.last?.id)
    }

    func testHistoryDeleteTreatsMissingFilesAsSuccess() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        let entry = try store.recordSync(image, limit: 10)
        try FileManager.default.removeItem(at: entry.url)
        try FileManager.default.removeItem(at: entry.thumbnailURL)

        let changed = expectation(description: "history change")
        let observer = NotificationCenter.default.addObserver(forName: .myPasteHistoryDidChange, object: store, queue: .main) { _ in
            changed.fulfill()
        }
        store.delete(entry, onError: { error in XCTFail("missing file should not report error: \(error)") })
        wait(for: [changed], timeout: 5)
        NotificationCenter.default.removeObserver(observer)
        XCTAssertTrue(store.entries().isEmpty)
    }

    func testHistoryClearReportsIOError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        _ = try store.recordSync(image, limit: 10)
        // 把历史目录替换为普通文件：contentsOfDirectory 必然失败且非"文件不存在"
        try FileManager.default.removeItem(at: root)
        FileManager.default.createFile(atPath: root.path, contents: Data([0]))

        let failed = expectation(description: "clear error reported")
        store.clear(onError: { _ in failed.fulfill() })
        wait(for: [failed], timeout: 5)
    }

    // MARK: - Effect cache

    func testMosaicExtendingToPartialEdgeBlockKeepsEarlierPixels() throws {
        let image = try makeNoisyTestImage(width: 159, height: 60)
        func render(through x: Int) throws -> PixelSampler {
            let points = stride(from: 10, through: x, by: 10).map { CGPoint(x: $0, y: 30) }
            let composed = try XCTUnwrap(ImageComposer.compose(
                baseImage: image, selectionRect: CGRect(x: 0, y: 0, width: 159, height: 60),
                screenScale: 1, annotations: [Annotation(kind: .mosaic(points: points), lineWidth: 4, mosaicMode: .pixel)]
            ))
            return PixelSampler(image: composed)
        }
        let before = try render(through: 140)
        let after = try render(through: 150)
        // 拖动时只刷新笔尾。末块不足 5px 不能让前面已经画好的格子整体移位。
        for x in stride(from: 20, through: 100, by: 10) {
            let point = CGPoint(x: x, y: 30)
            XCTAssertEqual(try XCTUnwrap(before.color(at: point)), try XCTUnwrap(after.color(at: point)))
        }
    }

    func testStrokePathCacheMatchesFullRebuildAsPointsGrow() throws {
        let cache = StrokePathCache()
        var points: [CGPoint] = [CGPoint(x: 10, y: 10)]
        for step in 1..<40 {
            points.append(CGPoint(x: 10 + CGFloat(step) * 3, y: 10 + CGFloat((step * 7) % 25)))
            let cached = try XCTUnwrap(cache.smoothPath(for: points))
            let rebuilt = try XCTUnwrap(Annotation.smoothStrokePath(points))
            XCTAssertEqual(cached, rebuilt, "点数 \(points.count) 时整条曲线都应一致")
        }
        points[points.count - 3].y += 100
        XCTAssertEqual(cache.smoothPath(for: points), Annotation.smoothStrokePath(points), "前缀末段还依赖交界点")
        cache.reset()
        let fresh = try XCTUnwrap(cache.smoothPath(for: [CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 4), CGPoint(x: 16, y: 0)]))
        let rebuilt = try XCTUnwrap(Annotation.smoothStrokePath([CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 4), CGPoint(x: 16, y: 0)]))
        XCTAssertEqual(fresh.boundingBox, rebuilt.boundingBox)
    }

    func testMosaicEffectClipsLocalRectToImageBounds() throws {
        let image = try makeTestImage(width: 40, height: 40)
        let source = RenderSource(image: image, originInImage: .zero, pixelsPerPoint: 2)
        // 马赛克矩形越过源图左/上边界：绘制矩形必须收缩到实际可采样区域，
        // 否则小块图会被拉伸铺满原 rect（与 blur 路径一致）
        let effect = try XCTUnwrap(AnnotationRenderer.makeMosaicEffect(
            CGRect(x: -10, y: -10, width: 30, height: 30),
            lineWidth: 4,
            source: source
        ))
        XCTAssertEqual(effect.localRect, CGRect(x: 0, y: 0, width: 20, height: 20))
    }

    func testEffectCacheHitIdentityAndEviction() throws {
        let image = try makeTestImage(width: 40, height: 30)
        let other = try makeTestImage(width: 40, height: 30)
        let cache = AnnotationEffectCache(limit: 2)
        let effect = AnnotationEffectCache.Effect(image: image, localRect: .zero)
        let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
        func key(_ img: CGImage, _ r: CGRect) -> AnnotationEffectCache.Key {
            AnnotationEffectCache.Key(image: img, origin: .zero, scale: 2, isBlur: false, rect: r, lineWidth: 4)
        }
        var makes = 0
        let make = { () -> AnnotationEffectCache.Effect? in makes += 1; return effect }

        XCTAssertNotNil(cache.effect(for: key(image, rect), make: make))
        XCTAssertNotNil(cache.effect(for: key(image, rect), make: make))
        XCTAssertEqual(makes, 1, "same key must hit cache")

        // 几何参数相同但源图不同：不得串用（键含图像身份）
        XCTAssertNotNil(cache.effect(for: key(other, rect), make: make))
        XCTAssertEqual(makes, 2)

        // 超出上限驱逐最旧：首个 key 再取需重算
        XCTAssertNotNil(cache.effect(for: key(image, rect.offsetBy(dx: 5, dy: 0)), make: make))
        XCTAssertEqual(makes, 3)
        XCTAssertNotNil(cache.effect(for: key(image, rect), make: make))
        XCTAssertEqual(makes, 4)

        // 独立实例之间互不共享
        let fresh = AnnotationEffectCache()
        XCTAssertNotNil(fresh.effect(for: key(image, rect), make: make))
        XCTAssertEqual(makes, 5)
    }

    func testHistoryRecordReusesProvidedPNGData() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 80, height: 60)
        let png = try XCTUnwrap(ImageExporter.pngData(image))
        let entry = try store.recordSync(image, pngData: png, limit: 10)
        XCTAssertEqual(try Data(contentsOf: entry.url), png)
        XCTAssertEqual(entry.fileSize, Int64(png.count))
    }

    func testHistoryRecordAsyncCompletion() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        let recorded = expectation(description: "record completion")
        store.record(image, completion: { entry in
            XCTAssertNotNil(entry)
            recorded.fulfill()
        }, onError: { error in
            XCTFail("unexpected error: \(error)")
        })
        wait(for: [recorded], timeout: 5)
        XCTAssertEqual(store.entries().count, 1)
    }

    func testHistoryRecordReportsWriteError() throws {
        // 历史根目录被同名的普通文件占用：写入必然失败，异步接口必须回调 onError
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: root.path, contents: Data([0]))
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 10, height: 10)

        let failed = expectation(description: "record error")
        store.record(image, completion: { entry in
            XCTAssertNil(entry)
        }, onError: { _ in
            failed.fulfill()
        })
        wait(for: [failed], timeout: 5)
    }

    func testHistoryRecordReportsThumbnailWriteError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)

        // 只让缩略图（.jpg）写盘失败：原图必须照常入库，且失败不能被静默吞掉
        let originalSetter = SecureFileWriter.attributeSetter
        SecureFileWriter.attributeSetter = { path, attributes in
            if path.hasSuffix(".jpg") {
                throw NSError(domain: "MyPasteTests", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "注入的缩略图写入失败"
                ])
            }
            try originalSetter(path, attributes)
        }
        defer { SecureFileWriter.attributeSetter = originalSetter }

        let recorded = expectation(description: "record completion")
        let thumbnailFailed = expectation(description: "thumbnail error")
        store.record(
            image,
            limit: 10,
            completion: { entry in
                XCTAssertNotNil(entry, "缩略图失败不影响原图入库")
                XCTAssertEqual(entry?.thumbnailFileSize, 0, "未落盘的缩略图不计入预算")
                recorded.fulfill()
            },
            onError: { error in
                XCTFail("主记录不应失败：\(error)")
            },
            onThumbnailError: { _ in
                thumbnailFailed.fulfill()
            }
        )
        wait(for: [recorded, thumbnailFailed], timeout: 5)
    }

    func testHistoryPruneAsyncReportsIOError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        _ = try store.recordSync(image, limit: 10)
        _ = try store.recordSync(image, limit: 10)
        // 用不可变标记让最旧的原图删除失败（不依赖运行用户权限），pruneAsync 必须上报而非静默
        let oldest = try XCTUnwrap(store.entries().last)
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 0)],
            ofItemAtPath: oldest.url.path
        )
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: oldest.url.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: oldest.url.path)
            try? FileManager.default.removeItem(at: root)
        }

        let failed = expectation(description: "prune error")
        store.pruneAsync(limit: 1, onError: { _ in failed.fulfill() })
        wait(for: [failed], timeout: 5)
    }

    func testHistoryRecordReportsPruneErrorSeparately() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        _ = try store.recordSync(image, limit: 10)
        _ = try store.recordSync(image, limit: 10)
        // 让最旧的原图无法删除，强制 record 内部 prune 失败
        let oldest = try XCTUnwrap(store.entries().last)
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 0)],
            ofItemAtPath: oldest.url.path
        )
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: oldest.url.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: oldest.url.path)
            try? FileManager.default.removeItem(at: root)
        }

        let completed = expectation(description: "record completion")
        let pruneFailed = expectation(description: "prune error")
        store.record(image, limit: 1, completion: { entry in
            // 写入成功，结果仍交付；清理失败不得走写入错误通道
            XCTAssertNotNil(entry)
            completed.fulfill()
        }, onError: { error in
            XCTFail("write should succeed: \(error)")
        }, onPruneError: { _ in
            pruneFailed.fulfill()
        })
        wait(for: [completed, pruneFailed], timeout: 5)
        // 清理继续推进到只剩 1 条计数，但不可变的旧图仍留在磁盘上
        XCTAssertEqual(store.entries().count, 2)
    }

    func testHistoryPruneContinuesPastUndeletableFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 40, height: 30)
        _ = try store.recordSync(image, limit: 10)
        _ = try store.recordSync(image, limit: 10)
        _ = try store.recordSync(image, limit: 10)
        // 最旧原图不可删除：错误应被收集，但不能中断整轮清理
        let entries = store.entries()
        let oldest = try XCTUnwrap(entries.last)
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 0)],
            ofItemAtPath: oldest.url.path
        )
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: oldest.url.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: oldest.url.path)
            try? FileManager.default.removeItem(at: root)
        }

        // 字节上限小于任意单条记录：清理应继续删掉次新记录，直到只剩最新一条（加上删不掉的僵尸文件）
        XCTAssertThrowsError(try store.prune(limit: 100, diskLimitBytes: 1))
        let remaining = store.entries().map(\.id)
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.contains(oldest.id))
        XCTAssertTrue(remaining.contains(entries[0].id))
        XCTAssertFalse(remaining.contains(entries[1].id))
    }

    // MARK: - Pixel sampling

    func testPixelSamplerMatchesOrientationAndBounds() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 20,
            height: 20,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.blue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        let sampler = PixelSampler(image: image)

        // 与 averageColor 相同的 top-left/y-down 像素坐标约定：y=2 取到红色
        let top = try XCTUnwrap(sampler.color(at: CGPoint(x: 10, y: 2)))
        let bottom = try XCTUnwrap(sampler.color(at: CGPoint(x: 10, y: 17)))
        let averageTop = try XCTUnwrap(AnnotationRenderer.averageColor(of: image, at: CGPoint(x: 10, y: 2)))
        let averageBottom = try XCTUnwrap(AnnotationRenderer.averageColor(of: image, at: CGPoint(x: 10, y: 17)))
        XCTAssertEqual(top.red, averageTop.red, accuracy: 0.02)
        XCTAssertEqual(top.blue, averageTop.blue, accuracy: 0.02)
        XCTAssertEqual(bottom.red, averageBottom.red, accuracy: 0.02)
        XCTAssertEqual(bottom.blue, averageBottom.blue, accuracy: 0.02)
        XCTAssertGreaterThan(top.red, 0.8)
        XCTAssertGreaterThan(bottom.blue, 0.8)
        XCTAssertNil(sampler.color(at: CGPoint(x: -1, y: 0)))
        // 负分数坐标：Int() 向零截断不得把它当成第 0 列/行
        XCTAssertNil(sampler.color(at: CGPoint(x: -0.5, y: 0)))
        XCTAssertNil(sampler.color(at: CGPoint(x: 0, y: -0.5)))
        XCTAssertNil(AnnotationRenderer.averageColor(of: image, at: CGPoint(x: -0.5, y: 0)))
        XCTAssertNil(sampler.color(at: CGPoint(x: 0, y: 20)))
    }

    // MARK: - Export and settings

    func testExporterFormatBranches() throws {
        let image = try makeTestImage(width: 40, height: 30)
        let png = try XCTUnwrap(ImageExporter.data(for: image, fileExtension: "png"))
        let jpeg = try XCTUnwrap(ImageExporter.data(for: image, fileExtension: "jpg"))
        let tiff = try XCTUnwrap(ImageExporter.data(for: image, fileExtension: "tiff"))
        XCTAssertEqual(png.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(jpeg.prefix(2), Data([0xFF, 0xD8]))
        XCTAssertTrue(tiff.starts(with: Data([0x49, 0x49])) || tiff.starts(with: Data([0x4D, 0x4D])))
        // 未知格式不得静默回退 PNG，否则写出扩展名与内容不符的文件
        XCTAssertNil(ImageExporter.data(for: image, fileExtension: "unknown"))
    }

    func testExporterWriteCreatesDirectoriesAndFormats() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MyPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = try makeTestImage(width: 20, height: 10)

        // 不存在的多级目录需自动创建，扩展名决定编码格式
        let jpegURL = dir.appendingPathComponent("nested/shot.jpeg")
        try ImageExporter.write(image, to: jpegURL)
        XCTAssertEqual(try Data(contentsOf: jpegURL).prefix(2), Data([0xFF, 0xD8]))

        // 无扩展名默认 PNG
        let plainURL = dir.appendingPathComponent("shot")
        try ImageExporter.write(image, to: plainURL)
        XCTAssertEqual(try Data(contentsOf: plainURL).prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))

        // 不支持的扩展名显式报错，不写出内容与扩展名不符的文件
        let webpURL = dir.appendingPathComponent("shot.webp")
        XCTAssertThrowsError(try ImageExporter.write(image, to: webpURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: webpURL.path))
    }

    func testPasteboardImageAndTextRoundTrip() throws {
        // 用独立命名剪贴板，避免测试污染用户剪贴板；结束后释放，避免残留到 pasteboard server
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MyPasteTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let image = try makeTestImage(width: 32, height: 24)
        PasteboardWriter.writeImage(image, to: pasteboard)
        guard case let .image(restored, _)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("expected image content")
        }
        XCTAssertEqual(restored.width, 32)
        XCTAssertEqual(restored.height, 24)

        PasteboardWriter.writeText("hello", to: pasteboard)
        guard case let .text(text)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("expected text content")
        }
        XCTAssertEqual(text, "hello")
    }

    func testFileURLPasteboardKeepsPointSize() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MyPasteTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let image = try makeTestImage(width: 80, height: 40)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pb-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([url as NSURL]))
        guard case let .image(restored, logicalSize)? = PasteboardReader.read(from: pasteboard) else {
            return XCTFail("expected image content from a file URL")
        }
        XCTAssertEqual(restored.width, 80)
        XCTAssertEqual(restored.height, 40)
        let expected = NSImage(contentsOf: url)?.size
        XCTAssertEqual(logicalSize?.width ?? -1, expected?.width ?? -2, accuracy: 0.5)
        XCTAssertEqual(logicalSize?.height ?? -1, expected?.height ?? -2, accuracy: 0.5)
    }

    func testTimestampedFileNames() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let name = ImageExporter.timestampedFileName(date: date)
        XCTAssertTrue(name.hasPrefix("MyPaste_"))
        XCTAssertTrue(name.hasSuffix(".png"))
        XCTAssertEqual(name, ImageExporter.timestampedFileName(date: date))
        XCTAssertTrue(ImageExporter.timestampBase(date: date).hasPrefix("MyPaste_"))
        XCTAssertFalse(ImageExporter.timestampBase(date: date).contains("."))
    }

    func testSettingsClamping() throws {
        // 固定 suite 名：removePersistentDomain 不会删除底层 plist，随机名会导致每次运行新增残留文件
        let suite = "com.mypaste.tests.settings"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)

        settings.toolFontSize = 500
        XCTAssertEqual(settings.toolFontSize, 120)
        settings.toolFontSize = 1
        XCTAssertEqual(settings.toolFontSize, 10)
        settings.historyLimit = 1
        XCTAssertEqual(settings.historyLimit, 10)
        settings.historyDiskLimitMB = 1
        XCTAssertEqual(settings.historyDiskLimitMB, 100)
        XCTAssertEqual(TextMetrics.clampedFontSize(42), 42)
    }

    func testClickOutsideSelectionDefaultsToDisabledAndPersists() throws {
        let suite = "com.mypaste.tests.clickOutside"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(
            AppSettings(defaults: defaults).clickOutsideSelectionSelectsFullScreen,
            "默认应关闭：已有选区时单击选区外不改动选区"
        )

        let settings = AppSettings(defaults: defaults)
        settings.clickOutsideSelectionSelectsFullScreen = true
        XCTAssertTrue(AppSettings(defaults: defaults).clickOutsideSelectionSelectsFullScreen)
    }

    func testRecordShortcutDefaultsAndPersists() throws {
        let suite = "com.mypaste.tests.recordShortcut"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AppSettings(defaults: defaults).recordShortcut, .record)

        let settings = AppSettings(defaults: defaults)
        let custom = Shortcut(keyCode: 40, modifiers: UInt32(cmdKey))
        settings.recordShortcut = custom
        XCTAssertEqual(AppSettings(defaults: defaults).recordShortcut, custom)

        XCTAssertEqual(Shortcut.fullRecord.displayString, "⌥F2")
        XCTAssertEqual(AppSettings(defaults: defaults).fullRecordShortcut, .fullRecord)
        let customFull = Shortcut(keyCode: 42, modifiers: UInt32(cmdKey))
        settings.fullRecordShortcut = customFull
        XCTAssertEqual(AppSettings(defaults: defaults).fullRecordShortcut, customFull)
        XCTAssertEqual(settings.recordShortcut, custom, "全屏录屏快捷键持久化不影响框选录屏快捷键")
    }

    // MARK: - 录屏：分辨率档位、时长文本、设置

    func testNativeResolutionKeepsScreenPixels() {
        let size = RecordingResolution.native.pixelSize(screenSize: CGSize(width: 1512, height: 982), scale: 2)
        XCTAssertEqual(size.width, 3024)
        XCTAssertEqual(size.height, 1964)
        XCTAssertTrue(size.isNative)
    }

    func testReducedResolutionScalesShortSideAndKeepsAspectRatio() {
        let screen = CGSize(width: 1512, height: 982)
        let p1440 = RecordingResolution.p1440.pixelSize(screenSize: screen, scale: 2)
        XCTAssertEqual(p1440.width, 2216)
        XCTAssertEqual(p1440.height, 1440)
        XCTAssertFalse(p1440.isNative)

        let p1080 = RecordingResolution.p1080.pixelSize(screenSize: screen, scale: 2)
        XCTAssertEqual(p1080.width, 1662)
        XCTAssertEqual(p1080.height, 1080)
        XCTAssertFalse(p1080.isNative)

        let p720 = RecordingResolution.p720.pixelSize(screenSize: screen, scale: 2)
        XCTAssertEqual(p720.width, 1108)
        XCTAssertEqual(p720.height, 720)
        XCTAssertFalse(p720.isNative)
    }

    func testResolutionPresetsMatchStandardNamesOn16By9Screen() {
        let screen = CGSize(width: 3840, height: 2160)
        let p1440 = RecordingResolution.p1440.pixelSize(screenSize: screen, scale: 1)
        XCTAssertEqual([p1440.width, p1440.height], [2560, 1440])
        let p1080 = RecordingResolution.p1080.pixelSize(screenSize: screen, scale: 1)
        XCTAssertEqual([p1080.width, p1080.height], [1920, 1080])
        let p720 = RecordingResolution.p720.pixelSize(screenSize: screen, scale: 1)
        XCTAssertEqual([p720.width, p720.height], [1280, 720])
    }

    func testResolutionPresetNeverUpscalesAndLimitsPortraitShortSide() {
        let small = RecordingResolution.p1440.pixelSize(screenSize: CGSize(width: 1280, height: 800), scale: 1)
        XCTAssertEqual([small.width, small.height], [1280, 800])
        XCTAssertTrue(small.isNative, "短边已小于档位时保持原始像素")

        let exact = RecordingResolution.p720.pixelSize(screenSize: CGSize(width: 1280, height: 720), scale: 1)
        XCTAssertEqual([exact.width, exact.height], [1280, 720])
        XCTAssertTrue(exact.isNative)

        let portrait = RecordingResolution.p720.pixelSize(screenSize: CGSize(width: 1080, height: 1920), scale: 1)
        XCTAssertEqual([portrait.width, portrait.height], [720, 1280], "竖屏时档位限制的是短边（宽度）")
    }

    func testResolutionAlwaysProducesEvenDimensions() {
        let odd = RecordingResolution.native.pixelSize(screenSize: CGSize(width: 1365, height: 767), scale: 1)
        XCTAssertEqual([odd.width, odd.height], [1364, 766])
        XCTAssertFalse(odd.isNative, "奇数边被取偶后不再是逐像素对应，流配置要缩放")

        for resolution in RecordingResolution.allCases {
            for screen in [CGSize(width: 1512, height: 982), CGSize(width: 2560, height: 1440), CGSize(width: 3440, height: 1440)] {
                let size = resolution.pixelSize(screenSize: screen, scale: 2)
                XCTAssertEqual(size.width % 2, 0, "\(resolution) 宽度必须是偶数")
                XCTAssertEqual(size.height % 2, 0, "\(resolution) 高度必须是偶数")
            }
        }
    }

    func testRecordingDurationText() {
        XCTAssertEqual(RecordingDuration.text(seconds: 0), "00:00")
        XCTAssertEqual(RecordingDuration.text(seconds: 59), "00:59")
        XCTAssertEqual(RecordingDuration.text(seconds: 60), "01:00")
        XCTAssertEqual(RecordingDuration.text(seconds: 3599), "59:59")
        XCTAssertEqual(RecordingDuration.text(seconds: 3600), "1:00:00")
        XCTAssertEqual(RecordingDuration.text(seconds: 3661), "1:01:01")
        XCTAssertEqual(RecordingDuration.text(seconds: -5), "00:00")
    }

    func testRecordingSettingsDefaultClampAndPersist() throws {
        let suite = "com.mypaste.tests.recordingSettings"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.recordingResolution, .native)
        XCTAssertEqual(settings.recordDelaySeconds, 0)

        settings.recordingResolution = .p1080
        settings.recordDelaySeconds = 10
        XCTAssertEqual(AppSettings(defaults: defaults).recordingResolution, .p1080)
        XCTAssertEqual(AppSettings(defaults: defaults).recordDelaySeconds, 10)

        settings.recordDelaySeconds = 7
        XCTAssertEqual(settings.recordDelaySeconds, 0, "只允许 0 / 3 / 5 / 10 秒")

        defaults.set("4k", forKey: "com.mypaste.recordingResolution")
        XCTAssertEqual(settings.recordingResolution, .native, "未知档位回落到原始分辨率")
    }

    func testRecordIncludeMenuBarDefaultsOffAndPersists() throws {
        let suite = "com.mypaste.tests.recordIncludeMenuBar"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertFalse(settings.recordIncludeMenuBar, "录屏默认不包含系统菜单栏")
        settings.recordIncludeMenuBar = true
        XCTAssertTrue(AppSettings(defaults: defaults).recordIncludeMenuBar)
        settings.recordIncludeMenuBar = false
        XCTAssertFalse(AppSettings(defaults: defaults).recordIncludeMenuBar)
    }

    func testRecordingRegionSourceRectClampsToContentRect() {
        let contentRect = CGRect(x: 0, y: 25, width: 1440, height: 875)
        XCTAssertNil(RecordingRegion.resolvedSourceRect(requested: nil, contentRect: contentRect))

        let inside = CGRect(x: 100, y: 100, width: 500, height: 300)
        XCTAssertEqual(RecordingRegion.resolvedSourceRect(requested: inside, contentRect: contentRect), inside)

        let crossingMenuBar = CGRect(x: 100, y: 10, width: 200, height: 100)
        XCTAssertEqual(
            RecordingRegion.resolvedSourceRect(requested: crossingMenuBar, contentRect: contentRect),
            CGRect(x: 100, y: 25, width: 200, height: 85),
            "排除菜单栏时选区跨进菜单栏的部分应被裁掉"
        )

        let onlyMenuBar = CGRect(x: 100, y: 0, width: 200, height: 20)
        let outside = RecordingRegion.resolvedSourceRect(requested: onlyMenuBar, contentRect: contentRect)
        XCTAssertTrue(outside == nil || outside == .zero, "完全落在菜单栏内的选区不应得到非空区域")

        let offScreen = CGRect(x: 5000, y: 5000, width: 100, height: 100)
        let outsideScreen = RecordingRegion.resolvedSourceRect(requested: offScreen, contentRect: contentRect)
        XCTAssertTrue(outsideScreen == nil || outsideScreen == .zero)
    }

    func testRecordSaveDirectoryDefaultResetAndIndependence() throws {
        let suite = "com.mypaste.tests.recordSaveDirectory"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let defaultURL = AppSettings.defaultRecordSaveDirectory
        XCTAssertEqual(defaultURL.lastPathComponent, "MyPaste")
        XCTAssertEqual(defaultURL.deletingLastPathComponent().lastPathComponent, "Movies", "录屏默认放在系统影片目录的 MyPaste 子目录")
        XCTAssertEqual(settings.recordSaveDirectory.path, defaultURL.path)
        XCTAssertNotEqual(settings.recordSaveDirectory.path, settings.saveDirectory.path)

        settings.saveDirectory = URL(fileURLWithPath: "/tmp/shot-only", isDirectory: true)
        XCTAssertEqual(settings.recordSaveDirectory.path, defaultURL.path, "改截图目录不影响录屏默认地址")

        let custom = URL(fileURLWithPath: "/tmp/custom-rec", isDirectory: true)
        settings.recordSaveDirectory = custom
        XCTAssertEqual(AppSettings(defaults: defaults).recordSaveDirectory.path, custom.path)
        XCTAssertEqual(settings.saveDirectory.path, "/tmp/shot-only", "改录屏目录不影响截图目录")

        settings.resetRecordSaveDirectory()
        XCTAssertEqual(settings.recordSaveDirectory.path, defaultURL.path)
        XCTAssertEqual(AppSettings(defaults: defaults).recordSaveDirectory.path, defaultURL.path)
        XCTAssertEqual(settings.saveDirectory.path, "/tmp/shot-only", "恢复默认录屏目录不影响截图目录")
    }

    // MARK: - v1.1: secure writes, save formats, tool memory

    func testSecureFileWriterRestrictsFileAndDirectoryPermissions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSecure-\(UUID().uuidString)", isDirectory: true)
        let dir = root.appendingPathComponent("nested", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let url = dir.appendingPathComponent("shot.png")
        let data = Data([0x01, 0x02, 0x03])
        try SecureFileWriter.write(data, to: url)

        let filePerms = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(filePerms.intValue, 0o600)
        let dirPerms = try XCTUnwrap(fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(dirPerms.intValue, 0o700)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testSecureFileWriterDoesNotChangeExistingDirectoryPermissions() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSecure-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o755)]
        )
        try SecureFileWriter.ensureDirectory(at: dir)
        let perms = try XCTUnwrap(fm.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perms.intValue, 0o755)
    }

    func testSecureFileWriterEnsureDirectoryRejectsFileAtPath() throws {
        let fm = FileManager.default
        let file = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSecureFile-\(UUID().uuidString)")
        try Data("occupied".utf8).write(to: file)
        defer { try? fm.removeItem(at: file) }

        XCTAssertThrowsError(try SecureFileWriter.ensureDirectory(at: file), "同名普通文件不能被当作已存在的目录")
        var isDir: ObjCBool = false
        XCTAssertTrue(fm.fileExists(atPath: file.path, isDirectory: &isDir))
        XCTAssertFalse(isDir.boolValue, "失败时不得覆盖或删掉原文件")
    }

    func testHistoryStoreWritesPrivateFilesAndDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("MyPasteHistoryPerm-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let store = HistoryStore(rootURL: root)
        let image = try makeTestImage(width: 24, height: 16)
        let recorded = expectation(description: "record")
        var entry: HistoryEntry?
        store.record(image, completion: { value in
            entry = value
            recorded.fulfill()
        })
        wait(for: [recorded], timeout: 5)
        let saved = try XCTUnwrap(entry)
        for url in [saved.url, saved.thumbnailURL] {
            let perms = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
            XCTAssertEqual(perms.intValue, 0o600)
        }
        let dirPerms = try XCTUnwrap(fm.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(dirPerms.intValue, 0o700)
    }

    func testExporterWriteProducesPrivateFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPasteExportPerm-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("shot.png")
        try ImageExporter.write(try makeTestImage(width: 20, height: 10), to: url)
        let perms = try XCTUnwrap(fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perms.intValue, 0o600)
    }

    func testSaveFormatAndJPEGQualitySettings() throws {
        let suite = "com.mypaste.tests.settings"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.saveFormat, .png)
        XCTAssertEqual(settings.jpegQuality, 0.92, accuracy: 0.001)
        settings.saveFormat = .jpeg
        XCTAssertEqual(AppSettings(defaults: defaults).saveFormat, .jpeg)
        settings.jpegQuality = 5
        XCTAssertEqual(settings.jpegQuality, 1, accuracy: 0.001)
        settings.jpegQuality = 0
        XCTAssertEqual(settings.jpegQuality, 0.1, accuracy: 0.001)
        defaults.set("bogus", forKey: "com.mypaste.saveFormat")
        XCTAssertEqual(settings.saveFormat, .png)
    }

    func testSaveFormatExtensionsAndJPEGQualityEncoding() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(ImageExporter.timestampedFileName(date: date, fileExtension: "jpeg").hasSuffix(".jpeg"))
        XCTAssertTrue(ImageExporter.displayFileName(date: date, fileExtension: "tiff").hasSuffix(".tiff"))
        XCTAssertEqual(SaveFormat.allCases.map(\.fileExtension), ["png", "jpeg", "tiff"])
        let image = try makeTestImage(width: 60, height: 40)
        let high = try XCTUnwrap(ImageExporter.data(for: image, fileExtension: "jpeg", jpegQuality: 1))
        let low = try XCTUnwrap(ImageExporter.data(for: image, fileExtension: "jpeg", jpegQuality: 0.1))
        XCTAssertGreaterThan(high.count, low.count)
    }

    func testLastToolWhitelist() throws {
        let suite = "com.mypaste.tests.settings"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.lastTool, .move)
        settings.lastTool = .rectangle
        XCTAssertEqual(AppSettings(defaults: defaults).lastTool, .rectangle)
        settings.lastTool = .text
        XCTAssertEqual(settings.lastTool, .move)
        settings.lastTool = .move
        XCTAssertEqual(settings.lastTool, .move)
        defaults.set("bogus", forKey: "com.mypaste.lastTool")
        XCTAssertEqual(settings.lastTool, .move)
    }

    func testSecureFileWriterReportsPermissionFailureAndRollsBack() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPastePermFail-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("shot.png")
        let original = SecureFileWriter.attributeSetter
        defer { SecureFileWriter.attributeSetter = original }
        // 目录收紧成功，文件收紧失败：必须抛错且不能留下权限不符的截图
        SecureFileWriter.attributeSetter = { path, attributes in
            if path == url.path {
                throw NSError(domain: "MyPasteTests", code: 1, userInfo: nil)
            }
            try fm.setAttributes(attributes, ofItemAtPath: path)
        }
        XCTAssertThrowsError(try SecureFileWriter.write(Data([0x01, 0x02]), to: url))
        XCTAssertFalse(fm.fileExists(atPath: url.path))
    }

    func testSecureFileWriterReportsDirectoryPermissionFailure() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPastePermFail-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: 0o755)]
        )
        let original = SecureFileWriter.attributeSetter
        defer { SecureFileWriter.attributeSetter = original }
        SecureFileWriter.attributeSetter = { _, _ in
            throw NSError(domain: "MyPasteTests", code: 2, userInfo: nil)
        }
        XCTAssertThrowsError(try SecureFileWriter.ensurePrivateDirectory(at: dir))
    }

    // MARK: - v1.2: space-saving writes, pixel buffer gate, pin limit

    func testSpaceSavingWriterReusesSourceData() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSpace-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("history.png")
        let destination = dir.appendingPathComponent("autosave.png")
        let data = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        try SecureFileWriter.write(data, to: source)
        try SpaceSavingWriter.copy(from: source, to: destination, fallbackData: data)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        let perms = try XCTUnwrap(fm.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perms.intValue, 0o600)
    }

    func testSpaceSavingWriterFallsBackWhenSourceMissing() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSpace-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("gone.png")
        let destination = dir.appendingPathComponent("autosave.png")
        let data = Data([0x01, 0x02, 0x03])
        try SpaceSavingWriter.copy(from: source, to: destination, fallbackData: data)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        let perms = try XCTUnwrap(fm.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perms.intValue, 0o600)
    }

    func testSpaceSavingWriterFallsBackWhenSourceIsNil() throws {
        // 历史写入失败时 entry == nil：自动保存必须独立写盘，保持改动前的语义
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSpace-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("autosave.png")
        let data = Data([0x01, 0x02, 0x03])
        try SpaceSavingWriter.copy(from: nil, to: destination, fallbackData: data)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        let perms = try XCTUnwrap(fm.attributesOfItem(atPath: destination.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(perms.intValue, 0o600)
    }

    func testSpaceSavingWriterReplacesExistingDestination() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MyPasteSpace-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("history.png")
        let destination = dir.appendingPathComponent("autosave.png")
        let data = Data([0x10, 0x20, 0x30])
        try SecureFileWriter.write(Data([0x99, 0x99]), to: destination)
        try SecureFileWriter.write(data, to: source)
        try SpaceSavingWriter.copy(from: source, to: destination, fallbackData: data)
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }

    func testPixelSamplerSamplesWithoutFullScreenBuffer() throws {
        let image = try makeTestImage(width: 24, height: 16)
        let sampler = PixelSampler(image: image)
        let point = CGPoint(x: 7, y: 3)
        // v1.3：按需单像素采样，常驻缓冲与源图尺寸无关。
        // 断言用真实占用（≤1 像素），不能写成恒真常量——那样把整屏缓冲改回来也测不出来
        XCTAssertEqual(sampler.residentPixelCount, 0, "未采样前不应持有任何缓冲")
        // 查询状态不得改变状态：isPrepared 必须是纯读，不能顺带创建上下文
        XCTAssertFalse(sampler.isPrepared)
        XCTAssertFalse(sampler.isPrepared, "重复查询不应创建采样上下文")
        // 未 prepare 时也必须能正确取色（采样按需进行，不依赖后台预热）
        let sampled = try XCTUnwrap(sampler.color(at: point))
        XCTAssertTrue(sampler.isPrepared)
        XCTAssertLessThanOrEqual(sampler.residentPixelCount, 1, "按需采样常驻缓冲必须是 1 像素")
        // 与参考实现（单像素裁剪采样）一致
        let reference = try XCTUnwrap(AnnotationRenderer.averageColor(of: image, at: point))
        XCTAssertEqual(sampled.red, reference.red, accuracy: 0.01)
        XCTAssertEqual(sampled.green, reference.green, accuracy: 0.01)
        XCTAssertEqual(sampled.blue, reference.blue, accuracy: 0.01)
        // prepare 幂等，结果不漂移
        sampler.prepare()
        let afterPrepare = try XCTUnwrap(sampler.color(at: point))
        XCTAssertEqual(afterPrepare.red, sampled.red, accuracy: 0.01)
        XCTAssertEqual(afterPrepare.green, sampled.green, accuracy: 0.01)
        XCTAssertEqual(afterPrepare.blue, sampled.blue, accuracy: 0.01)
    }

    func testPinLimitSettingClamping() throws {
        let suite = "com.mypaste.tests.settings"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.pinLimit, 20)
        settings.pinLimit = 1
        XCTAssertEqual(settings.pinLimit, 5)
        settings.pinLimit = 500
        XCTAssertEqual(settings.pinLimit, 100)
    }

    func testCaptureDelaySecondsOnlyAllowsZeroThreeOrFive() throws {
        let suite = "com.mypaste.tests.delay"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.captureDelaySeconds, 0)
        settings.captureDelaySeconds = 3
        XCTAssertEqual(settings.captureDelaySeconds, 3)
        settings.captureDelaySeconds = 5
        XCTAssertEqual(settings.captureDelaySeconds, 5)
        settings.captureDelaySeconds = 4
        XCTAssertEqual(settings.captureDelaySeconds, 0)
        settings.captureDelaySeconds = -1
        XCTAssertEqual(settings.captureDelaySeconds, 0)
    }

    func testAppVersionIsParameterized() {
        XCTAssertFalse(AppVersion.marketing.isEmpty)
        XCTAssertFalse(AppVersion.build.isEmpty)
        XCTAssertFalse(AppVersion.build.contains(" "), "build should be a numeric string")
        XCTAssertNotEqual(AppVersion.marketing + "/" + AppVersion.build, "1.0.0/1")
        XCTAssertNotNil(
            AppVersion.marketing.range(of: #"^[0-9]+(\.[0-9]+)+$"#, options: .regularExpression),
            "marketing should match the build script (e.g. 1.4.0)"
        )
        XCTAssertNotNil(
            AppVersion.build.range(of: #"^[0-9]+$"#, options: .regularExpression),
            "build should be a decimal integer"
        )
    }

    func testPinStoreFileSurvivesHistoryPrune() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-lifetime-\(UUID().uuidString)", isDirectory: true)
        let historyRoot = root.appendingPathComponent("History", isDirectory: true)
        let pinRoot = root.appendingPathComponent("Pins", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let history = HistoryStore(rootURL: historyRoot)
        let pins = PinStore(rootURL: pinRoot)
        let image = try makeTestImage(width: 40, height: 30)
        let entry = try history.recordSync(image, limit: 20)
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.url.path))

        let owned = try pins.adopt(image: image, sourceURL: entry.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: owned.path))
        XCTAssertTrue(owned.path.hasPrefix(pinRoot.path))

        history.delete(entry)
        // 等待异步删除落盘
        let deadline = Date().addingTimeInterval(3)
        while FileManager.default.fileExists(atPath: entry.url.path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.url.path), "删除历史记录后历史文件应消失")
        XCTAssertTrue(FileManager.default.fileExists(atPath: owned.path), "贴图独立文件不应随历史清理消失")
        let source = CGImageSourceCreateWithURL(owned as CFURL, nil)
        XCTAssertNotNil(source)
        XCTAssertNotNil(source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        let record = PersistedPin(
            fileName: owned.lastPathComponent,
            frame: CGRect(x: 10, y: 20, width: 80, height: 60),
            initialDisplaySize: CGSize(width: 80, height: 60),
            isHidden: true
        )
        try pins.saveRecords([record])
        let loaded = pins.loadRecords()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].fileName, record.fileName)
        XCTAssertEqual(loaded[0].frame, record.frame)
        XCTAssertEqual(loaded[0].isHidden, true)
        XCTAssertEqual(loaded[0].fileURL?.lastPathComponent, record.fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: loaded[0].fileURL!.path))
        if case let .success(pins) = pins.loadManifest() {
            XCTAssertEqual(pins.count, 1)
        } else {
            XCTFail("刚写入的清单应成功读取")
        }
    }

    func testZeroByteAndBlankPinManifestIsCorruptedAndDoesNotOverwrite() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-manifest-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        try Data().write(to: store.manifestURL)
        XCTAssertEqual(store.loadManifest(), .corrupted)
        XCTAssertFalse(store.canOverwriteManifest)
        XCTAssertThrowsError(try store.saveRecords([]))
        XCTAssertEqual(try Data(contentsOf: store.manifestURL).count, 0)

        try Data([0x20, 0x0A, 0x09]).write(to: store.manifestURL)
        XCTAssertEqual(store.loadManifest(), .corrupted)
        XCTAssertFalse(store.canOverwriteManifest)
        let blank = try Data(contentsOf: store.manifestURL)
        XCTAssertThrowsError(try store.saveRecords([]))
        XCTAssertEqual(try Data(contentsOf: store.manifestURL), blank)
    }

    func testSaveRecordsReChecksDiskAndDoesNotOverwriteRuntimeCorruption() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-manifest-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        try store.saveRecords([])
        XCTAssertTrue(store.canOverwriteManifest)
        let garbage = Data("{ truncated".utf8)
        try garbage.write(to: store.manifestURL)
        XCTAssertFalse(store.canOverwriteManifest)
        XCTAssertThrowsError(try store.saveRecords([]))
        XCTAssertEqual(try Data(contentsOf: store.manifestURL), garbage)
    }

    func testPinManifestMissingIsEmptyAndWritable() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-manifest-missing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        XCTAssertEqual(store.loadManifest(), .missing)
        XCTAssertTrue(store.canOverwriteManifest)
        try store.saveRecords([])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.manifestURL.path))
    }

    func testCorruptPinManifestDoesNotOverwrite() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-manifest-corrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let original = Data("{ not-json ".utf8)
        try original.write(to: store.manifestURL)
        XCTAssertEqual(store.loadManifest(), .corrupted)
        XCTAssertFalse(store.canOverwriteManifest)
        XCTAssertThrowsError(try store.saveRecords([])) { error in
            XCTAssertEqual(error as? PinStore.PinStoreError, .manifestCorrupted)
        }
        XCTAssertEqual(try Data(contentsOf: store.manifestURL), original)
    }

    func testUnsupportedPinSchemaDoesNotOverwrite() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-manifest-schema-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let payload = """
        {"schemaVersion":99,"pins":[]}
        """
        try Data(payload.utf8).write(to: store.manifestURL)
        XCTAssertEqual(store.loadManifest(), .corrupted)
        XCTAssertFalse(store.canOverwriteManifest)
        XCTAssertThrowsError(try store.saveRecords([]))
        XCTAssertEqual(String(data: try Data(contentsOf: store.manifestURL), encoding: .utf8), payload)
    }

    func testPinManifestIsolatesBadRecordsAndKeepsFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-manifest-partial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let goodID = UUID()
        let payload = """
        {"schemaVersion":1,"pins":[
          {"id":"\(goodID.uuidString)","fileName":"keep.png","frame":[1,2,3,4],"alpha":1,"alwaysOnTop":true,"initialDisplaySize":[3,4],"isHidden":false},
          {"id":"not-a-uuid","fileName":"drop.png"}
        ]}
        """
        let original = Data(payload.utf8)
        try original.write(to: store.manifestURL)
        let loaded = store.loadManifest()
        guard case let .partial(pins) = loaded else {
            return XCTFail("expected partial, got \(loaded)")
        }
        XCTAssertEqual(pins.count, 1)
        XCTAssertEqual(pins[0].id, goodID)
        XCTAssertEqual(pins[0].fileName, "keep.png")
        XCTAssertFalse(store.canOverwriteManifest)
        XCTAssertThrowsError(try store.saveRecords(pins))
        XCTAssertEqual(try Data(contentsOf: store.manifestURL), original)
    }

    func testPinStoreSweepRemovesUnreferencedFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-orphan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let image = try makeTestImage(width: 20, height: 10)
        let kept = try store.adopt(image: image)
        let orphan = try store.adopt(image: image)
        let protected = try store.adopt(image: image)
        let removed = store.sweepOrphans(
            referencedFileNames: [kept.lastPathComponent],
            protectedURLs: [protected]
        )
        XCTAssertTrue(removed.contains(where: { $0.lastPathComponent == orphan.lastPathComponent }))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: protected.path))
    }

    func testPinAdoptPrefersCloneWithoutRequiringFallbackRead() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-adopt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PinStore(rootURL: root)
        let image = try makeTestImage(width: 16, height: 12)
        let source = root.appendingPathComponent("source.png")
        try ImageExporter.write(image, to: source, jpegQuality: 1)
        let adopted = try store.adopt(image: image, sourceURL: source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: adopted.path))
        XCTAssertTrue(SpaceSavingWriter.cloneOrLink(from: source, to: root.appendingPathComponent("clone-check.png")))
    }

    // MARK: - v1.4 回归：标注命中 / 选区钳位 / 文字缩放

    func testShapeOnlyHitsOutlineForSelection() {
        let rect = Annotation(
            kind: .rectangle(CGRect(x: 10, y: 10, width: 100, height: 50)),
            color: .red,
            lineWidth: 4
        )
        // 矩形只画边框：内部没有笔迹，选中不应命中；描边处命中
        XCTAssertFalse(rect.hitTestForSelection(CGPoint(x: 60, y: 35)), "矩形内部不应抢走内部标注的选中")
        XCTAssertTrue(rect.hitTestForSelection(CGPoint(x: 10, y: 35)))
        XCTAssertTrue(rect.hitTestForSelection(CGPoint(x: 60, y: 10)))

        // 椭圆同理
        let ellipse = Annotation(
            kind: .ellipse(CGRect(x: 10, y: 10, width: 100, height: 50)),
            color: .red,
            lineWidth: 4
        )
        XCTAssertFalse(ellipse.hitTestForSelection(CGPoint(x: 60, y: 35)))
        XCTAssertTrue(ellipse.hitTestForSelection(CGPoint(x: 60, y: 10)))

        // 箭头、画笔、序号仍按各自形状命中
        let arrow = Annotation(kind: .arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 100)), color: .red)
        XCTAssertTrue(arrow.hitTestForSelection(CGPoint(x: 50, y: 52)))
        XCTAssertFalse(arrow.hitTestForSelection(CGPoint(x: 10, y: 90)))
    }

    func testClampedKeepsOversizedAnnotationAnchoredToMinEdge() {
        let text = Annotation(
            kind: .text(origin: CGPoint(x: 10, y: 20), string: "Hello World", fontSize: 20, wrapWidth: nil),
            color: .red
        )
        let clamped = text.clamped(to: CGSize(width: 100, height: 200))
        XCTAssertEqual(clamped.contentBounds.minX, 0, accuracy: 0.5, "比选区宽的标注应锚定左边界")
        XCTAssertGreaterThanOrEqual(clamped.contentBounds.minX, -0.5, "不能被反向推出选区")

        // 宽度正常时仍按右边界钳位
        let small = Annotation(kind: .rectangle(CGRect(x: 80, y: 10, width: 40, height: 20)), color: .red)
        let clampedSmall = small.clamped(to: CGSize(width: 100, height: 100))
        XCTAssertEqual(clampedSmall.contentBounds.maxX, 100, accuracy: 0.5)
    }

    func testTextResizeMovesWithLeftHandleAndKeepsSingleLine() throws {
        let text = Annotation(
            kind: .text(origin: CGPoint(x: 20, y: 30), string: "Hello", fontSize: 24, wrapWidth: nil),
            color: .red
        )
        let bounds = text.contentBounds

        // 左侧手柄向左拖 40pt：文字要跟着走（原来会原地不动）
        var shifted = bounds
        shifted.origin.x -= 40
        shifted.size.width += 40
        let moved = text.mapped(from: bounds, to: shifted)
        guard case let .text(origin, _, _, _) = moved.kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertEqual(origin.x, bounds.minX - 40, accuracy: 0.5, "左侧手柄要带着文字一起移动")

        // 下边手柄向下拖 40pt：字号放大，但不能把单词撕成多行
        var taller = bounds
        taller.size.height += 40
        let scaled = text.mapped(from: bounds, to: taller)
        guard case let .text(_, string, fontSize, wrapWidth) = scaled.kind else {
            return XCTFail("Expected text annotation")
        }
        XCTAssertGreaterThan(fontSize, 24)
        XCTAssertNil(wrapWidth, "纵向放大不应让文字折行")
        XCTAssertEqual(TextMetrics.wrappedLines(string, fontSize: fontSize, wrapWidth: wrapWidth).count, 1)
    }

    func testTextSizeFromLinesMatchesStringMeasurement() {
        let string = "Hello World"
        let lines = TextMetrics.wrappedLines(string, fontSize: 18, wrapWidth: nil)
        XCTAssertEqual(
            TextMetrics.textSize(lines: lines, fontSize: 18, wrapWidth: nil),
            TextMetrics.textSize(string, fontSize: 18, wrapWidth: nil)
        )
        let wrapped = TextMetrics.wrappedLines(string, fontSize: 18, wrapWidth: 40)
        XCTAssertEqual(
            TextMetrics.textSize(lines: wrapped, fontSize: 18, wrapWidth: 40),
            TextMetrics.textSize(string, fontSize: 18, wrapWidth: 40)
        )
    }

    func testLargeEllipseOutlineHitBandIsNotUnderestimated() {
        let rect = CGRect(x: 0, y: 0, width: 4000, height: 2000)
        let ellipse = Annotation(kind: .ellipse(rect), color: .red, lineWidth: 4)
        // 上边缘内侧 2pt：命中带按真实距离算，不能被采样近似吞掉
        XCTAssertTrue(
            ellipse.hitTestForSelection(CGPoint(x: rect.midX, y: rect.minY + 2)),
            "大椭圆描边内侧 2pt 应命中"
        )
        XCTAssertTrue(ellipse.hitTestForSelection(CGPoint(x: rect.midX, y: rect.minY)))
        XCTAssertFalse(
            ellipse.hitTestForSelection(CGPoint(x: rect.midX, y: rect.minY + 40)),
            "离描边 40pt 不应命中"
        )
    }

    /// 椭圆描边距离必须按真实几何算：折线采样在超大椭圆上会偏出数个点，
    /// 命中带宽度随之缩水。采样点刻意落在相邻折线顶点之间（折线近似误差最大的位置）。
    func testEllipseOutlineDistanceIsGeometricallyAccurate() {
        let rect = CGRect(x: 0, y: 0, width: 4000, height: 2000)
        let rx = rect.width / 2
        let ry = rect.height / 2
        for step in 0..<48 {
            let angle = (Double(step) + 0.5) * Double.pi / 24
            let onEdge = CGPoint(
                x: rect.midX + rx * CGFloat(cos(angle)),
                y: rect.midY + ry * CGFloat(sin(angle))
            )
            XCTAssertLessThan(
                Geometry.distanceToEllipseOutline(onEdge, rect: rect),
                1,
                "椭圆描边上的点到描边距离应接近 0（角度 \(step)）"
            )
        }
    }

    /// 离边界几 pt 的点同样要算准：只测边界上的点会让任何 |r−1|×scale 公式
    /// 都返回 0，守不住「曲率半径换算写错」这种情况。
    func testEllipseOutlineDistanceIsAccurateAwayFromBoundary() {
        let rect = CGRect(x: 0, y: 0, width: 4000, height: 2000)
        let rx = rect.width / 2
        let ry = rect.height / 2
        for step in 0..<24 {
            let angle = (Double(step) + 0.5) * Double.pi / 24
            let onEdge = CGPoint(
                x: rect.midX + rx * CGFloat(cos(angle)),
                y: rect.midY + ry * CGFloat(sin(angle))
            )
            // 沿内法线往里走 5pt：到描边的真实距离就是 5pt
            let normalX = CGFloat(cos(angle)) / rx
            let normalY = CGFloat(sin(angle)) / ry
            let normalLength = hypot(normalX, normalY)
            let inward = CGPoint(
                x: onEdge.x - 5 * normalX / normalLength,
                y: onEdge.y - 5 * normalY / normalLength
            )
            XCTAssertEqual(
                Geometry.distanceToEllipseOutline(inward, rect: rect),
                5,
                accuracy: 0.05,
                "离边界 5pt 的点到描边距离应约等于 5pt（角度 \(step)）"
            )
        }
    }

    // MARK: - Helpers

    private func makeTestImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.22, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for index in 0..<6 {
            context.setFillColor(NSColor(
                hue: CGFloat(index) / 6,
                saturation: 0.65,
                brightness: 0.9,
                alpha: 1
            ).cgColor)
            context.fill(CGRect(
                x: index * width / 7,
                y: height / 3,
                width: width / 9,
                height: height / 3
            ))
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// 带随机噪点的测试图：真实截图有高频细节，压缩率才接近实际
    private func makeNoisyTestImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func next() -> Double {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return Double(seed % 1000) / 1000.0
        }
        for y in 0..<height {
            for x in 0..<width {
                let value = next()
                context.setFillColor(NSColor(
                    calibratedRed: value,
                    green: 1 - value,
                    blue: next(),
                    alpha: 1
                ).cgColor)
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }
}
