import AppKit
import XCTest
@testable import MyPasteCore

/// 标注包围盒的契约测试。
///
/// 背景：`bounds`（命中 / 缓存）、`drawnBounds`（脏区）、`contentBounds`（缩放手柄与钳位）
/// 曾经各写一遍 switch。改了一处忘了另一处，症状是画布上残留旧笔画的边缘、
/// 或者大线宽的荧光笔 / 箭头翼点不中。现在三者只在 `Annotation.geometry` 里算一次，
/// 这里的测试把"谁必须覆盖谁"钉死，任何一侧被改小都会在这里失败。
final class AnnotationGeometryContractTests: XCTestCase {
    private func sampleKinds() -> [(name: String, kind: AnnotationKind)] {
        let rect = CGRect(x: 40, y: 60, width: 220, height: 120)
        let points = [CGPoint(x: 10, y: 20), CGPoint(x: 90, y: 140), CGPoint(x: 200, y: 60)]
        return [
            ("rectangle", .rectangle(rect)),
            ("ellipse", .ellipse(rect)),
            ("arrow", .arrow(from: CGPoint(x: 30, y: 40), to: CGPoint(x: 260, y: 180))),
            ("pen", .pen(points: points)),
            ("marker", .marker(points: points)),
            ("text", .text(origin: CGPoint(x: 20, y: 30), string: "契约测试 contract", fontSize: 18, wrapWidth: 200)),
            ("mosaic", .mosaic(points: points)),
            ("blur", .blur(rect)),
            ("number", .number(center: CGPoint(x: 120, y: 90), value: 1))
        ]
    }

    /// 浮点容差下的包含判断：`union` 会重算 min/max，末位会差 1e-13，
    /// 直接用 `==` 比较会把真正的包含关系判成失败。
    private func contains(_ outer: CGRect, _ inner: CGRect, tolerance: CGFloat = 0.001) -> Bool {
        inner.minX >= outer.minX - tolerance
            && inner.minY >= outer.minY - tolerance
            && inner.maxX <= outer.maxX + tolerance
            && inner.maxY <= outer.maxY + tolerance
    }

    /// painted ⊇ hit ⊇ content：脏区漏标会留残影，命中取小会点不中。
    func testPaintedCoversHitAndHitCoversContent() {
        for (name, kind) in sampleKinds() {
            for lineWidth in [1.0, 2.0, 4.0, 8.0, 16.0, 32.0] {
                let geometry = Annotation.geometry(for: kind, lineWidth: lineWidth)
                XCTAssertTrue(
                    contains(geometry.hit, geometry.content),
                    "\(name) lineWidth=\(lineWidth)：hit 必须覆盖 content"
                )
                XCTAssertTrue(
                    contains(geometry.painted, geometry.hit),
                    "\(name) lineWidth=\(lineWidth)：painted 必须覆盖 hit，否则脏区会留下残影"
                )
            }
        }
    }

    /// 荧光笔按 max(8, lineWidth * 3.6) 画，远宽于 hit 的外扩：
    /// 脏区必须按真实笔迹算，不能退回 hit。
    func testMarkerPaintedCoversActualStrokeWidth() {
        let points = [CGPoint(x: 10, y: 20), CGPoint(x: 90, y: 140), CGPoint(x: 200, y: 60)]
        for lineWidth in [4.0, 8.0, 16.0, 32.0] {
            let annotation = Annotation(kind: .marker(points: points), lineWidth: lineWidth)
            let strokeHalf = max(8, lineWidth * 3.6) / 2
            let edge = CGPoint(x: annotation.bounds.maxX + strokeHalf - 0.5, y: annotation.bounds.midY)
            XCTAssertTrue(
                annotation.drawnBounds.contains(edge),
                "lineWidth=\(lineWidth)：荧光笔外沿必须落在脏区内"
            )
            XCTAssertFalse(
                annotation.bounds.contains(edge),
                "lineWidth=\(lineWidth)：hit 不该覆盖笔迹外沿（否则这条断言失去意义）"
            )
        }
    }

    /// 箭头翼按 headLength 展开，线宽大时同样超出 hit。
    func testArrowPaintedCoversWing() {
        let from = CGPoint(x: 30, y: 40)
        let to = CGPoint(x: 260, y: 180)
        for lineWidth in [4.0, 8.0, 16.0, 32.0] {
            let annotation = Annotation(kind: .arrow(from: from, to: to), lineWidth: lineWidth)
            let length = hypot(to.x - from.x, to.y - from.y)
            let wingHalf = min(max(11, lineWidth * 4.2), length) * 0.46
            let edge = CGPoint(x: annotation.bounds.maxX + wingHalf - 0.5, y: annotation.bounds.midY)
            XCTAssertTrue(
                annotation.drawnBounds.contains(edge),
                "lineWidth=\(lineWidth)：箭头翼必须落在脏区内"
            )
        }
    }

    /// 缩放手柄与钳位用 content：不能带任何外扩。
    func testContentBoundsHasNoPadding() {
        let rect = CGRect(x: 40, y: 60, width: 220, height: 120)
        for lineWidth in [1.0, 8.0, 32.0] {
            XCTAssertEqual(Annotation(kind: .rectangle(rect), lineWidth: lineWidth).contentBounds, rect)
            XCTAssertEqual(Annotation(kind: .blur(rect), lineWidth: lineWidth).contentBounds, rect)
        }
    }
}
