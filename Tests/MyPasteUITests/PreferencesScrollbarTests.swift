import AppKit
import MyPasteCore
import XCTest
@testable import MyPasteUI

/// 设置窗口滚动条回归：必须是系统标准滚动条（覆盖式，不占布局宽度、不留灰槽）。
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
        XCTAssertEqual(scrollViews.count, 5, "快捷键 / 截图 / 录屏 / 系统 / 使用说明 五个分页")
        for scrollView in scrollViews {
            XCTAssertEqual(scrollView.scrollerStyle, .overlay)
            XCTAssertFalse(scrollView.hasHorizontalScroller)
            guard let scroller = scrollView.verticalScroller else {
                return XCTFail("分页缺少垂直滚动条")
            }
            XCTAssertEqual(
                String(describing: type(of: scroller)),
                "NSScroller",
                "滚动条必须是系统标准实现，不能再套自绘子类"
            )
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

    /// 标准滚动条自己跟随裁剪视图：滚动后滑块位置必须推进，且内容超出一屏时滚动条可用。
    @MainActor
    func testStandardScrollerFollowsScrollPosition() throws {
        let (controller, defaults) = try makeController()
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        guard let root = controller.makeSnapshotContentView(pageIndex: 1),
              let scrollView = Self.scrollViews(in: root).first(where: { !$0.isHidden }),
              let scroller = scrollView.verticalScroller else {
            return XCTFail("截图分页的滚动视图不可用")
        }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(scroller.isEnabled, "截图分页内容超出一屏，滚动条应可用")
        XCTAssertGreaterThan(scroller.knobProportion, 0)
        XCTAssertLessThan(scroller.knobProportion, 1)

        let before = scroller.doubleValue
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 8))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        XCTAssertGreaterThan(scroller.doubleValue, before, "滚动后标准滑块应跟随内容位置")
    }

    // MARK: - 辅助

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scrollView = view as? NSScrollView { result.append(scrollView) }
        for subview in view.subviews { result.append(contentsOf: scrollViews(in: subview)) }
        return result
    }
}
