import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 渲染期缓存的回归测试：字体、文本测量、颜色文案缓存 + 标注内容指纹。
///
/// 这些缓存存在的唯一理由是「省掉每帧重复计算」，所以断言的重点是：
/// 1. 缓存命中时结果与直接计算完全一致（像素不能变）；
/// 2. 指纹覆盖全部影响渲染结果的字段（漏一个字段就会复用过期位图）。
@MainActor
final class RenderCacheTests: XCTestCase {
    // MARK: - 字体缓存

    func testFontCacheReturnsSameInstanceForSameRequest() {
        let first = RenderFontCache.font(size: 11.5, weight: .semibold)
        let second = RenderFontCache.font(size: 11.5, weight: .semibold)
        XCTAssertTrue(first === second, "同尺寸同字重的字体应命中缓存")
        XCTAssertEqual(first.pointSize, 11.5, accuracy: 0.001)
        let other = RenderFontCache.font(size: 11.5, weight: .regular)
        XCTAssertFalse(first === other, "不同字重不应共用同一实例")
        XCTAssertEqual(other.pointSize, 11.5, accuracy: 0.001)
    }

    /// 等宽系统字体（放大镜信息条用）是另一个变体，不能与等宽数字字体混用
    func testMonospacedSystemFontIsCachedSeparatelyFromDigitFont() {
        let digit = RenderFontCache.font(size: 11.5, weight: .semibold)
        let mono = RenderFontCache.monospacedSystemFont(size: 11.5, weight: .semibold)
        XCTAssertFalse(digit === mono, "等宽数字字体与等宽系统字体不是同一个字体")
        XCTAssertTrue(mono === RenderFontCache.monospacedSystemFont(size: 11.5, weight: .semibold))
    }

    // MARK: - 文本测量缓存

    func testMeasureCacheReturnsSameSizeAndMatchesDirectMeasurement() {
        let font = RenderFontCache.font(size: 11.5, weight: .semibold)
        let text = "1920 × 1080"
        let first = RenderFontCache.measure(text, font: font)
        let second = RenderFontCache.measure(text, font: font)
        XCTAssertEqual(first, second, "同一文本 + 同一字体的测量结果必须一致")
        // 与直接测量逐值相等：角标宽度按它算，偏差会改变像素输出
        let direct = (text as NSString).size(withAttributes: [.font: font])
        XCTAssertEqual(first.width, direct.width, accuracy: 0.0001)
        XCTAssertEqual(first.height, direct.height, accuracy: 0.0001)
    }

    func testMeasureCacheSeparatesDifferentFonts() {
        let digit = RenderFontCache.font(size: 11.5, weight: .semibold)
        let mono = RenderFontCache.monospacedSystemFont(size: 11.5, weight: .semibold)
        let text = "1920 × 1080"
        let digitSize = RenderFontCache.measure(text, font: digit)
        let monoSize = RenderFontCache.measure(text, font: mono)
        XCTAssertNotEqual(digitSize.width, monoSize.width, "两种字体的字宽不同，不能共用测量结果")
        XCTAssertEqual(monoSize.width, (text as NSString).size(withAttributes: [.font: mono]).width, accuracy: 0.0001)
    }

    // MARK: - 颜色文案缓存

    func testColorTextCacheMatchesDirectFormatting() {
        let color = RGBAColor(red: 0.1, green: 0.2, blue: 0.9)
        let first = RenderColorTextCache.displayText(for: color)
        let second = RenderColorTextCache.displayText(for: color)
        XCTAssertEqual(first, second, "同一颜色应命中缓存并返回相同结果")
        XCTAssertEqual(first.hex, color.hexString)
        XCTAssertEqual(first.hexUpper, color.hexString.uppercased())
        XCTAssertEqual(first.rgb, color.rgbDescription)
    }

    func testColorTextCacheDistinguishesColors() {
        let red = RenderColorTextCache.displayText(for: .red)
        let blue = RenderColorTextCache.displayText(for: .blue)
        XCTAssertNotEqual(red, blue)
        XCTAssertNotEqual(red.hex, blue.hex)
    }

    // MARK: - 标注位图缓存键（== 恒等快路径）

    /// 未突变的标注集合重复取缓存必须命中同一位图、不重渲染。
    /// Swift 数组在共享存储（COW 未突变）时 `==` 走 O(1) 恒等快路径；
    /// 守住"不要换成每帧全量哈希的指纹"——那会把 O(1) 命中变成 O(n)。
    func testAnnotationLayerReusesCacheWhenAnnotationsUnchanged() throws {
        let canvas = try makeCanvas()
        let selection = CGRect(x: 0, y: 0, width: 8, height: 8)
        let annotations = [
            Annotation(kind: .rectangle(CGRect(x: 1, y: 1, width: 4, height: 4)), color: .blue, lineWidth: 2)
        ]
        let first = canvas.annotationLayer(for: selection, annotations: annotations, cached: nil)
        XCTAssertNotNil(first.image)
        let before = canvas.annotationLayerRenderCount

        // 同一数组（共享存储）再取：命中缓存，不重渲染
        let second = canvas.annotationLayer(for: selection, annotations: annotations, cached: first.cache)
        XCTAssertEqual(canvas.annotationLayerRenderCount, before, "未突变不应重渲染")
        XCTAssertTrue(second.image === first.image, "命中缓存应复用同一位图")

        // 内容突变（颜色）必须重渲染
        var mutated = annotations
        mutated[0] = Annotation(kind: annotations[0].kind, color: .red, lineWidth: 2)
        let third = canvas.annotationLayer(for: selection, annotations: mutated, cached: second.cache)
        XCTAssertGreaterThan(canvas.annotationLayerRenderCount, before, "内容变化必须重渲染")
        XCTAssertFalse(third.image === first.image)
    }

    /// 层叠顺序变化必须重渲染（== 对顺序敏感）
    func testAnnotationLayerRebuildsWhenOrderChanges() throws {
        let canvas = try makeCanvas()
        let selection = CGRect(x: 0, y: 0, width: 8, height: 8)
        let a = Annotation(kind: .rectangle(CGRect(x: 0, y: 0, width: 4, height: 4)), color: .blue, lineWidth: 2)
        let b = Annotation(kind: .ellipse(CGRect(x: 2, y: 2, width: 4, height: 4)), color: .green, lineWidth: 2)
        let first = canvas.annotationLayer(for: selection, annotations: [a, b], cached: nil)
        let before = canvas.annotationLayerRenderCount
        let reordered = canvas.annotationLayer(for: selection, annotations: [b, a], cached: first.cache)
        XCTAssertGreaterThan(canvas.annotationLayerRenderCount, before, "层叠顺序变化必须重渲染")
        XCTAssertFalse(reordered.image === first.image)
    }

    // MARK: - 辅助

    private func makeCanvas() throws -> SelectionCanvasView {
        _ = NSApplication.shared
        let context = CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.darkGray.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = context.makeImage()!
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let captured = CapturedScreen(screen: screen, image: image, scale: 1)
        return SelectionCanvasView(captured: captured, mode: .edit)
    }
}
