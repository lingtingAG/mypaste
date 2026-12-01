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
        return !cancelled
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

private final class CountdownView: NSView {
    var seconds: Int = 0 {
        didSet { needsDisplay = true }
    }
    var onCancel: (() -> Void)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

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
