import AppKit

extension SelectionCanvasView {
    static func magnifierInfoRect(union: CGRect) -> CGRect {
        let height = UITheme.magnifierInfoHeight
        return CGRect(
            x: union.minX,
            y: union.minY + UITheme.magnifierLoupeHeight + UITheme.magnifierInfoGap,
            width: union.width,
            height: min(height, max(0, union.height - UITheme.magnifierLoupeHeight - UITheme.magnifierInfoGap))
        )
    }

    static func toastOverlayRect(text: String, canvasWidth: CGFloat) -> CGRect {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let pillSize = CGSize(width: textSize.width + 30, height: textSize.height + 17)
        return CGRect(
            x: (canvasWidth - pillSize.width) / 2,
            y: 54,
            width: pillSize.width,
            height: pillSize.height
        )
    }

    func refreshOverlayMaterialIfNeeded() {
        let useMaterial = Material.usesGlass
        if overlayPanelsMaterialMounted == useMaterial, sizeBadgePanel != nil {
            syncCanvasOverlays()
            return
        }
        mountOverlayPanels(useMaterial: useMaterial)
        needsDisplay = true
        syncCanvasOverlays()
    }

    private func mountOverlayPanels(useMaterial: Bool) {
        for panel in [sizeBadgePanel, magnifierInfoPanel, toastPanel].compactMap({ $0 }) {
            panel.removeFromSuperview()
        }
        let badge = Material.panel(
            content: sizeBadgeOverlayView,
            cornerRadius: UITheme.controlCornerRadius,
            usesMaterial: useMaterial,
            blendingMode: .withinWindow,
            drawsShadow: false,
            passesMouseThrough: true
        )
        let magnifierInfo = Material.panel(
            content: magnifierInfoOverlayView,
            cornerRadius: UITheme.magnifierInfoCornerRadius,
            usesMaterial: useMaterial,
            blendingMode: .withinWindow,
            drawsShadow: false,
            passesMouseThrough: true
        )
        let toast = Material.panel(
            content: toastOverlayView,
            cornerRadius: UITheme.toastCornerRadius,
            usesMaterial: useMaterial,
            blendingMode: .withinWindow,
            drawsShadow: false,
            passesMouseThrough: true
        )
        sizeBadgePanel = badge
        magnifierInfoPanel = magnifierInfo
        toastPanel = toast
        overlayPanelsMaterialMounted = useMaterial

        badge.isHidden = true
        magnifierInfo.isHidden = true
        toast.isHidden = true

        // 插到所有功能子视图之下，保持与旧 draw 中「先画角标、再画信息条、最后画 toast，工具栏在最上」一致的 z 序
        let nonOverlaySubviews = subviews.filter {
            $0 !== sizeBadgePanel && $0 !== magnifierInfoPanel && $0 !== toastPanel
        }
        if let anchor = nonOverlaySubviews.first {
            addSubview(badge, positioned: .above, relativeTo: anchor)
            addSubview(magnifierInfo, positioned: .above, relativeTo: badge)
            addSubview(toast, positioned: .above, relativeTo: magnifierInfo)
        } else {
            addSubview(badge)
            addSubview(magnifierInfo)
            addSubview(toast)
        }
    }

    func syncCanvasOverlays() {
        guard sizeBadgePanel != nil, magnifierInfoPanel != nil, toastPanel != nil else { return }
        syncSizeBadgeOverlay()
        syncMagnifierOverlay()
        syncToastOverlay()
    }

    private func syncSizeBadgeOverlay() {
        guard let panel = sizeBadgePanel else { return }
        guard mode != .colorPicker, tool != .text, let selection else {
            if !panel.isHidden { panel.isHidden = true }
            return
        }
        let layout = sizeBadgeLayout(for: selection)
        sizeBadgeOverlayView.layoutData = layout
        setOverlayFrame(panel, to: layout.pill)
        if panel.isHidden { panel.isHidden = false }
    }

    private func syncMagnifierOverlay() {
        guard let panel = magnifierInfoPanel else { return }
        guard let cursor = cursorPoint, shouldDrawMagnifier, let color = pixelColor(at: cursor) else {
            if !panel.isHidden { panel.isHidden = true }
            return
        }
        let union = Self.magnifierUnionRect(for: cursor, in: bounds.size)
        let infoRect = Self.magnifierInfoRect(union: union)
        let scale = captured.scale
        let targetX = Int(min(max(cursor.x * scale, 0), CGFloat(captured.image.width) - 1))
        let targetY = Int(min(max(cursor.y * scale, 0), CGFloat(captured.image.height) - 1))
        let colorText = RenderColorTextCache.displayText(for: color)
        magnifierInfoOverlayView.sample = MagnifierInfoOverlayView.Sample(
            color: color.nsColor,
            hexText: colorText.hexUpper,
            coordinateText: "\(targetX), \(targetY) px",
            rgbText: colorText.rgb
        )
        setOverlayFrame(panel, to: infoRect)
        if panel.isHidden { panel.isHidden = false }
    }

    private func syncToastOverlay() {
        guard let panel = toastPanel else { return }
        guard let toastText else {
            if !panel.isHidden {
                panel.layer?.removeAllAnimations()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                panel.layer?.opacity = 1
                CATransaction.commit()
                panel.isHidden = true
            }
            return
        }
        toastOverlayView.text = toastText
        setOverlayFrame(panel, to: Self.toastOverlayRect(text: toastText, canvasWidth: bounds.width))
        if panel.isHidden { panel.isHidden = false }
    }

    func playToastEntranceIfNeeded(previous: String?) {
        guard toastText != nil, toastText != previous, let panel = toastPanel, let layer = panel.layer else { return }
        layer.removeAnimation(forKey: "mypaste.fadeOut")
        layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        CATransaction.commit()
        UITheme.Motion.fadeIn(layer, duration: UITheme.Motion.control, distance: 0)
    }

    private func setOverlayFrame(_ view: NSView, to rect: CGRect) {
        if !view.frame.equalTo(rect) {
            view.frame = rect
        }
    }
}
