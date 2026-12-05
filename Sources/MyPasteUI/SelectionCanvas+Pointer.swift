import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Pointer

    func updatePointerFromSystem() {
        guard let window else { return }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let local = convert(windowPoint, from: nil)
        guard bounds.contains(local) else { return }
        cursorPoint = local
        refreshHoveredWindow(at: local)
        updateCursor(at: local)
        needsDisplay = true
    }

    func refreshHoveredWindow(at point: CGPoint) {
        guard mode == .edit, selection == nil, case .none = dragState else { return }
        let detected = windowDetector.window(at: point, on: captured.screen)
        if detected?.windowID != hoveredWindow?.windowID || detected?.localRect != hoveredWindow?.localRect {
            let old = hoveredWindow?.localRect
            hoveredWindow = detected
            // 高亮只落在旧 / 新窗口矩形内（含 2pt 描边与标题胶囊），标脏这两块即可，
            // 不必为每次换窗口整屏重绘
            invalidateRects([old, detected?.localRect].compactMap { $0.map { $0.insetBy(dx: -4, dy: -4) } })
        }
    }

    func pointerLocation() -> CGPoint? {
        if let cursorPoint { return cursorPoint }
        guard let window else { return nil }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(windowPoint, from: nil)
        return bounds.contains(local) ? local : nil
    }


    // MARK: - Color

    // 取色按需单像素采样，不再预热整屏 RGBA 缓冲，放大镜开关与取色路径都无需分配大块内存。
    func pixelColor(at localPoint: CGPoint) -> RGBAColor? {
        pixelSampler.prepare()
        let imagePoint = CGPoint(
            x: floor(min(max(localPoint.x, 0), bounds.width - 0.001) * captured.scale),
            y: floor(min(max(localPoint.y, 0), bounds.height - 0.001) * captured.scale)
        )
        return pixelSampler.color(at: imagePoint)
    }

    func copyColorUnderCursor() {
        guard let point = pointerLocation() ?? selection.map({ CGPoint(x: $0.midX, y: $0.midY) }) else { return }
        guard let color = pixelColor(at: point) else { return }
        session?.claimClipboardWrite()
        PasteboardWriter.writeText(color.hexString.uppercased(), to: colorPasteboard)
        showToast("已复制颜色 \(color.hexString.uppercased())")
    }

    func pickColor(at point: CGPoint) {
        guard !didPickColor, let color = pixelColor(at: point) else { return }
        didPickColor = true
        session?.claimClipboardWrite()
        PasteboardWriter.writeText(color.hexString.uppercased(), to: colorPasteboard)
        showToast("已复制颜色 \(color.hexString.uppercased())")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
            guard let self else { return }
            self.session?.canvas(self, didPickColor: color.hexString.uppercased())
        }
    }


    // MARK: - Cursor

    func updateCursor(at point: CGPoint?) {
        guard let point, bounds.contains(point) else { return }
        if mode == .colorPicker {
            NSCursor.crosshair.set()
            return
        }
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) {
            NSCursor.arrow.set()
            return
        }
        if let selection {
            // 只有移动工具下才有标注缩放手柄（绘制工具里画不出来也点不动）
            if tool == .move, let selected = selectedAnnotation, selected.supportsResize {
                let bounds = selected.contentBounds.offsetBy(dx: selection.minX, dy: selection.minY)
                if let handle = Geometry.handleHit(at: point, in: bounds, tolerance: 8) {
                    switch handle {
                    case .left, .right: NSCursor.resizeLeftRight.set()
                    case .top, .bottom: NSCursor.resizeUpDown.set()
                    default: NSCursor.crosshair.set()
                    }
                    return
                }
            }
            if case .movingAnnotation = dragState {
                NSCursor.closedHand.set()
                return
            }
            if case .resizingAnnotation = dragState {
                NSCursor.crosshair.set()
                return
            }
            // 与手柄绘制条件一致：小选区无手柄热区
            if selection.width > 18, selection.height > 18,
               let handle = Geometry.handleHit(at: point, in: selection, tolerance: 8) {
                switch handle {
                case .left, .right:
                    NSCursor.resizeLeftRight.set()
                case .top, .bottom:
                    NSCursor.resizeUpDown.set()
                default:
                    NSCursor.crosshair.set()
                }
                return
            }
            if case .moving = dragState {
                NSCursor.closedHand.set()
                return
            }
            if case .movingAnnotation = dragState {
                NSCursor.closedHand.set()
                return
            }
            if selection.contains(point) {
                switch tool {
                case .move: NSCursor.openHand.set()
                case .text: NSCursor.iBeam.set()
                default: NSCursor.crosshair.set()
                }
                return
            }
        }
        NSCursor.crosshair.set()
    }

}
