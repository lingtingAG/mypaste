import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Keyboard

    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            session?.cancel()
            return
        }
        if mode == .colorPicker {
            if isReturnOrEnter(event) {
                if let pointer = pointerLocation() { pickColor(at: pointer) }
            }
            return
        }

        // 统一走 ⌘ 组合键：工具栏每个按钮都有一个组合（与按钮提示一致）
        if event.modifierFlags.contains(.command) {
            if handleCommandShortcut(event) { return }
            super.keyDown(with: event)
            return
        }

        // 即使不复制也要吃掉按键，避免 Enter 落到微调 / 撤销等后续处理
        if isReturnOrEnter(event) {
            if textEditingBox == nil, hasUsableSelection {
                session?.canvasRequestCopy(self)
            }
            return
        }

        guard let selection else {
            super.keyDown(with: event)
            return
        }

        let pointStep: CGFloat = event.modifierFlags.contains(.option) ? 10 : 1
        // 方向键微调 / Delete 只作用于「移动工具下选中的标注」：
        // 绘制工具里刚画完的形状虽然处于选中态，但方向键仍要移动选区本身
        if tool == .move, selectedAnnotationID != nil {
            if event.keyCode == 51 {
                deleteSelectedAnnotation()
                return
            }
            if handleArrowKeyForSelectedAnnotation(event.keyCode, step: pointStep) {
                return
            }
        }
        if handleArrowKey(event.keyCode, selection: selection, step: pointStep, resize: event.modifierFlags.contains(.shift)) {
            return
        }

        if event.keyCode == 51 {
            undoLastAnnotation()
            return
        }
        if event.keyCode == 48 {
            if event.modifierFlags.contains(.shift) {
                requestSelectWholeScreen()
            }
            return
        }
        super.keyDown(with: event)
    }

    /// Return（36）与小键盘 Enter（76），且没有 ⌘ / ⌥ / ⌃（Shift 单独按下仍视为确认）
    func isReturnOrEnter(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        return event.modifierFlags.intersection([.command, .option, .control]).isEmpty
    }

    enum EditorCommand: Hashable {
        case tool(Tool)
        case copy
        case copyOnly
        case save
        case pin
        case copyColor
        case fontSize
        case extractText
        case undo
        case redo
    }

    /// 编辑器命令表：组合键 → 动作。**唯一数据源**，
    /// 快捷键响应、工具栏按钮提示、设置里的使用说明、回归测试都读它。
    ///
    /// 组合必须避开主菜单已占用的键：编辑菜单的 ⌘X/⌘C/⌘V/⌘A、应用菜单的 ⌘H/⌘Q/⌘,。
    /// 主菜单的快捷键在事件进入第一响应者**之前**就被消费，撞车时画布根本收不到按键。
    ///
    /// 实测（AppKit 菜单匹配规则）：菜单项的修饰键掩码只要是事件修饰键的**子集**就算命中，
    /// **额外的 Shift 不算避让**——所以 ⌘V 的变体 ⇧⌘V 同样会被「粘贴」吃掉。
    /// 编辑菜单又不能删：没有它，文字输入框的 ⌘C/⌘V 会失效（实测只有 ⌘A 仍可用）。
    /// 因此编辑器只能用空闲字母：移动 ⌘G / 箭头 ⌘J / 橡皮擦 ⌘K / 取色 ⌘L。
    /// 复制 ⌘C、撤销 ⌘Z、重做 ⇧⌘Z 与菜单共享是安全的——菜单动作与画布动作完全一致。
    static let commandShortcuts: [(command: EditorCommand, key: String, modifiers: NSEvent.ModifierFlags)] = [
        (.tool(.move), "g", [.command]),
        (.tool(.rectangle), "r", [.command]),
        (.tool(.ellipse), "e", [.command]),
        (.tool(.arrow), "j", [.command]),
        (.tool(.pen), "b", [.command]),
        (.tool(.marker), "i", [.command]),
        (.tool(.text), "t", [.command]),
        (.tool(.mosaic), "d", [.command]),
        (.tool(.blur), "u", [.command]),
        (.tool(.number), "n", [.command]),
        (.tool(.eraser), "k", [.command]),
        (.copy, "c", [.command]),
        (.copyOnly, "y", [.command]),
        (.save, "s", [.command]),
        (.pin, "p", [.command]),
        (.copyColor, "l", [.command]),
        (.fontSize, "f", [.command, .shift]),
        // 提取文字与文字工具同键位、只多一个 Shift：⌘T 不在主菜单里，⇧⌘T 不会被菜单吃掉
        (.extractText, "t", [.command, .shift]),
        // 撤销 / 重做与编辑菜单共享同一组合与同一动作，列入表里才能在设置说明中一并列出
        (.undo, "z", [.command]),
        (.redo, "z", [.command, .shift]),
    ]

    /// 组合键的可读形式，如 ⇧⌘V
    static func shortcutLabel(key: String, modifiers: NSEvent.ModifierFlags) -> String {
        var label = ""
        if modifiers.contains(.control) { label += "⌃" }
        if modifiers.contains(.option) { label += "⌥" }
        if modifiers.contains(.shift) { label += "⇧" }
        if modifiers.contains(.command) { label += "⌘" }
        return label + key.uppercased()
    }

    func handleCommandShortcut(_ event: NSEvent) -> Bool {
        let key = (event.charactersIgnoringModifiers ?? "").lowercased()
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let entry = Self.commandShortcuts.first(where: { $0.key == key && $0.modifiers == modifiers }) else {
            return false
        }
        switch entry.command {
        case let .tool(tool):
            selectTool(tool)
        case .copy:
            requestCopy()
        case .copyOnly:
            requestCopyOnly()
        case .save:
            requestSave()
        case .pin:
            requestPin()
        case .copyColor:
            copyColorUnderCursor()
        case .fontSize:
            toolbar?.presentFontSizeMenu()
        case .extractText:
            requestExtractText()
        case .undo:
            undoLastAnnotation()
        case .redo:
            redoLastAnnotation()
        }
        return true
    }

    /// 当前改粗细是否作用于马赛克（绘制马赛克，或移动工具下选中马赛克标注）。
    var isMosaicStyleContext: Bool {
        if tool == .mosaic { return true }
        guard tool == .move, let index = selectedAnnotationIndex else { return false }
        if case .mosaic = annotations[index].kind { return true }
        return false
    }

    func applyLineWidth(_ width: CGFloat) {
        if isMosaicStyleContext {
            applyMosaicLineWidth(width)
            return
        }
        currentLineWidth = width
        AppSettings.shared.toolLineWidth = width
        // 文字编辑中不改正在编辑的标注：线宽只作用于下一笔
        if textEditingBox == nil, let index = styleTargetIndex, annotations[index].lineWidth != width {
            pushUndoSnapshot()
            annotations[index].lineWidth = width
            needsDisplay = true
        }
        updateToolbarState()
    }

    /// 马赛克笔刷粗细：下一笔与选中的马赛克标注都走这里，并写回设置持久化。
    func applyMosaicLineWidth(_ width: CGFloat) {
        currentMosaicLineWidth = width
        AppSettings.shared.mosaicLineWidth = width
        if let index = styleTargetIndex,
           case .mosaic = annotations[index].kind,
           abs(annotations[index].lineWidth - width) > 0.01 {
            pushUndoSnapshot()
            annotations[index].lineWidth = width
        }
        if let point = cursorPoint {
            invalidateCursor(from: point, to: point)
        }
        updateToolbarState()
    }

    /// 切换像素马赛克 / 彩色涂鸦：记住选择并同步到选中的马赛克标注。
    func applyMosaicMode(_ mode: MosaicMode) {
        currentMosaicMode = mode
        AppSettings.shared.mosaicMode = mode
        if let index = styleTargetIndex,
           case .mosaic = annotations[index].kind,
           annotations[index].mosaicMode != mode {
            pushUndoSnapshot()
            annotations[index].mosaicMode = mode
        }
        updateToolbarState()
        needsDisplay = true
    }

    func handleArrowKey(_ keyCode: UInt16, selection: CGRect, step: CGFloat, resize: Bool) -> Bool {
        var rect = selection
        switch keyCode {
        case 123:
            if resize { rect.size.width = max(8, rect.width - step) } else { rect.origin.x -= step }
        case 124:
            if resize { rect.size.width += step } else { rect.origin.x += step }
        case 125:
            if resize { rect.size.height += step } else { rect.origin.y += step }
        case 126:
            if resize { rect.size.height = max(8, rect.height - step) } else { rect.origin.y -= step }
        default:
            return false
        }
        if resize {
            self.selection = Geometry.clampedRect(rect, to: bounds)
        } else {
            self.selection = Geometry.movedRect(rect, by: .zero, in: bounds)
        }
        layoutToolbar()
        needsDisplay = true
        return true
    }

    func handleArrowKeyForSelectedAnnotation(_ keyCode: UInt16, step: CGFloat) -> Bool {
        guard let index = selectedAnnotationIndex else { return false }
        var delta = CGPoint.zero
        switch keyCode {
        case 123: delta.x = -step
        case 124: delta.x = step
        case 125: delta.y = step
        case 126: delta.y = -step
        default: return false
        }
        var moved = annotations[index].translated(by: delta)
        if let selection {
            moved = moved.clamped(to: selection.size)
        }
        guard moved != annotations[index] else { return true }
        if !nudgingSelectedAnnotation {
            pushUndoSnapshot()
            nudgingSelectedAnnotation = true
        }
        annotations[index] = moved
        needsDisplay = true
        return true
    }

    func deleteSelectedAnnotation() {
        guard let index = selectedAnnotationIndex else { return }
        pushUndoSnapshot()
        annotations.remove(at: index)
        selectedAnnotationID = nil
        updateToolbarState()
        needsDisplay = true
    }

    @objc public func copy(_ sender: Any?) {
        requestCopy()
    }

    @objc public func undo(_ sender: Any?) {
        undoLastAnnotation()
    }

    @objc public func redo(_ sender: Any?) {
        redoLastAnnotation()
    }

    public override func selectAll(_ sender: Any?) {
        requestSelectWholeScreen()
    }

    /// 选满整屏：只在还没有选区时可用。
    /// 编辑中改选区会连带丢掉标注与撤销栈，而 ⌘A 是肌肉记忆键，
    /// 不能变成「误触即丢数据」的陷阱（编辑中请按 Esc 重新截图）。
    func requestSelectWholeScreen() {
        guard selection == nil else {
            showToast(Self.cannotChangeSelectionMessage)
            return
        }
        selection = bounds
        annotations.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        selectedAnnotationID = nil
        tool = initialTool
        showToolbar()
        showTextInputHintIfNeeded()
        needsDisplay = true
    }

}
