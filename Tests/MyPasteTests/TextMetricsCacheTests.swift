import AppKit
import XCTest
@testable import MyPasteCore

/// 文本排版缓存的契约测试。
///
/// 背景：`TextMetrics.textSize` / `wrappedLines` 是 (string, fontSize, wrapWidth) 的纯函数，
/// 但文本标注的 bounds / contentBounds / drawnBounds / hitTest 每帧都会重算，
/// 每次都重新走一遍 CTTypesetter（实测四行折行文本约 0.21 ms/次）。
/// 加缓存后同一帧内只排一次版；这里保证缓存不改变结果、也不会把不同输入混在一起。
final class TextMetricsCacheTests: XCTestCase {
    /// 缓存命中与重新排版必须一致。
    /// 空串走 `textSize(_:)` 的早退分支（宽 1、高 = 字号），不参与这条等价比较。
    func testCacheMatchesFreshLayout() {
        let strings = [
            "short",
            "第一行\n第二行\n第三行",
            "Release checklist for the capture editor with a long line that has to wrap",
            "trailing space \n\n and empty lines"
        ]
        for string in strings {
            for fontSize in [10.0, 14.0, 20.0, 48.0] {
                for wrapWidth in [CGFloat?.none, 80.0, 320.0] {
                    let cached = TextMetrics.textSize(string, fontSize: fontSize, wrapWidth: wrapWidth)
                    let fresh = TextMetrics.textSize(
                        lines: TextMetrics.layoutLines(string, fontSize: fontSize, wrapWidth: wrapWidth),
                        fontSize: fontSize,
                        wrapWidth: wrapWidth
                    )
                    XCTAssertEqual(
                        cached, fresh,
                        "textSize 缓存与重新排版不一致：\(string.prefix(12))… \(fontSize)pt \(String(describing: wrapWidth))"
                    )
                }
            }
        }
    }

    /// 缓存键必须覆盖全部输入：字符串、字号、折行宽度任一变化都要重新排版。
    func testCacheSeparatesInputs() {
        let base = TextMetrics.textSize("cache key", fontSize: 14, wrapWidth: 120)
        XCTAssertNotEqual(base, TextMetrics.textSize("cache key", fontSize: 20, wrapWidth: 120))
        XCTAssertNotEqual(base, TextMetrics.textSize("cache key", fontSize: 14, wrapWidth: 40))
        XCTAssertNotEqual(base, TextMetrics.textSize("cache key!", fontSize: 14, wrapWidth: 120))
        XCTAssertEqual(base, TextMetrics.textSize("cache key", fontSize: 14, wrapWidth: 120))
    }

    /// 空串的早退契约：宽 1、高 = 字号。
    func testEmptyStringKeepsItsEarlyReturn() {
        for fontSize in [10.0, 20.0, 48.0] {
            XCTAssertEqual(
                TextMetrics.textSize("", fontSize: fontSize),
                CGSize(width: 1, height: fontSize)
            )
        }
    }

    /// 折行结果同样进缓存，且与重新排版一致。
    func testWrappedLinesCacheMatchesFreshLayout() {
        let string = "wrap this line at the given width and keep the words intact"
        for wrapWidth in [60.0, 120.0, 400.0] {
            XCTAssertEqual(
                TextMetrics.wrappedLines(string, fontSize: 14, wrapWidth: wrapWidth),
                TextMetrics.layoutLines(string, fontSize: 14, wrapWidth: wrapWidth)
            )
        }
    }
}
