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

    var isTextContext: Bool {
        tool == .text || textEditingBox != nil || selectedTextAnnotation != nil
    }

    func textAnnotation(at point: CGPoint) -> Annotation? {
        guard let selection else { return nil }
        let local = CGPoint(x: point.x - selection.minX, y: point.y - selection.minY)
        return annotations.reversed().first { annotation in
            guard case .text(_, _, _, _) = annotation.kind else { return false }
            return annotation.hitTest(local, tolerance: 4)
        }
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
            maxWidth = preferredWidth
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
                lineWidth: currentLineWidth,
                filled: currentlyFilled
            )
            annotations.append(annotation)
            selectedAnnotationID = annotation.id
        }

        currentFontSize = fontSize
        currentColor = color
        textEditingToolbarStyle = nil
        tool = .move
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

    func constrainTextEditorOrigin(_ proposed: CGPoint, size: CGSize) -> CGPoint {
        guard let selection else { return proposed }
        let minX = selection.minX + 1
        let maxX = max(minX, selection.maxX - size.width - 1)
        let bodyHeight = max(0, size.height - TextEditingBox.headerHeight)
        let minY = max(0, selection.minY - TextEditingBox.headerHeight)
        let maxY = max(minY, selection.maxY - bodyHeight - 1)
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
        if let box = textEditingBox {
            box.updateColor(color)
            box.focusField()
        } else if let selectedAnnotationID,
                  let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }) {
            if annotations[index].color != color {
                pushUndoSnapshot()
                annotations[index].color = color
                needsDisplay = true
            }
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
        } else if let selectedAnnotationID,
                  let index = annotations.firstIndex(where: { $0.id == selectedAnnotationID }),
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
