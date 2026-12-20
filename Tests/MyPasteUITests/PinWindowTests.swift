import AppKit
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

/// 贴图窗口回归：
/// - P8：尺寸相等的首帧直接用原图；需要缩放时首帧仍同步重采样。后续缩放重建才放后台
/// - A9：贴图出现走淡入动效，不透明度离散跳变走 NSAnimationContext 过渡
///
/// 这些用例不需要屏幕录制权限，也不做真实抓屏。
@MainActor
final class PinWindowTests: XCTestCase {
    private var controllers: [PinWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        PinImageBacking.testingDecodeDelay = 0
        PinImageBacking.testingBeforeApply = nil
    }

    override func tearDown() {
        for controller in controllers {
            controller.closePin()
        }
        controllers.removeAll()
        super.tearDown()
    }

    // MARK: - P8：首帧不再同步重采样

    /// 显示尺寸 ≠ 像素尺寸：首帧仍同步重采样，出现时不能是空图或灰块
    func testInitResamplesFirstFrameSynchronouslyWhenDisplaySizeDiffers() {
        let backing = PinImageBacking(
            image: Self.makeImage(width: 400, height: 300),
            pointSize: CGSize(width: 200, height: 150),
            backingScale: 1
        )
        XCTAssertNotNil(backing.currentDisplayImage, "需要重采样时首帧也必须同步产出显示位图")
        XCTAssertEqual(backing.currentDisplayImage?.width, 200)
        XCTAssertEqual(backing.currentDisplayImage?.height, 150)
        XCTAssertEqual(backing.displayPixelCount, 200 * 150)
    }

    /// 显示尺寸 == 像素尺寸：同步快路径保留，首帧立刻可用（不拖慢常见路径）
    func testInitKeepsSynchronousFirstFrameWhenSizesMatch() {
        let backing = PinImageBacking(
            image: Self.makeImage(width: 200, height: 100),
            pointSize: CGSize(width: 100, height: 50),
            backingScale: 2
        )
        XCTAssertNotNil(backing.currentDisplayImage, "显示尺寸与像素尺寸相同时应同步出首帧")
        XCTAssertEqual(backing.currentDisplayImage?.width, 200)
        XCTAssertEqual(backing.currentDisplayImage?.height, 100)
        XCTAssertEqual(backing.displayPixelCount, 200 * 100)
    }

