import AppKit
import MyPasteCore
import XCTest
@testable import MyPasteUI

/// 动效回归：时长与缓动统一走 `UITheme.Motion`，动画只挂在图层上，模型值必须是终态。
///
/// 这些用例不需要屏幕录制权限，也不做真实抓屏。
@MainActor
final class MotionTests: XCTestCase {
    private static let suite = "com.mypaste.tests.motion"

    // MARK: - Motion token 与 fadeIn 的模型终态

    func testMotionTokensMatchSpec() {
        XCTAssertEqual(UITheme.Motion.micro, 0.16)
        XCTAssertEqual(UITheme.Motion.control, 0.15)
        XCTAssertEqual(UITheme.Motion.controlDismiss, 0.12)
        XCTAssertEqual(UITheme.Motion.panel, 0.18)
        XCTAssertEqual(UITheme.Motion.page, 0.24)
        XCTAssertEqual(UITheme.Motion.stagger, 0.035)
    }

    /// 契约：调用方先把模型值设成终态，`fadeIn` 只负责过程表现。
    /// 如果 fadeIn 把模型 opacity 留在 0，元素在动画结束后就看不见了。
    func testFadeInKeepsModelOpacityAtFinalValue() {
        let layer = CALayer()
        layer.opacity = 1
        UITheme.Motion.fadeIn(layer, duration: 0.05, distance: 6)
        XCTAssertEqual(layer.opacity, 1, "fadeIn 不能把模型 opacity 留在 0")

        let fade = layer.animation(forKey: "mypaste.fadeIn") as? CABasicAnimation
        XCTAssertEqual(fade?.keyPath, "opacity")
        XCTAssertEqual(fade?.fromValue as? Double, 0, "动画过程应当从全透明开始")
        XCTAssertEqual(fade?.toValue as? Double, 1)

        let slide = layer.animation(forKey: "mypaste.slideIn") as? CABasicAnimation
        XCTAssertEqual(slide?.keyPath, "transform.translation.y")
        XCTAssertEqual(slide?.fromValue as? Double, -6)
        XCTAssertEqual(slide?.toValue as? Double, 0)
    }

    /// `fadeOut` 的 completion 必须在动画真正结束之后才调用（不能同步调用）
    func testFadeOutCallsCompletionAfterDuration() {
        let layer = CALayer()
        layer.opacity = 1
        let finished = expectation(description: "fadeOut 结束")
        var calledSynchronously = true
        UITheme.Motion.fadeOut(layer, duration: 0.05) {
            calledSynchronously = false
            finished.fulfill()
        }
        XCTAssertTrue(calledSynchronously, "completion 不能同步调用")
        wait(for: [finished], timeout: 2.0)
    }

