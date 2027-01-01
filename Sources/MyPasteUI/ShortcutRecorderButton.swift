import AppKit
import Carbon.HIToolbox
import MyPasteCore

/// 快捷键录制框：与设置窗口的次按钮同一套底色 / 描边 / 高度。
/// 系统圆角按钮是冷灰渐变 + 录制时变成系统蓝，放在暖色卡片里像另一个应用的控件。
public final class ShortcutRecorderButton: NSButton {
    public var shortcut: Shortcut {
        didSet { updateTitle() }
    }
    public var onRecord: ((Shortcut) -> Void)?

    private var isRecording = false
    private var isHovering = false {
        didSet { updateAppearance(animated: true) }
    }
    private var trackingAreaRef: NSTrackingArea?
    private let focusRingLayer = CAShapeLayer()
    private var hasKeyboardFocus = false
    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private static weak var activeRecorder: ShortcutRecorderButton?
    /// 录制开始/结束时通知（true=开始）。宿主应暂停/恢复全局热键，
    /// 否则已注册组合会在 Carbon 层被吞掉并直接触发截图，录制不到也来不及取消。
    public static var onRecordingStateChange: ((Bool) -> Void)?

    private let settingsTheme: InterfaceTheme

    public init(shortcut: Shortcut, settingsTheme: InterfaceTheme = .viewfinder) {
        self.shortcut = shortcut
        self.settingsTheme = settingsTheme
        super.init(frame: NSRect(x: 0, y: 0, width: 176, height: PrefsTheme.controlHeight))
        isBordered = false
        bezelStyle = .regularSquare
        controlSize = .regular
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = PrefsTheme.tokens(for: settingsTheme).controlCornerRadius
        focusRingLayer.fillColor = nil
        focusRingLayer.lineWidth = 2
        focusRingLayer.isHidden = true
        layer?.addSublayer(focusRingLayer)
        alignment = .center
        target = self
        action = #selector(toggleRecording)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 176).isActive = true
        heightAnchor.constraint(equalToConstant: PrefsTheme.controlHeight).isActive = true
        setAccessibilityLabel("录制快捷键")
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        cleanupMonitor()
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        if window == nil { hasKeyboardFocus = false }
        updateFocusRing()
        guard let window else {
            endRecording()
            return
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.endRecording()
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { hasKeyboardFocus = true }
        updateFocusRing()
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { hasKeyboardFocus = false }
        updateFocusRing()
        return accepted
    }

    public override func layout() {
        super.layout()
        updateFocusRing()
    }

    private func updateFocusRing() {
        guard let layer else { return }
        let focused = hasKeyboardFocus && window != nil
        focusRingLayer.isHidden = !focused
        focusRingLayer.frame = bounds
        let radius = max(0, layer.cornerRadius - 1)
        focusRingLayer.path = CGPath(
            roundedRect: bounds.insetBy(dx: 1, dy: 1),
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        effectiveAppearance.performAsCurrentDrawingAppearance {
            focusRingLayer.strokeColor = PrefsTheme.tokens(for: settingsTheme).accent.cgColor
        }
    }

    public override func mouseEntered(with event: NSEvent) { isHovering = true }
    public override func mouseExited(with event: NSEvent) { isHovering = false }

    @objc private func toggleRecording() {
        if isRecording {
            endRecording()
        } else {
            beginRecording()
        }
    }

    private func beginRecording() {
        Self.activeRecorder?.endRecording()
        Self.activeRecorder = self
        isRecording = true
        Self.onRecordingStateChange?(true)
        title = "请按下快捷键…"
        updateAppearance(animated: true)
        window?.makeKey()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleRecordingEvent(event)
        }
    }

    private func handleRecordingEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecording else { return event }
        if event.keyCode == UInt16(kVK_Escape) {
            endRecording()
            return nil
        }
        guard let shortcut = Shortcut.from(event: event) else {
            NSSound.beep()
            return nil
        }
        guard Self.isAllowedGlobally(shortcut) else {
            NSSound.beep()
            return nil
        }
        endRecording()
        self.shortcut = shortcut
        onRecord?(shortcut)
        return nil
    }

    private func endRecording() {
        guard isRecording || eventMonitor != nil else {
            return
        }
        isRecording = false
        cleanupMonitor()
        if Self.activeRecorder === self {
            Self.activeRecorder = nil
        }
        Self.onRecordingStateChange?(false)
        updateTitle()
        updateAppearance(animated: true)
    }

    private func cleanupMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func updateTitle() {
        guard !isRecording else { return }
        title = shortcut.displayString
        updateAppearance(animated: false)
    }

    /// 录制态用强调色实心 + 白字，其余时候与次按钮一致（悬停加深）
    private func updateAppearance(animated: Bool) {
        let fill: NSColor
        let textColor: NSColor
        if isRecording {
            fill = PrefsTheme.recordingFill
            textColor = .white
        } else {
            fill = isHovering ? PrefsTheme.secondaryHoverFill : PrefsTheme.secondaryFill
            textColor = PrefsTheme.primaryText
        }
        let borderWidth: CGFloat = isRecording ? 0 : 1
        if layer?.borderWidth != borderWidth {
            // borderWidth 不可 GPU 合成，也不能放进带动画时长的事务里
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.borderWidth = borderWidth
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? UITheme.Motion.micro : 0)
        CATransaction.setAnimationTimingFunction(UITheme.Motion.easeOut)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = PrefsTheme.controlBorder.cgColor
        }
        CATransaction.commit()
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: textColor,
            ]
        )
    }

    private static func isAllowedGlobally(_ shortcut: Shortcut) -> Bool {
        if shortcut.hasCommand || shortcut.hasOption || shortcut.hasControl {
            return true
        }
        let functionKeyCodes: Set<UInt32> = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4), UInt32(kVK_F5),
            UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8), UInt32(kVK_F9), UInt32(kVK_F10),
            UInt32(kVK_F11), UInt32(kVK_F12), UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15),
            UInt32(kVK_F16), UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20),
        ]
        return functionKeyCodes.contains(shortcut.keyCode)
    }
}
