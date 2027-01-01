import AppKit
import MyPasteCore
import XCTest
@testable import MyPasteUI

/// 设置窗口滚动条回归：覆盖式（不占布局宽度、不留灰槽）+ 主题滑块（滚动时浮现、随后淡出）。
/// 旧式滚动条会占掉 17pt 布局宽度，文档比可视区宽时触控板还能横向拖动内容。
final class PreferencesScrollbarTests: XCTestCase {
    private static let suite = "com.mypaste.tests.preferences-scrollbar"

    @MainActor
    private func makeController() throws -> (PreferencesWindowController, UserDefaults) {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        defaults.removePersistentDomain(forName: Self.suite)
        let settings = AppSettings(defaults: defaults)
        settings.captureShortcut = .capture
        settings.pinShortcut = .pin
        settings.fullScreenShortcut = .fullScreen
        return (PreferencesWindowController(settings: settings, onHotkeysChanged: { [] }), defaults)
    }

    @MainActor
    func testPagesUseOverlayScrollersWithoutReservingLayoutWidth() throws {
        let (controller, defaults) = try makeController()
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        guard let root = controller.makeSnapshotContentView(pageIndex: 1) else {
            return XCTFail("设置窗口内容视图不可用")
        }
        root.layoutSubtreeIfNeeded()

        XCTAssertEqual(root.bounds.width, 880, "滚动条不占布局宽度后窗口应保持 880 宽")
        let scrollViews = Self.scrollViews(in: root)
        XCTAssertEqual(scrollViews.count, 5, "快捷键 / 截图与保存 / 系统 / 使用说明 / 录屏 五个分页")
        for scrollView in scrollViews {
            XCTAssertEqual(scrollView.scrollerStyle, .overlay)
            XCTAssertTrue(scrollView.verticalScroller is PrefsScroller)
            guard let document = scrollView.documentView else {
                return XCTFail("分页缺少文档视图")
            }
            XCTAssertEqual(
                scrollView.contentView.frame.width,
                document.frame.width,
                "文档宽度必须等于可视区宽度，否则会出现横向滚动"
            )
        }
    }

    /// 空闲时不留滑块；滚动后出现主题滑块；停止滚动后淡出。
    @MainActor
    func testThemedKnobAppearsWhileScrollingAndFadesOut() throws {
        let (controller, defaults) = try makeController()
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        guard let root = controller.makeSnapshotContentView(pageIndex: 1),
              let scrollView = Self.scrollViews(in: root).first(where: { !$0.isHidden }),
              let scroller = scrollView.verticalScroller as? PrefsScroller else {
            return XCTFail("截图分页的滚动视图不可用")
        }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(scroller.isEnabled, "截图分页内容超出一屏，滚动条应可用")

        XCTAssertEqual(Self.knobPixelCount(in: root, scroller: scroller), 0, "空闲时不应留下滑块")

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 8))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        XCTAssertGreaterThan(Self.knobPixelCount(in: root, scroller: scroller), 1000, "滚动后应出现滑块")

        RunLoop.current.run(until: Date().addingTimeInterval(1.6))
        XCTAssertEqual(Self.knobPixelCount(in: root, scroller: scroller), 0, "停止滚动后滑块应淡出")
    }

    // MARK: - 辅助

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scrollView = view as? NSScrollView { result.append(scrollView) }
        for subview in view.subviews { result.append(contentsOf: scrollViews(in: subview)) }
        return result
    }

    /// 统计滚动条所在列里既不是窗口底色、也不是页脚分隔线的像素数。
    /// 底色与分隔线都从 `PrefsTheme` 读，不写死 RGB：换主题配色时这条用例仍然测的是
    /// 「空闲不留滑块 / 滚动出现 / 停手淡出」，而不是某个具体的颜色值。
    @MainActor
    private static func knobPixelCount(in root: NSView, scroller: NSScroller) -> Int {
        guard let representation = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return 0 }
        root.cacheDisplay(in: root.bounds, to: representation)
        let frame = root.convert(scroller.frame, from: scroller.superview)
        let scale = CGFloat(representation.pixelsWide) / max(1, root.bounds.width)
        let minX = Int(frame.minX * scale)
        let maxX = min(representation.pixelsWide, Int(frame.maxX * scale))

        func components(_ color: NSColor) -> (Int, Int, Int) {
            let resolved = color.usingColorSpace(.sRGB) ?? color
            return (
                Int(round(resolved.redComponent * 255)),
                Int(round(resolved.greenComponent * 255)),
                Int(round(resolved.blueComponent * 255))
            )
        }
        let background = components(PrefsTheme.windowBackground)
        let rule = components(PrefsTheme.separator)

        var count = 0
        for y in 0..<representation.pixelsHigh {
            for x in minX..<maxX {
                guard let color = representation.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let red = Int(round(color.redComponent * 255))
                let green = Int(round(color.greenComponent * 255))
                let blue = Int(round(color.blueComponent * 255))
                let isWindowBackground = abs(red - background.0) <= 8
                    && abs(green - background.1) <= 8
                    && abs(blue - background.2) <= 8
                // 发丝线会落在非整数像素上被抗锯齿，颜色是分隔线与底色的混合：按容差排除
                let isFooterRule = abs(red - rule.0) <= 6
                    && abs(green - rule.1) <= 6
                    && abs(blue - rule.2) <= 6
                if !isWindowBackground, !isFooterRule { count += 1 }
            }
        }
        return count
    }
}