    /// 截图覆盖层淡的是窗口透明度。内容图层从透明淡入会透出窗口的黑色背景。
    func testOverlayAppearanceFadesWindowAlphaNotContentLayer() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.backgroundColor = .black
        window.animationBehavior = .none
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        view.wantsLayer = true
        window.contentView = view
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.close()
        }

        CaptureSession.playOverlayAppearanceAnimation(window)
        XCTAssertNil(view.layer?.animation(forKey: "mypaste.fadeIn"), "不能淡内容图层")
        XCTAssertEqual(view.layer?.opacity ?? 1, 1, accuracy: 0.001)

        let appeared = expectation(description: "覆盖层透明度回到 1")
        DispatchQueue.main.asyncAfter(deadline: .now() + UITheme.Motion.control + 0.25) {
            appeared.fulfill()
        }
        wait(for: [appeared], timeout: 2)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.001, "入场结束后窗口必须是不透明的")
    }

    // MARK: - AppNotice

    /// 提示条出现后：模型 opacity 是终态 1；淡出走完后模型值落到 0，面板才关掉
    func testAppNoticeFadesInToOpaqueAndFadesOutToZero() throws {
        AppNotice.show(title: "动效回归提示", detail: "淡入淡出", duration: 0.2, dedupe: false)
        let panel = try XCTUnwrap(AppNotice.panel)
        XCTAssertEqual(
            panel.contentView?.layer?.opacity,
            1,
            "提示条出现后模型 opacity 必须是终态 1"
        )

        // 等淡出走完：模型值落到 0
        let dismissed = expectation(description: "提示条淡出结束")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dismissed.fulfill() }
        wait(for: [dismissed], timeout: 3.0)
        XCTAssertEqual(
            panel.contentView?.layer?.opacity,
            0,
            "淡出结束后模型 opacity 应落到 0，重新显示时不会残留半透明"
        )
    }

    // MARK: - 倒计时数字

    /// 数字变化要有缩放 + 淡入反馈，且模型 opacity 保持终态 1
    func testCountdownSecondsChangeAnimatesScale() throws {
        let view = CountdownView(frame: NSRect(x: 0, y: 0, width: 180, height: 188))
        view.seconds = 3
        XCTAssertNil(
            view.layer?.animation(forKey: "mypaste.countdown.scale"),
            "首次填入初始数字不该播动画"
        )

        view.seconds = 2
        let scale = view.layer?.animation(forKey: "mypaste.countdown.scale") as? CAKeyframeAnimation
        XCTAssertNotNil(scale, "数字变化后应存在缩放关键帧动画")
        XCTAssertEqual(scale?.keyPath, "transform.scale")
        XCTAssertEqual(scale?.values?.count, 3)
        XCTAssertEqual(scale?.keyTimes?.count, 3, "keyTimes 与 values 数量必须一致")
        XCTAssertEqual(scale?.duration, UITheme.Motion.micro)

        let fade = view.layer?.animation(forKey: "mypaste.countdown.opacity") as? CAKeyframeAnimation
        XCTAssertNotNil(fade, "数字变化后应同时有透明度反馈")
        XCTAssertEqual(fade?.values?.count, 3)
        XCTAssertEqual(view.layer?.opacity, 1, "模型 opacity 必须是终态 1")
    }

    // MARK: - 设置窗口分页

    /// 首次入场逐项错峰；之后的页内切换只做整页淡入，不再逐项错峰
    func testSecondPageSwitchDoesNotStaggerItems() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: Self.suite))
        defaults.removePersistentDomain(forName: Self.suite)
        defer { defaults.removePersistentDomain(forName: Self.suite) }
        let settings = AppSettings(defaults: defaults)
        settings.captureShortcut = .capture
        settings.pinShortcut = .pin
        settings.fullScreenShortcut = .fullScreen
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })

        // 首次：整页错峰入场
        controller.selectPage(.hotkeys, animated: true)
        let firstCards = Self.cards(in: try XCTUnwrap(Self.visibleScrollView(in: controller.window?.contentView)))
        XCTAssertTrue(
            firstCards.contains(where: Self.hasTranslationAnimation),
            "首次入场应逐项错峰上移"
        )

        // 第二次：只做整页淡入
        controller.selectPage(.capture, animated: true)
        let secondScrollView = try XCTUnwrap(Self.visibleScrollView(in: controller.window?.contentView))
        let secondCards = Self.cards(in: secondScrollView)
        XCTAssertFalse(secondCards.isEmpty, "分页里应有卡片")
        for card in secondCards {
            XCTAssertFalse(
                Self.hasTranslationAnimation(card),
                "页内切换不应再逐项错峰"
            )
        }
        // 整页淡入确实落在页面容器上（不是被静默跳过）
        let container = Self.pageContainerLayer(in: secondScrollView)
        XCTAssertNotNil(container)
        XCTAssertTrue(
            Self.hasOpacityAnimation(container),
            "页内切换应当有一次整页淡入"
        )
        XCTAssertEqual(container?.opacity, 1, "页面容器的模型 opacity 必须是终态 1")
    }

    // MARK: - 减少动态效果与键盘焦点（HIG Motion / Primer Motion & Focus）

    override func tearDown() {
        UITheme.Motion.reduceMotionOverrideForTesting = nil
        super.tearDown()
    }

    func testFadeInReducedMotionSkipsSlideAndKeepsFinalOpacity() {
        UITheme.Motion.reduceMotionOverrideForTesting = true
        let layer = CALayer()
        layer.opacity = 1
        UITheme.Motion.fadeIn(layer, duration: 0.2, distance: 12)
        XCTAssertNil(layer.animation(forKey: "mypaste.slideIn"), "减少动态效果下不得播放位移")
        let fade = layer.animation(forKey: "mypaste.fadeIn") as? CABasicAnimation
        XCTAssertNotNil(fade)
        XCTAssertEqual(fade?.duration ?? -1, UITheme.Motion.reducedCrossfade, accuracy: 0.001)
        XCTAssertEqual(layer.opacity, 1)
    }

    func testFadeOutReducedMotionStillCompletesAsynchronously() {
        UITheme.Motion.reduceMotionOverrideForTesting = true
        let layer = CALayer()
        layer.opacity = 1
        let done = expectation(description: "reduce motion fadeOut 结束")
        var sync = true
        UITheme.Motion.fadeOut(layer, duration: 0.2) {
            sync = false
            done.fulfill()
        }
        XCTAssertTrue(sync)
        let fade = layer.animation(forKey: "mypaste.fadeOut") as? CABasicAnimation
        XCTAssertEqual(fade?.duration ?? -1, UITheme.Motion.reducedCrossfade, accuracy: 0.001)
        wait(for: [done], timeout: 1)
    }

    func testCountdownReduceMotionUsesOpacityOnlyWithoutScale() {
        UITheme.Motion.reduceMotionOverrideForTesting = true
        let view = CountdownView(frame: NSRect(x: 0, y: 0, width: 180, height: 188))
        view.seconds = 3
        view.seconds = 2
        XCTAssertNil(view.layer?.animation(forKey: "mypaste.countdown.scale"), "减少动态效果下倒计时不做缩放")
        XCTAssertNotNil(view.layer?.animation(forKey: "mypaste.countdown.opacity"))
        XCTAssertEqual(view.layer?.opacity ?? 0, 1, accuracy: 0.001)
    }

    func testThemeCardsKeyboardAndVoiceOverPressSelectTheme() throws {
        let suite = "com.mypaste.tests.motion.focus.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let controller = PreferencesWindowController(settings: settings, onHotkeysChanged: { [] })
        defer { controller.window?.close() }
        _ = controller.makeSnapshotContentView(pageIndex: PreferencesPage.system.rawValue)
        let window = try XCTUnwrap(controller.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let root = try XCTUnwrap(window.contentView)

        func findView(_ label: String, in view: NSView) -> NSView? {
            if view.accessibilityLabel() == label { return view }
            for sub in view.subviews {
                if let hit = findView(label, in: sub) { return hit }
            }
            return nil
        }

        let toolbarCard = try XCTUnwrap(findView("截图工具栏样式 方案 C · 叠层卡片", in: root))
        XCTAssertEqual(toolbarCard.accessibilityRole(), .button)
        XCTAssertTrue(toolbarCard.acceptsFirstResponder)
        XCTAssertTrue(window.makeFirstResponder(toolbarCard))
        XCTAssertTrue(window.firstResponder === toolbarCard)
        XCTAssertTrue(toolbarCard.accessibilityPerformPress(), "VoiceOver 按下动作必须触发卡片选择")
        XCTAssertEqual(settings.toolbarTheme, .stack)

        let recorder = ShortcutRecorderButton(shortcut: .capture, settingsTheme: .crosshair)
        root.addSubview(recorder)
        XCTAssertTrue(recorder.acceptsFirstResponder)
        XCTAssertTrue(window.makeFirstResponder(recorder))
        XCTAssertTrue(window.firstResponder === recorder)
        let ring = recorder.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first
        XCTAssertNotNil(ring, "录制框应带图层焦点环，而不改 NSButton 默认绘制")
        XCTAssertEqual(ring?.isHidden, false, "获得键盘焦点后焦点环必须可见")
        window.makeFirstResponder(nil)
        XCTAssertEqual(ring?.isHidden, true, "失去焦点后焦点环必须隐藏")
    }

    // MARK: - 辅助

    /// 页面容器图层：滚动视图自身优先，没有图层时用文档视图
    private static func pageContainerLayer(in scrollView: NSScrollView) -> CALayer? {
        scrollView.layer ?? scrollView.documentView?.layer
    }

    private static func hasOpacityAnimation(_ layer: CALayer?) -> Bool {
        guard let layer else { return false }
        for key in layer.animationKeys() ?? [] {
            let animation = layer.animation(forKey: key) as? CAPropertyAnimation
            if animation?.keyPath == "opacity" { return true }
        }
        return false
    }

    /// 与 `playPageAnimation` 一致的层级：文档视图的直接子视图
    private static func cards(in scrollView: NSScrollView) -> [NSView] {
        guard let document = scrollView.documentView else { return [] }
        return document.subviews.flatMap { $0.subviews }
    }

    private static func hasTranslationAnimation(_ view: NSView) -> Bool {
        guard let layer = view.layer else { return false }
        for key in layer.animationKeys() ?? [] {
            let animation = layer.animation(forKey: key) as? CAPropertyAnimation
            if animation?.keyPath == "transform.translation.y" { return true }
        }
        return false
    }

    private static func visibleScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scrollView = view as? NSScrollView, !scrollView.isHidden { return scrollView }
        for subview in view.subviews {
            if let found = visibleScrollView(in: subview) { return found }
        }
        return nil
    }
}