    /// 首帧同步完成后，再改显示尺寸才放到后台，完成时回调一次
    func testDisplayReadyCallbackFiresAfterBackgroundResize() {
        let backing = PinImageBacking(
            image: Self.makeImage(width: 320, height: 240),
            pointSize: CGSize(width: 160, height: 120),
            backingScale: 1
        )
        XCTAssertEqual(backing.currentDisplayImage?.width, 160, "首帧应已同步就绪")
        var readyCount = 0
        backing.onDisplayReady = { readyCount += 1 }
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 60), backingScale: 1)
        XCTAssertEqual(readyCount, 0, "后续整图重采样还在后台，回调不能同步发生")
        XCTAssertEqual(backing.currentDisplayImage?.width, 160, "后台完成前仍是上一帧")

        waitUntil(5) { readyCount > 0 }
        XCTAssertEqual(readyCount, 1, "后台重采样完成后应回调一次")
        XCTAssertEqual(backing.currentDisplayImage?.width, 80)
        XCTAssertEqual(backing.currentDisplayImage?.height, 60)
    }

    /// 同尺寸去重：登记的 completion 必须在在途重采样落地后才交付，不能排队当下立即调用
    func testDedupedCompletionFiresOnlyAfterResizeResolves() {
        let backing = PinImageBacking(
            image: Self.makeImage(width: 320, height: 240),
            pointSize: CGSize(width: 160, height: 120),
            backingScale: 1
        )
        var firstDone = false
        var dedupDone = false
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 60), backingScale: 1) { firstDone = true }
        // 同尺寸再请求：去重，completion 登记而非立即调用
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 60), backingScale: 1) { dedupDone = true }
        XCTAssertFalse(firstDone, "在途重采样不应同步完成")
        XCTAssertFalse(dedupDone, "去重的 completion 不能排队当下立即交付")
        waitUntil(5) { firstDone && dedupDone }
        XCTAssertTrue(dedupDone, "在途落地后应交付去重登记的 completion")
        XCTAssertEqual(backing.currentDisplayImage?.width, 80)
    }

    /// 从文件恢复后再要一次同样的显示尺寸，应并进已经在途的那次解码。
    /// 窗口 show() 会再请求一次，不能把第一次结果作废后再解一遍。
    func testFileBackedSameSizeRebuildDoesNotStartAnotherDecode() throws {
        defer { PinImageBacking.testingDecodeDelay = 0 }
        let image = Self.makeImage(width: 240, height: 120)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-dedup-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        PinImageBacking.testingDecodeDelay = 0.2
        let backing = PinImageBacking(
            fileURL: url,
            pixelSize: CGSize(width: 240, height: 120),
            pointSize: CGSize(width: 240, height: 120),
            backingScale: 1
        )
        let generation = backing.displayRequestGeneration
        var finished = false
        backing.rebuildDisplay(pointSize: CGSize(width: 240, height: 120), backingScale: 1) {
            finished = true
        }
        XCTAssertEqual(
            backing.displayRequestGeneration,
            generation,
            "同尺寸的第二次重建应并进在途解码，不能再解一次"
        )
        waitUntil(5) { backing.currentDisplayImage != nil && finished }
        XCTAssertEqual(backing.currentDisplayImage?.width, 240)
        XCTAssertEqual(backing.currentDisplayImage?.height, 120)
        XCTAssertTrue(finished, "在途解码落地后应交付第二次登记的 completion")
    }

    /// 旧请求回到主线程、核对代次之前，如果已经有更新的同尺寸去重，
    /// 不能把更新请求的 completion 提前交付。交付时显示位图必须是新尺寸。
    func testStaleResizeDoesNotDeliverNewerDedupedCompletion() {
        defer { PinImageBacking.testingBeforeApply = nil }
        let backing = PinImageBacking(
            image: Self.makeImage(width: 320, height: 240),
            pointSize: CGSize(width: 160, height: 120),
            backingScale: 1
        )
        XCTAssertEqual(backing.currentDisplayImage?.width, 160)

        var widthWhenNewerDedupFired: Int?
        PinImageBacking.testingBeforeApply = {
            PinImageBacking.testingBeforeApply = nil
            backing.rebuildDisplay(pointSize: CGSize(width: 40, height: 30), backingScale: 1)
            backing.rebuildDisplay(pointSize: CGSize(width: 40, height: 30), backingScale: 1) {
                widthWhenNewerDedupFired = backing.currentDisplayImage?.width
            }
        }
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 60), backingScale: 1)
        waitUntil(5) { widthWhenNewerDedupFired != nil }
        XCTAssertEqual(
            widthWhenNewerDedupFired,
            40,
            "更新请求的 completion 交付时，显示位图应已是它要的尺寸"
        )
    }

    /// 隐藏作废在途请求时，也要交付去重登记的 completion，不能让调用方悬挂
    func testReleaseDisplayFlushesPendingDedupCompletions() {
        let backing = PinImageBacking(
            image: Self.makeImage(width: 320, height: 240),
            pointSize: CGSize(width: 160, height: 120),
            backingScale: 1
        )
        var dedupDone = false
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 60), backingScale: 1)
        backing.rebuildDisplay(pointSize: CGSize(width: 80, height: 60), backingScale: 1) { dedupDone = true }
        XCTAssertFalse(dedupDone)
        backing.releaseDisplay()
        XCTAssertTrue(dedupDone, "隐藏作废在途请求时也应交付登记的 completion")
        XCTAssertEqual(backing.displayPixelCount, 0)
    }

    /// 离屏渲染兜底：显示位图还没就绪时也要画出图像，不能是中性灰占位
    /// （快照走这条路，离屏输出必须与上屏终态一致）
    func testOffscreenRenderFallsBackToOriginalImage() throws {
        let controller = makeController()
        let view = controller.contentView
        // 首帧已经同步就绪。放掉显示位图、窗口又没上屏时，才走离屏同步兜底
        view.backing.releaseDisplay()
        XCTAssertNil(view.backing.currentDisplayImage)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        XCTAssertNil(controller.contentView.backing.currentDisplayImage, "离屏兜底不应把结果写回显示位图")

        let color = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        let red = color.redComponent, blue = color.blueComponent
        XCTAssertGreaterThan(
            blue,
            red + 0.3,
            "离屏兜底应画出原图（蓝色），不能是中性灰占位"
        )
    }

    // MARK: - A9：出现动效 + 透明度过渡

    /// 贴图出现：内容视图图层的模型 opacity 必须是终态 1，动画只负责过程表现
    func testShownPinContentLayerOpacityEndsAtOne() throws {
        let controller = makeController()
        controller.show()
        let layer = try XCTUnwrap(controller.contentView.layer)
        XCTAssertEqual(layer.opacity, 1, accuracy: 0.001, "淡入前必须先设好模型终态")
        XCTAssertNotNil(layer.animation(forKey: "mypaste.fadeIn"), "贴图出现应走淡入动效")

        let slide = layer.animation(forKey: "mypaste.slideIn") as? CABasicAnimation
        XCTAssertEqual(slide?.keyPath, "transform.translation.y", "贴图出现应轻微上移")
    }

    /// 右键菜单改不透明度：离散跳变走 NSAnimationContext，过渡结束后等于目标值
    func testSetOpacityAnimatesWindowAlphaToTarget() throws {
        let controller = makeController()
        controller.show()
        let window = try XCTUnwrap(controller.window)
        let item = NSMenuItem(title: "60%", action: nil, keyEquivalent: "")
        item.tag = 60
        controller.contentView.setOpacity(item)

        XCTAssertEqual(controller.persistedAlpha, 0.6, accuracy: 0.001, "持久化目标值应在动画开始时就等于目标透明度")
        waitUntil(2) { abs(window.alphaValue - 0.6) < 0.001 }
        XCTAssertEqual(window.alphaValue, 0.6, accuracy: 0.001, "过渡结束后的透明度应等于目标值")
    }

    /// 磁盘贴图在缩放解码在途时切回当前已显示尺寸，应交付被作废请求的去重 completion
    func testFileBackedRevertToDisplayedSizeFlushesCancelledDedupCompletion() throws {
        defer { PinImageBacking.testingDecodeDelay = 0 }
        let image = Self.makeImage(width: 240, height: 120)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mypaste-pin-revert-\(UUID().uuidString).png")
        try ImageExporter.write(image, to: url, jpegQuality: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let backing = PinImageBacking(
            fileURL: url,
            pixelSize: CGSize(width: 240, height: 120),
            pointSize: CGSize(width: 240, height: 120),
            backingScale: 1
        )
        waitUntil(5) { backing.currentDisplayImage != nil }

        PinImageBacking.testingDecodeDelay = 0.25
        var dedupDone = false
        backing.rebuildDisplay(pointSize: CGSize(width: 120, height: 60), backingScale: 1)
        backing.rebuildDisplay(pointSize: CGSize(width: 120, height: 60), backingScale: 1) {
            dedupDone = true
        }
        XCTAssertFalse(dedupDone)
        backing.rebuildDisplay(pointSize: CGSize(width: 240, height: 120), backingScale: 1)
        XCTAssertTrue(dedupDone, "切回已显示尺寸作废在途请求时，必须交付先前去重登记的 completion")
    }

    // MARK: - 回归：连续缩放不重建整图

    /// 连续缩放期间靠 WindowServer 拉伸已有位图，不能逐帧重建整图
    func testInteractiveResizeKeepsLayerContentsRedrawPolicyNever() throws {
        let controller = makeController()
        controller.show()
        controller.resizeInteractively(to: CGRect(x: 60, y: 60, width: 160, height: 80))
        XCTAssertTrue(controller.isInteractivelyResizing)
        XCTAssertEqual(
            controller.contentView.layerContentsRedrawPolicy,
            .never,
            "连续缩放期间必须保持 .never，否则会逐帧重建整图位图"
        )
    }

    // MARK: - 辅助

    private func makeController() -> PinWindowController {
        let controller = PinWindowController(
            image: Self.makeImage(width: 80, height: 40),
            frame: CGRect(x: 60, y: 60, width: 80, height: 40),
            originalText: nil
        )
        controllers.append(controller)
        return controller
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private static func makeImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }
}
