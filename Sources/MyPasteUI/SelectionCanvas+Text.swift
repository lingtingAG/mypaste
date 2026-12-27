import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Text editing

    var selectedAnnotation: Annotation? {
        if let overlay = movingAnnotationOverlay, overlay.id == selectedAnnotationID {
            return overlay
        }
        guard let selectedAnnotationID else { return nil }
        return annotations.first { $0.id == selectedAnnotationID }
    }

    var selectedAnnotationIndex: Int? {
        guard let selectedAnnotationID else { return nil }
        return annotations.firstIndex { $0.id == selectedAnnotationID }
    }

    /// 样式改动（颜色 / 线宽 / 填充 / 字号）只作用于「移动工具下选中的标注」。
    /// 绘制工具里改样式是给下一笔用的：画完会自动选中上一笔，
    /// 若无此约束，改一次颜色会把刚画完的形状一起改掉。
    var styleTargetIndex: Int? {
        guard tool == .move else { return nil }
        return selectedAnnotationIndex
    }

    var selectedTextAnnotation: Annotation? {
        guard let selected = selectedAnnotation, selected.isText else { return nil }
        return selected
    }

    var displayedTextFontSize: CGFloat {
        if let textEditingBox { return textEditingBox.fontSize }
        if let selectedTextAnnotation, case let .text(_, _, fontSize, _) = selectedTextAnnotation.kind {
            return fontSize
        }
        return currentFontSize
    }

    func beginTextEditing(
        at localPoint: CGPoint,
        existing: Annotation? = nil,
        presetText: String? = nil,
        presetFontSize: CGFloat? = nil
    ) {
        guard let selection, textEditingBox == nil else { return }

        var editingString = presetText ?? ""
        var bodyPoint = CGPoint(x: selection.minX + localPoint.x, y: selection.minY + localPoint.y)
        var fontSize = presetFontSize ?? currentFontSize
        var color = currentColor

        if textEditingToolbarStyle == nil {
            textEditingToolbarStyle = (currentColor, currentFontSize)
        }

        var existingWrapWidth: CGFloat? = nil
        if let existing, case let .text(origin, string, existingSize, wrapWidth) = existing.kind {
            existingWrapWidth = wrapWidth
            editingString = string
            bodyPoint = CGPoint(x: selection.minX + origin.x, y: selection.minY + origin.y)
            fontSize = existingSize
            color = existing.color
            currentFontSize = existingSize
            currentColor = existing.color
            editingTextID = existing.id
            selectedAnnotationID = existing.id
            textEditingUndoSnapshot = annotations
        }

        let measuredWidth = TextMetrics.textSize(editingString, fontSize: fontSize, wrapWidth: existingWrapWidth).width
        let preferredWidth: CGFloat
        let maxWidth: CGFloat
        if let existingWrapWidth, existingWrapWidth > 40 {
            preferredWidth = existingWrapWidth + TextMetrics.padding.width * 2
            // 折行宽度随缩放累积后可能远大于选区：输入框宽度要封顶，不能撑到接近整屏
            maxWidth = min(preferredWidth, selection.width)
        } else {
            preferredWidth = max(252, measuredWidth + 54)
            maxWidth = max(preferredWidth, selection.width - 2)
        }
        let availableWidth = max(80, min(bounds.maxX, selection.maxX) - bodyPoint.x - 1)
        let boxWidth = min(preferredWidth, max(160, availableWidth))
        let minX = selection.minX + 1
        let maxX = max(minX, selection.maxX - boxWidth - 1)
        let origin = CGPoint(
            x: min(max(bodyPoint.x, minX), maxX),
            y: bodyPoint.y - TextEditingBox.headerHeight
        )
        let box = TextEditingBox(
            origin: origin,
            width: boxWidth,
            maxWidth: maxWidth,
            fontSize: fontSize,
            color: color,
            text: editingString
        )
        box.constrainOrigin = { [weak self] proposed, size in
            self?.constrainTextEditorOrigin(proposed, size: size) ?? proposed
        }
        box.onOriginChanged = { [weak self, weak box] in
            guard let self, let box else { return }
            self.updateTextEditorCapacity(box)
        }
        box.onTextChanged = { [weak self, weak box] in
            guard let self, let box else { return }
            self.updateTextEditorCapacity(box)
        }
        box.onCommit = { [weak self] in self?.commitTextEditing() }
        box.onCancel = { [weak self] in self?.cancelTextEditing() }

        addSubview(box)
        textEditingBox = box
        playTextEditorAppearanceAnimation(box)
        box.frame.origin = constrainTextEditorOrigin(box.frame.origin, size: box.frame.size)
        updateTextEditorCapacity(box)
        box.focusField()
        if existing != nil {
            box.setText(editingString, selectAll: true)
        }
        updateToolbarState()
        needsDisplay = true
    }

    func commitTextEditing() {
        guard let box = textEditingBox else { return }
        guard let selection else {
            removeTextEditorBox(box)
            return
        }
        let string = box.textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyOrigin = box.bodyOrigin
        let origin = CGPoint(
            x: bodyOrigin.x - selection.minX,
            y: bodyOrigin.y - selection.minY
        )
        let fontSize = box.fontSize
        let color = box.color
        let wrapWidth = TextMetrics.wrapWidthIfNeeded(string, fontSize: fontSize, layoutWidth: box.layoutWidth)
        let editedID = editingTextID
        let undoSnapshot = textEditingUndoSnapshot
        removeTextEditorBox(box)

        if let editedID, let index = annotations.firstIndex(where: { $0.id == editedID }) {
            if string.isEmpty {
                if let undoSnapshot { pushUndoSnapshot(undoSnapshot) }
                annotations.remove(at: index)
                selectedAnnotationID = nil
            } else {
                var updated = annotations[index]
                updated.kind = .text(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth)
                updated.color = color
                if let undoSnapshot, updated != annotations[index] {
                    pushUndoSnapshot(undoSnapshot)
                }
                annotations[index] = updated
                selectedAnnotationID = editedID
            }
        } else if !string.isEmpty {
            pushUndoSnapshot()
            let annotation = Annotation(
                kind: .text(origin: origin, string: string, fontSize: fontSize, wrapWidth: wrapWidth),
                color: color,
                lineWidth: currentLineWidth
            )
            annotations.append(annotation)
            selectedAnnotationID = annotation.id
        }

        currentFontSize = fontSize
        currentColor = color
        textEditingToolbarStyle = nil
        tool = .move
        // 只有真的留下文字才关掉引导。空白提交没有标注，下次还要提示入口。
        if !string.isEmpty {
            AppSettings.shared.hasUsedTextAnnotation = true
        }
        window?.makeFirstResponder(self)
        updateToolbarState()
        needsDisplay = true
    }

    func cancelTextEditing() {
        guard let box = textEditingBox else { return }
        if let style = textEditingToolbarStyle {
            currentColor = style.color
            currentFontSize = style.fontSize
        }
        removeTextEditorBox(box)
        window?.makeFirstResponder(self)
        updateToolbarState()
        needsDisplay = true
    }

    func removeTextEditorBox(_ box: TextEditingBox) {
        box.onCommit = nil
        box.onCancel = nil
        box.onTextChanged = nil
        box.onOriginChanged = nil
        box.constrainOrigin = nil
        box.removeFromSuperview()
        textEditingBox = nil
        editingTextID = nil
        textEditingUndoSnapshot = nil
        textEditingToolbarStyle = nil
    }

    /// 文字输入框出现动效：淡入 + 轻微放大。
    ///
    /// 模型终态先设为 opacity 1、transform 为 identity（`fadeIn` 只负责过程表现），
    /// 否则动画结束后输入框会停在透明状态。
    func playTextEditorAppearanceAnimation(_ box: TextEditingBox) {
        guard let layer = box.layer else { return }
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        UITheme.Motion.fadeIn(layer, duration: UITheme.Motion.control, distance: 0)
    }

    func constrainTextEditorOrigin(_ proposed: CGPoint, size: CGSize) -> CGPoint {
        guard let selection else { return proposed }
        let minX = selection.minX + 1
        let maxX = max(minX, selection.maxX - size.width - 1)
        // 表头可以露在选区上沿之外，文字本体在表头下面，底边按整框高度收。
        // 只减文字高度会让正文落到选区外，导出时被裁掉。
        let minY = max(0, selection.minY - TextEditingBox.headerHeight)
        let maxY = max(minY, selection.maxY - size.height - 1)
        return CGPoint(
            x: min(max(proposed.x, minX), maxX),
            y: min(max(proposed.y, minY), maxY)
        )
    }

    func updateTextEditorCapacity(_ box: TextEditingBox) {
        guard let selection else { return }
        let availableWidth = max(80, selection.maxX - box.frame.minX - 1)
        box.setAvailableWidth(availableWidth)
        box.frame.origin = constrainTextEditorOrigin(box.frame.origin, size: box.frame.size)
    }

    func applyColor(_ color: RGBAColor) {
        currentColor = color
        AppSettings.shared.toolColor = color
        if isMosaicStyleContext {
            // 马赛克下点颜色 = 想画彩色涂鸦：自动切到彩色涂鸦并应用该颜色
            currentMosaicMode = .doodle
            AppSettings.shared.mosaicMode = .doodle
            if let index = styleTargetIndex, case .mosaic = annotations[index].kind,
               annotations[index].color != color || annotations[index].mosaicMode != .doodle {
                pushUndoSnapshot()
                annotations[index].color = color
                annotations[index].mosaicMode = .doodle
            }
            needsDisplay = true
        } else if let box = textEditingBox {
            box.updateColor(color)
            box.focusField()
        } else if let index = styleTargetIndex, annotations[index].color != color {
            pushUndoSnapshot()
            annotations[index].color = color
            needsDisplay = true
        }
        updateToolbarState()
        updateCursor(at: pointerLocation())
    }

    func applyFontSize(_ size: CGFloat) {
        let clamped = TextMetrics.clampedFontSize(size)
        currentFontSize = clamped
        AppSettings.shared.toolFontSize = clamped
        if let box = textEditingBox {
            box.updateFontSize(clamped)
            box.frame.origin = constrainTextEditorOrigin(box.frame.origin, size: box.frame.size)
            updateTextEditorCapacity(box)
            box.focusField()
        } else if let index = styleTargetIndex,
                  case let .text(origin, string, currentSize, wrapWidth) = annotations[index].kind {
            guard abs(currentSize - clamped) > 0.01 else {
                updateToolbarState()
                return
            }
            var newOrigin = origin
            if let selection {
                let textSize = TextMetrics.textRect(origin: .zero, string: string, fontSize: clamped, wrapWidth: wrapWidth).size
                newOrigin.x = min(newOrigin.x, max(0, selection.width - textSize.width))
                newOrigin.y = min(newOrigin.y, max(0, selection.height - textSize.height))
            }
            pushUndoSnapshot()
            annotations[index].kind = .text(origin: newOrigin, string: string, fontSize: clamped, wrapWidth: wrapWidth)
            needsDisplay = true
        }
        updateToolbarState()
    }

}
