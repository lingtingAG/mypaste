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
        let previous = cursorPoint
        cursorPoint = local
        refreshHoveredWindow(at: local)
        updateCursor(at: local)
        // 只标脏光标变化区域，不再整屏重绘：
        // 十字线横贯全屏、放大镜跟着光标走，脏区由两者精确覆盖
        invalidateCursor(from: previous, to: local)
    }

    func refreshHoveredWindow(at point: CGPoint) {
        guard mode == .edit, selection == nil, case .none = dragState else { return }
        let detected = windowDetector.window(at: point, on: captured.screen)
        if detected?.windowID != hoveredWindow?.windowID || detected?.localRect != hoveredWindow?.localRect {
            let old = hoveredWindow.map { conservativeWindowHighlightRect($0) }
            hoveredWindow = detected
            let new = detected.map { conservativeWindowHighlightRect($0) }
            // 高亮（含 2pt 描边与可能伸出窄窗的标题胶囊）与绘制共用同一套几何
            invalidateRects([old, new].compactMap { $0 }.filter { !$0.isNull })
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
        // 无条件 set：工具栏按钮 / 文字输入框自带 cursor rect，会在画布背后改系统光标；
        // 若按"上次设置值"跳过，指针从按钮回到画布且解析光标不变时会留下过期光标。
        // NSCursor.set 本身很便宜，这里的成本远低于一次整屏重绘。
        resolvedCursor(at: point).set()
    }

    /// 当前状态下应该显示的光标（纯计算，不动系统光标）
    private func resolvedCursor(at point: CGPoint) -> NSCursor {
        if mode == .colorPicker {
            return .crosshair
        }
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) {
            return .arrow
        }
        if let selection {
            // 只有移动工具下才有标注缩放手柄（绘制工具里画不出来也点不动）
            if tool == .move, let selected = selectedAnnotation, selected.supportsResize {
                let bounds = selected.contentBounds.offsetBy(dx: selection.minX, dy: selection.minY)
                if let handle = Geometry.handleHit(at: point, in: bounds, tolerance: 8) {
                    switch handle {
                    case .left, .right: return .resizeLeftRight
                    case .top, .bottom: return .resizeUpDown
                    default: return .crosshair
                    }
                }
            }
            if case .movingAnnotation = dragState {
                return .closedHand
            }
            if case .resizingAnnotation = dragState {
                return .crosshair
            }
            // 与手柄绘制条件一致：小选区无手柄热区
            if selection.width > 18, selection.height > 18,
               let handle = Geometry.handleHit(at: point, in: selection, tolerance: 8) {
                switch handle {
                case .left, .right:
                    return .resizeLeftRight
                case .top, .bottom:
                    return .resizeUpDown
                default:
                    return .crosshair
                }
            }
            if case .moving = dragState {
                return .closedHand
            }
            if selection.contains(point) {
                switch tool {
                case .move: return .openHand
                case .text: return .iBeam
                default: return .crosshair
                }
            }
        }
        return .crosshair
    }

}
