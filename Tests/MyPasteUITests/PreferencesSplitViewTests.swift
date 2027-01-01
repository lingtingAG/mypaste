import AppKit
import MyPasteCore
import XCTest
@testable import MyPasteUI

final class PreferencesSplitViewTests: XCTestCase {
    private static let suite = "com.mypaste.tests.preferences-splitview"

    @MainActor
    private func makeSettings() throws -> (AppSettings, UserDefaults) {
        _ = NSApplication.shared
        let defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        defaults.removePersistentDomain(forName: Self.suite)
        return (AppSettings(defaults: defaults), defaults)
    }

    @MainActor
    func testSettingsUsesSidebarSplitItemWithoutCoveringMaterial() throws {
        let (settings, defaults) = try makeSettings()
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        let root = try XCTUnwrap(controller.makeSnapshotContentView())
        root.layoutSubtreeIfNeeded()

        let splitView = try XCTUnwrap(root.descendants(of: NSSplitView.self).first)
        XCTAssertEqual(splitView.arrangedSubviews.count, 2)
        XCTAssertEqual(root.bounds.width, 880)

        let controllerSplit = try XCTUnwrap(controller.splitViewController)
        XCTAssertEqual(controllerSplit.splitViewItems.count, 2)
        let sideItem = controllerSplit.splitViewItems[0]
        XCTAssertEqual(sideItem.behavior, .sidebar)
        XCTAssertFalse(sideItem.canCollapse)
        XCTAssertEqual(sideItem.minimumThickness, 208)
        XCTAssertEqual(sideItem.maximumThickness, 208)

        let sidebarView = sideItem.viewController.view
        XCTAssertTrue(
            sidebarView.descendants(of: NSVisualEffectView.self).isEmpty,
            "侧栏里不能再放 NSVisualEffectView，否则挡住系统玻璃侧栏"
        )
        XCTAssertTrue(
            sidebarView.descendants(of: NSScrollView.self).isEmpty,
            "侧栏不应含滚动视图，避免可见分页查找命中侧栏"
        )
    }

    @MainActor
    func testPageSelectionStillUpdatesTitleAndPersistsPage() throws {
        let (settings, defaults) = try makeSettings()
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        _ = controller.makeSnapshotContentView()
        controller.selectPage(.recording, animated: false)

        XCTAssertEqual(controller.window?.title, "MyPaste 设置 · 录屏")
        XCTAssertEqual(AppSettings(defaults: defaults).preferencesPage, PreferencesPage.recording.rawValue)
    }
}
