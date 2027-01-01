import AppKit

/// 截图前的倒计时：默认不抢焦点，点击倒计时或按 Esc（本应用处于活动状态时的本地监听）可取消。
enum CountdownOverlay {
    @MainActor
    static func run(seconds: Int, screen: NSScreen? = nil) async -> Bool {
        guard seconds > 0 else { return true }
        let panel = makePanel(seconds: seconds, screen: screen)
        let view = panel.contentView as? CountdownView
        panel.orderFrontRegardless()
        var remaining = seconds
        var cancelled = false
        view?.onCancel = { cancelled = true }
        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                cancelled = true
                return nil
            }
            return event
        }
        defer {
            if let localMonitor {
                NSEvent.removeMonitor(localMonitor)
            }
            panel.orderOut(nil)
            panel.close()
        }
        while remaining > 0 {
            if cancelled { return false }
            update(panel, seconds: remaining)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            remaining -= 1
        }
        // 任务被取消时上面的 sleep 会立刻返回，循环会把剩下的秒数空跑完；
        // 不把取消算进返回值，最后一步的取消就会被报告成「继续」
        return !cancelled && !Task.isCancelled
    }

    static func panelFrame(size: CGSize, in screenFrame: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    static func preferredScreen(from screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? screens.first
    }

    private static func makePanel(seconds: Int, screen: NSScreen?) -> NSPanel {
        let size = CGSize(width: 180, height: 188)
        let visible = (screen ?? preferredScreen())?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        let panel = CountdownPanel(
            contentRect: panelFrame(size: size, in: visible),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        let view = CountdownView(frame: CGRect(origin: .zero, size: size))
        view.seconds = seconds
        view.autoresizingMask = [.width, .height]
        panel.contentView = view
        return panel
    }

    private static func update(_ panel: NSPanel, seconds: Int) {
        (panel.contentView as? CountdownView)?.seconds = seconds
    }
}

private final class CountdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 倒计时面板内容：数字每次变化给一个轻微的缩放 + 淡入反馈。
/// internal：回归测试要能直接驱动 `seconds` 检查动画。
final class CountdownView: NSView {
    var seconds: Int = 0 {
        didSet {
            needsDisplay = true
            // 首次赋值只是把初始数字填上去，不播动画
            let isFirstChange = !hasAnimatedOnce
            hasAnimatedOnce = true
            guard !isFirstChange, oldValue != seconds else { return }
            playTickAnimation()
        }
    }
    var onCancel: (() -> Void)?
    /// 首次变化不播动画：面板刚创建时的初始数字不算「跳了一次」
    private var hasAnimatedOnce = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    /// 图层化：缩放与淡入动画都挂在 layer 上
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    /// 数字跳变：先缩到 0.82 再回到 1，同时透明度压到 0.35 再回来。
    /// 模型值始终是终态（不透明、原始缩放），动画只负责过程表现。
    private func playTickAnimation() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()

        // transform.scale 是仿射动画：这一层上不能再挂别的 transform 动画
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [1.0, 0.82, 1.0]
        scale.keyTimes = [0.0, 0.45, 1.0]
        scale.duration = UITheme.Motion.micro
        scale.timingFunctions = [UITheme.Motion.easeOut, UITheme.Motion.easeOut]
        layer.add(scale, forKey: "mypaste.countdown.scale")

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1.0, 0.35, 1.0]
        fade.keyTimes = [0.0, 0.45, 1.0]
        fade.duration = UITheme.Motion.micro
        fade.timingFunctions = [UITheme.Motion.easeOut, UITheme.Motion.easeOut]
        layer.add(fade, forKey: "mypaste.countdown.opacity")
    }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds.insetBy(dx: 8, dy: 8)
        NSColor(calibratedWhite: 0.08, alpha: 0.82).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 24, yRadius: 24).fill()
        let text = "\(seconds)" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: 72, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 - 10),
            withAttributes: attributes
        )
        let hint = "Esc 或点击取消" as NSString
        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.7),
        ]
        let hintSize = hint.size(withAttributes: hintAttributes)
        hint.draw(
            at: CGPoint(x: bounds.midX - hintSize.width / 2, y: bounds.maxY - hintSize.height - 16),
            withAttributes: hintAttributes
        )
    }
}
