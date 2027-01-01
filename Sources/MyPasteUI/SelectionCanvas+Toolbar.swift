import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Toolbar

    func showToolbar() {
        if toolbar == nil {
            let bar = EditorToolbarView()
            bar.delegate = self
            toolbar = bar
        }
        toolbar?.onThemeDidRebuild = { [weak self] in self?.layoutToolbar() }
        refreshToolbarMaterialIfNeeded()
        // 先取消隐藏再布局：layoutToolbar 会跳过隐藏中的工具栏，顺序反了会沿用旧选区的 frame
        toolbarContainer?.isHidden = false
        toolbar?.isHidden = false
        layoutToolbar()
        updateToolbarState()
        playToolbarAppearanceAnimation()
    }

    func refreshToolbarMaterialIfNeeded() {
        guard toolbar != nil else { return }
        let useMaterial = Material.usesGlass
        let theme = AppSettings.shared.toolbarTheme
        if toolbarContainer != nil,
           toolbarMaterialMounted == useMaterial,
           toolbarThemeMounted == theme {
            return
        }
        mountToolbarMaterial(useMaterial: useMaterial)
        layoutToolbar()
    }

    private func mountToolbarMaterial(useMaterial: Bool) {
        guard let bar = toolbar else { return }
        let wasHidden = toolbarContainer?.isHidden ?? bar.isHidden
        toolbarContainer?.removeFromSuperview()
        let radius = UITheme.tokens(for: AppSettings.shared.toolbarTheme).panelCornerRadius
        let container = Material.panel(content: bar, cornerRadius: radius, usesMaterial: useMaterial)
        container.isHidden = wasHidden
        addSubview(container)
        toolbarContainer = container
        toolbarMaterialMounted = useMaterial
        toolbarThemeMounted = AppSettings.shared.toolbarTheme
    }

    /// 工具栏出现动效：淡入 + 轻微上浮。
    ///
    /// 模型终态必须是 opacity 1（`fadeIn` 只负责过程表现），
    /// 否则动画结束后工具栏会停在透明状态。
    func playToolbarAppearanceAnimation() {
        let host = toolbarContainer ?? toolbar
        guard let host, let layer = host.layer else { return }
        // 清掉可能残留的淡出：fadeOut 用 fillMode = .forwards 收尾，
        // 不移除就会把图层一直钉在透明态，工具栏再也看不见
        layer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        CATransaction.commit()
        UITheme.Motion.fadeIn(layer, duration: UITheme.Motion.control, distance: 6)
    }

    /// 工具栏隐藏动效：淡出后真正隐藏。
    ///
    /// 用延迟隐藏而不是直接 `isHidden = true`：直接切会让工具栏「啪」地消失。
    /// 淡出期间工具栏仍可交互（0.12s 极短），不影响操作节奏。
    func hideToolbar(animated: Bool = true) {
        let host = toolbarContainer ?? toolbar
        guard let host, let layer = host.layer else {
            toolbarContainer?.isHidden = true
            toolbar?.isHidden = true
            return
        }
        guard animated else {
            layer.removeAllAnimations()
            layer.opacity = 1
            host.isHidden = true
            return
        }
        layer.removeAnimation(forKey: "mypaste.fadeIn")
        layer.removeAnimation(forKey: "mypaste.slideIn")
        UITheme.Motion.fadeOut(layer, duration: UITheme.Motion.controlDismiss) { [weak self, weak host, weak layer] in
            guard let self, let host, let layer, host === self.toolbarContainer else { return }
            // 淡出途中又显示了：残留动画已被清掉，此时不能再把工具栏关掉
            guard layer.animationKeys()?.contains("mypaste.fadeOut") == true else { return }
            host.isHidden = true
            layer.removeAnimation(forKey: "mypaste.fadeOut")
            // 复位模型值：下次显示时从 1 起步，避免二次淡入仍停在透明
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 1
            CATransaction.commit()
        }
    }

    func layoutToolbar() {
        let host = toolbarContainer ?? toolbar
        guard let host, !host.isHidden, let toolbar, let selection else { return }
        let size = toolbar.intrinsicContentSize
        let margin: CGFloat = 8
        let gap: CGFloat = 12
        var x = min(max(margin, selection.maxX - size.width), bounds.width - size.width - margin)
        var y = selection.maxY + gap
        if y + size.height > bounds.height - margin {
            y = selection.minY - size.height - gap
        }
        if y < margin {
            y = min(bounds.height - size.height - margin, max(margin, selection.maxY - size.height - gap))
        }
        if bounds.width < size.width + margin * 2 {
            x = max(0, (bounds.width - size.width) / 2)
        }
        host.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        if host !== toolbar {
            host.layoutSubtreeIfNeeded()
        }
    }

    func updateToolbarState() {
        toolbar?.update(
            tool: tool,
            color: currentColor,
            lineWidth: currentLineWidth,
            fontSize: displayedTextFontSize,
            showsTextOptions: textEditingBox != nil || selectedTextAnnotation != nil,
            isTextEditing: textEditingBox != nil,
            canUndo: !undoStack.isEmpty,
            canRedo: !redoStack.isEmpty,
            highlightsTextTool: !AppSettings.shared.hasUsedTextAnnotation && tool != .text,
            showsMosaicOptions: isMosaicStyleContext,
            mosaicMode: displayedMosaicMode,
            mosaicLineWidth: displayedMosaicLineWidth
        )
        // 工具切换可能改变工具栏内容高度 / 宽度（例如马赛克的专属样式行），同步刷新外框
        layoutToolbar()
    }

    private var displayedMosaic: Annotation? {
        guard tool == .move, let index = selectedAnnotationIndex else { return nil }
        return annotations[index].kind.tool == .mosaic ? annotations[index] : nil
    }

    private var displayedMosaicMode: MosaicMode {
        displayedMosaic?.mosaicMode ?? currentMosaicMode
    }

    /// 光标圆环与工具栏显示用的笔刷线宽：绘制马赛克时取下一笔线宽，选中已有马赛克时取该笔线宽。
    var displayedMosaicLineWidth: CGFloat {
        displayedMosaic?.lineWidth ?? currentMosaicLineWidth
    }

    public func toolbar(_ toolbar: EditorToolbarView, perform action: EditorToolbarAction) {
        switch action {
        case let .selectColor(color):
            applyColor(color)
            return
        case let .selectFontSize(size):
            applyFontSize(size)
            return
        default:
            break
        }
        if textEditingBox != nil { commitTextEditing() }
        window?.makeFirstResponder(self)
        switch action {
        case let .selectTool(newTool):
            selectTool(newTool)
        case .selectColor, .selectFontSize:
            break
        case let .selectLineWidth(width):
            applyLineWidth(width)
        case let .selectMosaicMode(mode):
            applyMosaicMode(mode)
        case .undo:
            undoLastAnnotation()
        case .redo:
            redoLastAnnotation()
        case .copy:
            requestCopy()
        case .save:
            requestSave()
        case .pin:
            requestPin()
        case .extractText:
            requestExtractText()
        case .close:
            session?.cancel()
        }
    }

}
