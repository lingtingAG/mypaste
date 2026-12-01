import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Toolbar

    func showToolbar() {
        if toolbar == nil {
            let bar = EditorToolbarView()
            bar.delegate = self
            toolbar = bar
            addSubview(bar)
        }
        // 先取消隐藏再布局：layoutToolbar 会跳过隐藏中的工具栏，顺序反了会沿用旧选区的 frame
        toolbar?.isHidden = false
        layoutToolbar()
        updateToolbarState()
    }

    func layoutToolbar() {
        guard let toolbar, !toolbar.isHidden, let selection else { return }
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
        toolbar.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    func updateToolbarState() {
        toolbar?.update(
            tool: tool,
            color: currentColor,
            lineWidth: currentLineWidth,
            filled: currentlyFilled,
            fontSize: displayedTextFontSize,
            showsTextOptions: textEditingBox != nil || selectedTextAnnotation != nil,
            isTextEditing: textEditingBox != nil,
            canUndo: !undoStack.isEmpty,
            canRedo: !redoStack.isEmpty
        )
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
        case .toggleFill:
            toggleFillShape()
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
        case .close:
            session?.cancel()
        }
    }

}
