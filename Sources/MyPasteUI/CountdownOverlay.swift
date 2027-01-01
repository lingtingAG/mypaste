import AppKit
import Carbon.HIToolbox
import MyPasteCore

/// 截图与录屏共用的倒计时：不抢焦点，点击倒计时、按 Esc（倒计时期间临时注册全局热键，退出即释放）或取消任务都可取消。
enum CountdownOverlay {
    /// 录屏倒计时的取消提示：再按一次录屏快捷键也能取消，快捷键取当前设置而不是写死
    static func recordingCancelHint(shortcut: Shortcut) -> String {
        "Esc、点击或再按 \(shortcut.displayString) 取消"
    }

    @MainActor
    static func run(seconds: Int, screen: NSScreen? = nil, cancelHint: String? = nil) async -> Bool {
        guard seconds > 0 else { return true }
        let panel = makePanel(seconds: seconds, screen: screen, cancelHint: cancelHint)
        let view = (panel.contentView as? CountdownHostView)?.countdownView
        panel.orderFrontRegardless()
        var cancelled = false
        let escapeHotkey = CountdownEscapeHotkey { cancelled = true }
        view?.onCancel = { cancelled = true }
        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                cancelled = true
                return nil
            }
            return event
        }
        defer {
            escapeHotkey?.stop()
            if let localMonitor {
                NSEvent.removeMonitor(localMonitor)
            }
            panel.orderOut(nil)
            panel.close()
        }
        let endNanoseconds = DispatchTime.now().uptimeNanoseconds + UInt64(seconds) * 1_000_000_000
        var shownSeconds = -1
        // 50ms 粒度检查取消：Esc 或点击后不等下一秒边界，立即收起面板并返回 false
        while true {
            if cancelled || Task.isCancelled { return false }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < endNanoseconds else { return true }
            let remainingMs = (endNanoseconds - now) / 1_000_000
            let shown = Int((remainingMs + 999) / 1000)
            if shown != shownSeconds {
                update(panel, seconds: shown)
                shownSeconds = shown
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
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

    private static func makePanel(seconds: Int, screen: NSScreen?, cancelHint: String?) -> NSPanel {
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
        if let cancelHint { view.cancelHint = cancelHint }
        let host = CountdownHostView(countdownView: view, useMaterial: Material.usesGlass)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    private static func update(_ panel: NSPanel, seconds: Int) {
        (panel.contentView as? CountdownHostView)?.countdownView.seconds = seconds
    }
}

private final class CountdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 倒计时存活期间把裸 Esc 注册为 Carbon 全局热键：不需要辅助功能/输入监控权限，也不激活本应用抢焦点。
/// 独立 signature + 高位 id，并在回调里同时核对，避免与主菜单全局快捷键处理器串键。
final class CountdownEscapeHotkey {
    static let signature: OSType = 0x4D_50_45_53
    static let hotKeyID: UInt32 = 0x4D50_4553

    /// 只认领自己的热键 id。别人的事件必须交还（eventNotHandledErr），
    /// 否则 Carbon 会把同目标上的其余处理器（主热键中心）当成已处理而不再派发。
    static func owns(_ keyID: EventHotKeyID) -> Bool {
        keyID.signature == signature && keyID.id == hotKeyID
    }

    private let onEscape: () -> Void
    private var hotKeyRef: EventHotKeyRef? = nil
    private var handlerRef: EventHandlerRef? = nil

    init?(onEscape: @escaping () -> Void) {
        self.onEscape = onEscape
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var keyID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &keyID
                )
                guard CountdownEscapeHotkey.owns(keyID) else { return OSStatus(eventNotHandledErr) }
                Unmanaged<CountdownEscapeHotkey>.fromOpaque(userData).takeUnretainedValue().onEscape()
                return noErr
            },
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        guard handlerStatus == noErr else { return nil }

        var ref: EventHotKeyRef?
        // 独占注册：倒计时期间其它 App 的 Esc 热键不会一起触发；若别人已独占 Esc 则注册失败回退到本地监听/点击
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            EventHotKeyID(signature: Self.signature, id: Self.hotKeyID),
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &ref
        )
        guard registerStatus == noErr, let ref else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            self.handlerRef = nil
            return nil
        }
        hotKeyRef = ref
    }

    deinit { stop() }

    func stop() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}

/// 倒计时面板内容：数字每次变化给一个轻微的缩放 + 淡入反馈。
/// internal：回归测试要能直接驱动 `seconds` 检查动画。
private final class CountdownHostView: NSView {
    let countdownView: CountdownView
    private let effectView = NSVisualEffectView()

    init(countdownView: CountdownView, useMaterial: Bool) {
        self.countdownView = countdownView
        super.init(frame: .zero)
        effectView.material = .menu
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = UITheme.countdownCornerRadius
        effectView.layer?.masksToBounds = true
        effectView.translatesAutoresizingMaskIntoConstraints = false
        effectView.isHidden = !useMaterial
        countdownView.drawsPanelBackground = !useMaterial
        countdownView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(effectView)
        addSubview(countdownView)
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),

            countdownView.topAnchor.constraint(equalTo: topAnchor),
            countdownView.leadingAnchor.constraint(equalTo: leadingAnchor),
            countdownView.trailingAnchor.constraint(equalTo: trailingAnchor),
            countdownView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class CountdownView: NSView, MaterialPanelContent {
    var drawsPanelBackground = true {
        didSet { needsDisplay = true }
    }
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
    /// 取消提示：Esc 与点击始终成立；录屏倒计时额外写上「再按录屏快捷键」
    var cancelHint = "Esc 或点击取消"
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

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        if UITheme.Motion.reduceMotion {
            // 减少动态效果：只保留轻微明暗提示，不做缩放振荡
            fade.values = [0.65, 1.0]
            fade.keyTimes = [0.0, 1.0]
            fade.duration = UITheme.Motion.reducedCrossfade
            fade.timingFunctions = [UITheme.Motion.easeOut]
            layer.add(fade, forKey: "mypaste.countdown.opacity")
            return
        }

        // transform.scale 是仿射动画：这一层上不能再挂别的 transform 动画
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [1.0, 0.82, 1.0]
        scale.keyTimes = [0.0, 0.45, 1.0]
        scale.duration = UITheme.Motion.micro
        scale.timingFunctions = [UITheme.Motion.easeOut, UITheme.Motion.easeOut]
        layer.add(scale, forKey: "mypaste.countdown.scale")

        fade.values = [1.0, 0.35, 1.0]
        fade.keyTimes = [0.0, 0.45, 1.0]
        fade.duration = UITheme.Motion.micro
        fade.timingFunctions = [UITheme.Motion.easeOut, UITheme.Motion.easeOut]
        layer.add(fade, forKey: "mypaste.countdown.opacity")
    }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds.insetBy(dx: 8, dy: 8)
        if drawsPanelBackground {
            UITheme.countdownPanelFill.setFill()
            NSBezierPath(
                roundedRect: bounds,
                xRadius: UITheme.countdownCornerRadius,
                yRadius: UITheme.countdownCornerRadius
            ).fill()
        }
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
        let hint = cancelHint as NSString
        let hintAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(drawsPanelBackground ? 0.7 : UITheme.overlaySecondaryTextGlassAlpha),
        ]
        let hintSize = hint.size(withAttributes: hintAttributes)
        hint.draw(
            at: CGPoint(x: bounds.midX - hintSize.width / 2, y: bounds.maxY - hintSize.height - 16),
            withAttributes: hintAttributes
        )
    }
}
