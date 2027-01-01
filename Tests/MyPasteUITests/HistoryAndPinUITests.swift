import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class HistoryAndPinUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    private func makeEntry(
        id: String,
        fileName: String,
        width: CGFloat,
        height: CGFloat,
        hour: Int,
        minute: Int
    ) -> HistoryEntry {
        var components = DateComponents()
        components.year = 2027
        components.month = 1
        components.day = 2
        components.hour = hour
        components.minute = minute
        let date = Calendar.current.date(from: components)!
        return HistoryEntry(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(fileName)"),
            thumbnailURL: URL(fileURLWithPath: "/tmp/thumb-\(fileName)"),
            createdAt: date,
            pixelSize: CGSize(width: width, height: height),
            fileSize: 2048
        )
    }

    func testHistoryFilterMatchesKeywordsAndMultiTokenQueries() {
        let a = makeEntry(id: "a", fileName: "Snip-UniqueAlpha.png", width: 1920, height: 1080, hour: 19, minute: 30)
        let b = makeEntry(id: "b", fileName: "Snip-OtherBeta.png", width: 2560, height: 1440, hour: 9, minute: 5)

        XCTAssertTrue(HistoryFilter.matches(entry: a, query: ""))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "  uniquealpha "))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "01-02"))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "2027-01-02"))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "19:30"))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "1920×1080"))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "1920x1080"))
        XCTAssertTrue(HistoryFilter.matches(entry: a, query: "1920 19:30"), "多关键词应做 AND 匹配")
        XCTAssertFalse(HistoryFilter.matches(entry: a, query: "1920 2560"))
        XCTAssertFalse(HistoryFilter.matches(entry: a, query: "03-15"))
        XCTAssertFalse(HistoryFilter.matches(entry: a, query: "2026"))
        XCTAssertFalse(HistoryFilter.matches(entry: b, query: "Alpha"))

        XCTAssertEqual(HistoryFilter.filtered([a, b], query: "Beta").map(\.id), ["b"])
        XCTAssertEqual(HistoryFilter.filtered([a, b], query: "  ").map(\.id), ["a", "b"])
    }

    private func makeStoreAndPinBoard() throws -> (HistoryStore, PinBoard, [URL]) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-hist-ui-\(UUID().uuidString)", isDirectory: true)
        let historyRoot = root.appendingPathComponent("history", isDirectory: true)
        let pinRoot = root.appendingPathComponent("pins", isDirectory: true)
        try FileManager.default.createDirectory(at: historyRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pinRoot, withIntermediateDirectories: true)
        return (HistoryStore(rootURL: historyRoot), PinBoard(store: PinStore(rootURL: pinRoot)), [root])
    }

    private func makeImage(width: Int, height: Int) -> CGImage {
        let context = BitmapContext.make(width: width, height: height, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
        context.setFillColor(NSColor(srgbRed: 0.3, green: 0.5, blue: 0.7, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "等待超时")
    }

    private func gridAndSearch(in controller: HistoryWindowController) throws -> (HistoryGridView, NSSearchField, NSWindow) {
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === controller })
        let scroll = try XCTUnwrap(window.contentView?.descendants(of: NSScrollView.self).first)
        let grid = try XCTUnwrap(scroll.documentView as? HistoryGridView)
        let search = try XCTUnwrap(window.contentView?.descendants(of: NSSearchField.self).first)
        return (grid, search, window)
    }

    func testHistorySearchFieldFiltersCardsAndRestoresOnClear() throws {
        let (store, board, roots) = try makeStoreAndPinBoard()
        defer { for root in roots { try? FileManager.default.removeItem(at: root) } }
        for (w, h) in [(60, 40), (120, 80), (200, 100)] {
            try store.recordSync(makeImage(width: w, height: h), limit: 10)
        }
        let controller = HistoryWindowController(store: store, pinBoard: board)
        controller.showWindow()
        defer {
            for window in NSApp.windows where window.delegate === controller {
                window.close()
            }
        }
        waitUntil(3) { controller.testingEntryCount == 3 }
        let (grid, searchField, window) = try gridAndSearch(in: controller)
        XCTAssertEqual(searchField.accessibilityLabel(), "搜索历史截图")

        let entries = store.entries()
        let target = try XCTUnwrap(entries.last)
        let uniqueTail = String(target.url.deletingPathExtension().lastPathComponent.suffix(6))

        func typeInSearch(_ text: String) {
            searchField.stringValue = text
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: searchField)
        }

        let cardsBeforeFilter = grid.cards
        typeInSearch(uniqueTail)
        XCTAssertTrue(
            grid.cards.allSatisfy { card in cardsBeforeFilter.contains(where: { $0 === card }) },
            "搜索过滤必须复用已有卡片视图，不能全量销毁重建"
        )
        XCTAssertEqual(controller.testingEntryCount, 1, "输入文件名尾缀应只筛出那一张截图")
        XCTAssertEqual(grid.cards.count, 1)

        typeInSearch("zzzz-no-match-9999")
        XCTAssertEqual(controller.testingEntryCount, 0)
        XCTAssertEqual(grid.cards.count, 0)
        let noMatchLabel = window.contentView?.descendants(of: NSTextField.self).contains {
            !$0.isHidden && $0.stringValue.contains("没有匹配")
        } ?? false
        XCTAssertTrue(noMatchLabel, "无匹配结果时窗口应显示空结果说明")

        typeInSearch("")
        XCTAssertEqual(controller.testingEntryCount, 3)
        XCTAssertEqual(grid.cards.count, 3)
    }

    func testHistoryGridKeyboardNavigationAndDeleteFocusRestoration() throws {
        let (store, board, roots) = try makeStoreAndPinBoard()
        defer { for root in roots { try? FileManager.default.removeItem(at: root) } }
        for size in 40..<45 {
            try store.recordSync(makeImage(width: size, height: size), limit: 20)
        }
        let controller = HistoryWindowController(store: store, pinBoard: board)
        controller.showWindow()
        defer {
            for window in NSApp.windows where window.delegate === controller {
                window.close()
            }
        }
        waitUntil(3) { controller.testingEntryCount == 5 }
        let (grid, _, window) = try gridAndSearch(in: controller)
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(grid))

        for card in grid.cards {
            XCTAssertEqual(card.accessibilityRole(), .button)
            XCTAssertNotNil(card.accessibilityLabel())
        }

        func press(_ keyCode: UInt16) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
            )!
            grid.keyDown(with: event)
        }

        press(124) // Right
        XCTAssertEqual(grid.cards.firstIndex { $0.isSelectedState }, 0, "未选中时右方向键选中第一项")
        press(124)
        XCTAssertEqual(grid.cards.firstIndex { $0.isSelectedState }, 1)
        press(125) // Down
        let expectedAfterDown = min(4, 1 + max(1, grid.columnCount))
        XCTAssertEqual(grid.cards.firstIndex { $0.isSelectedState }, expectedAfterDown)
        press(115) // Home
        XCTAssertEqual(grid.cards.firstIndex { $0.isSelectedState }, 0)
        press(119) // End
        XCTAssertEqual(grid.cards.firstIndex { $0.isSelectedState }, 4)

        controller.confirmDelete = { true }
        press(51) // Delete
        waitUntil(3) { controller.testingEntryCount == 4 }
        XCTAssertEqual(
            grid.cards.filter { $0.isSelectedState }.count,
            1,
            "删除选中项后选中态应落到相邻项，不能全部丢失（Primer 焦点管理）"
        )
    }

    func testPinHUDUsesMaterialOverlayAndPassesMouseThrough() throws {
        let shared = AppSettings.shared
        let originalGlass = shared.glassEnabled
        defer { shared.glassEnabled = originalGlass }

        shared.glassEnabled = false
        let backing = PinImageBacking(
            image: makeImage(width: 240, height: 160),
            pointSize: CGSize(width: 240, height: 160),
            backingScale: 1
        )
        let view = PinContentView(backing: backing, originalText: nil)
        view.frame = CGRect(x: 0, y: 0, width: 240, height: 160)
        view.flash("已复制图片", duration: nil)
        view.layoutSubtreeIfNeeded()

        let expectedRect = PinContentView.hudOverlayRect(for: "已复制图片", in: view.bounds.size)
        let offHUD = try XCTUnwrap(view.subviews.first { !$0.isHidden && $0.frame.equalTo(expectedRect) })
        XCTAssertNil(offHUD.hitTest(.zero), "贴图 HUD 必须穿透鼠标以便拖动图片")

        shared.glassEnabled = true
        view.layoutSubtreeIfNeeded()
        let onHUD = try XCTUnwrap(view.subviews.first { !$0.isHidden && $0.frame.equalTo(expectedRect) })
        XCTAssertTrue(!onHUD.subviews.isEmpty || onHUD is NSVisualEffectView || onHUD.descendants(of: NSVisualEffectView.self).count > 0,
                      "开启玻璃后贴图 HUD 应挂载 NSVisualEffectView")
        XCTAssertFalse(onHUD.descendants(of: NSVisualEffectView.self).isEmpty)
        XCTAssertNil(onHUD.hitTest(NSPoint(x: 2, y: 2)), "材质模式下贴图 HUD 同样不能拦截拖动")

        view.dismissFlash(owner: 999)
        XCTAssertEqual(view.hudText, "已复制图片", "非 owner 撤除不应影响当前 HUD")
        XCTAssertFalse(onHUD.isHidden)
    }
}
