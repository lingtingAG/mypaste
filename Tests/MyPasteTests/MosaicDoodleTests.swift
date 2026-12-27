import AppKit
import XCTest
@testable import MyPasteCore

final class MosaicDoodleTests: XCTestCase {
    func testDefaultMosaicModeIsFreehandDoodle() throws {
        let suite = "com.mypaste.tests.mosaic.default.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.mosaicMode, .doodle, "默认应是铅笔式彩色涂鸦（对所有未显式存过该键的用户生效）")
        let omitted = Annotation(kind: .mosaic(points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)]))
        XCTAssertEqual(omitted.mosaicMode, settings.mosaicMode, "Annotation.init 默认模式必须与 AppSettings 默认一致")
    }

    func testMosaicBrushWidthPresetsMapToFourDiameters() {
        let diameters = Annotation.mosaicLineWidthPresets.map { Annotation.mosaicBrushWidth(lineWidth: $0) }
        XCTAssertEqual(diameters, [20, 32, 48, 64], "四档预设应精确对应 20/32/48/64 pt 笔刷直径")
        // 旧的默认线宽 4 也仍得到合理笔刷宽度（兼容既有测试构造）
        XCTAssertEqual(Annotation.mosaicBrushWidth(lineWidth: 4), 20)
    }

    func testColorDoodleRendersSelectedColorWithoutSamplingSource() throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(BitmapContext.make(width: 200, height: 100, colorSpace: space))
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)

        let doodle = Annotation(
            kind: .mosaic(points: [CGPoint(x: 30, y: 50), CGPoint(x: 100, y: 50), CGPoint(x: 170, y: 50)]),
            color: .orange,
            lineWidth: 8,
            mosaicMode: .doodle
        )
        // 故意传 source = nil：彩色涂鸦不依赖底图采样，颜色完全来自 color
        AnnotationRenderer.draw(annotation: doodle, in: context, source: nil)
        let image = try XCTUnwrap(context.makeImage())
        let sampler = PixelSampler(image: image)

        let painted = try XCTUnwrap(sampler.color(at: CGPoint(x: 100, y: 50)))
        XCTAssertGreaterThan(painted.red, 0.9)
        XCTAssertGreaterThan(painted.green, 0.4)
        XCTAssertLessThan(painted.blue, 0.2)
        XCTAssertEqual(painted.alpha, 1, accuracy: 0.02)

        let unpainted = try XCTUnwrap(sampler.color(at: CGPoint(x: 100, y: 10)))
        XCTAssertLessThan(unpainted.alpha, 0.05, "笔刷 32pt 半径 16，距中心 40pt 处不应被涂到")
    }

    func testPixelMosaicStillRequiresSourceAndSamplesBase() throws {
        // 像素模式在 source 为 nil 时不画任何颜色（与彩色涂鸦形成明确区分）
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(BitmapContext.make(width: 120, height: 100, colorSpace: space))
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)
        let pixelMosaic = Annotation(
            kind: .mosaic(points: [CGPoint(x: 20, y: 50), CGPoint(x: 100, y: 50)]),
            color: .orange, lineWidth: 8, mosaicMode: .pixel
        )
        AnnotationRenderer.draw(annotation: pixelMosaic, in: context, source: nil)
        let image = try XCTUnwrap(context.makeImage())
        let center = try XCTUnwrap(PixelSampler(image: image).color(at: CGPoint(x: 60, y: 50)))
        XCTAssertLessThan(center.alpha, 0.05)
    }

    func testMosaicGeometryAndHitTestFollowBrushWidth() {
        for mode in [MosaicMode.pixel, .doodle] {
            let lw: CGFloat = 16 // 笔刷直径 64pt
            let stroke = Annotation(
                kind: .mosaic(points: [CGPoint(x: 40, y: 50), CGPoint(x: 120, y: 50)]),
                color: .red, lineWidth: lw, mosaicMode: mode
            )
            XCTAssertTrue(stroke.hitTest(CGPoint(x: 80, y: 50 + 28), tolerance: 0))
            XCTAssertFalse(stroke.hitTest(CGPoint(x: 80, y: 50 + 40), tolerance: 0))
            XCTAssertGreaterThanOrEqual(stroke.drawnBounds.height, Annotation.mosaicBrushWidth(lineWidth: lw))
            XCTAssertGreaterThanOrEqual(stroke.bounds.height, stroke.contentBounds.height)
        }
    }
}
