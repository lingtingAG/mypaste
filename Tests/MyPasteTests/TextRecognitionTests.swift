import AppKit
import XCTest
@testable import MyPasteCore

final class TextRecognitionTests: XCTestCase {
    func testRecognizesMixedChineseAndEnglishLines() throws {
        let lines = ["MyPaste 截图取字", "Vision OCR 2027", "识别准确率测试"]
        let image = try XCTUnwrap(Self.makeImage(lines: lines))
        guard case let .success(recognized) = TextRecognition.recognize(image) else {
            return XCTFail("应识别出文字")
        }
        let joined = recognized.map(\.text).joined(separator: "\n")
        for token in ["MyPaste", "Vision", "2027", "识别"] {
            XCTAssertTrue(joined.contains(token), "漏识别 \(token)：\(joined)")
        }
    }

    /// 语言顺序退化成「中文优先」时，代码里的半角括号会被识别成全角
    func testCodeLineKeepsAsciiPunctuation() throws {
        let image = try XCTUnwrap(Self.makeImage(lines: ["func main() {", "print(\"hello\") }"]))
        guard case let .success(recognized) = TextRecognition.recognize(image) else {
            return XCTFail("应识别出文字")
        }
        let joined = recognized.map(\.text).joined(separator: "\n")
        XCTAssertTrue(joined.contains("(") && joined.contains(")"), "半角括号丢失：\(joined)")
        for fullWidth in ["（", "）", "｛", "｝"] {
            XCTAssertFalse(joined.contains(fullWidth), "标点被全角化：\(joined)")
        }
    }

    func testBlankImageReportsEmpty() throws {
        let image = try XCTUnwrap(Self.makeImage(lines: []))
        guard case .failure(.empty) = TextRecognition.recognize(image) else {
            return XCTFail("空白图应返回 .empty")
        }
    }

    func testLinesComeBackTopToBottom() throws {
        let image = try XCTUnwrap(Self.makeImage(lines: ["FIRST LINE", "SECOND LINE"]))
        guard case let .success(recognized) = TextRecognition.recognize(image) else {
            return XCTFail("应识别出文字")
        }
        XCTAssertGreaterThanOrEqual(recognized.count, 2)
        XCTAssertTrue(recognized[0].text.contains("FIRST"), "首行应排在最前：\(recognized.map(\.text))")
        XCTAssertLessThan(recognized[0].pixelRect.minY, recognized[1].pixelRect.minY)
    }

    func testNormalizedBoxConvertsToTopLeftPixelRect() throws {
        let image = try XCTUnwrap(Self.makeImage(lines: [], width: 200, height: 100))
        let rect = TextRecognition.pixelRect(
            of: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25),
            in: image
        )
        XCTAssertEqual(rect, CGRect(x: 50, y: 25, width: 100, height: 25))
    }

    /// 同一行被 Vision 切成多段时基线会抖动。把容差写进 sorted 的比较器会构成
    /// a≈b、b≈c 但 a<c 的环，破坏严格弱序后排序结果未定义（实测排成 B A C）。
    func testSameLineSegmentsSortLeftToRightDespiteBaselineJitter() {
        let lines = [
            RecognizedLine(text: "A", pixelRect: CGRect(x: 30, y: 0, width: 40, height: 12)),
            RecognizedLine(text: "B", pixelRect: CGRect(x: 20, y: 0.9, width: 40, height: 12)),
            RecognizedLine(text: "C", pixelRect: CGRect(x: 10, y: 1.8, width: 40, height: 12)),
        ]
        XCTAssertEqual(TextRecognition.readingOrder(lines).map(\.text), ["C", "B", "A"])
    }

    /// 行距超过行高一半就分行；每行内部仍自左而右，不受抖动影响
    func testReadingOrderGroupsColumnsPerLine() {
        let lines = [
            RecognizedLine(text: "下右", pixelRect: CGRect(x: 200, y: 40, width: 60, height: 20)),
            RecognizedLine(text: "上左", pixelRect: CGRect(x: 10, y: 0, width: 60, height: 20)),
            RecognizedLine(text: "下左", pixelRect: CGRect(x: 10, y: 42, width: 60, height: 20)),
            RecognizedLine(text: "上右", pixelRect: CGRect(x: 200, y: 1, width: 60, height: 20)),
        ]
        XCTAssertEqual(
            TextRecognition.readingOrder(lines).map(\.text),
            ["上左", "上右", "下左", "下右"]
        )
    }

    private static func makeImage(
        lines: [String],
        width: Int = 1000,
        height: Int = 420,
        fontSize: CGFloat = 32
    ) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = BitmapContext.make(width: width, height: height, colorSpace: colorSpace)
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        // 位图上下文是左下原点：flipped: false + 自下而上的 y 才能画出正向文字
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize),
            .foregroundColor: NSColor.black,
        ]
        for (index, line) in lines.enumerated() {
            let top = 40 + CGFloat(index) * (fontSize + 28)
            (line as NSString).draw(
                at: CGPoint(x: 40, y: CGFloat(height) - top - fontSize),
                withAttributes: attributes
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
