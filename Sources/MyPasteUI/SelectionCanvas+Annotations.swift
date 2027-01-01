import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Tools

    func selectTool(_ newTool: Tool) {
        guard selection != nil else { return }
        commitTextEditing()
        // 切工具结束这一轮方向键微调。否则下一次微调会并进上一条撤销。
        nudgingSelectedAnnotation = false
        // 离开「移动」工具时取消标注选中，避免改颜色/线宽/填充误改上一笔。
        // 要改已有标注的样式，请先切回移动工具或再点选该标注。
        if newTool != .move {
            selectedAnnotationID = nil
        }
        tool = newTool
        AppSettings.shared.lastTool = newTool
        window?.makeFirstResponder(self)
        updateToolbarState()
        updateCursor(at: pointerLocation())
        needsDisplay = true
    }

    func makeAnnotation(tool: Tool, localStart: CGPoint, localEnd: CGPoint) -> Annotation? {
        let kind: AnnotationKind
        switch tool {
        case .rectangle:
            kind = .rectangle(Geometry.normalizedRect(from: localStart, to: localEnd))
        case .ellipse:
            kind = .ellipse(Geometry.normalizedRect(from: localStart, to: localEnd))
        case .arrow:
            kind = .arrow(from: localStart, to: localEnd)
        case .pen:
            kind = .pen(points: [localStart])
        case .marker:
            kind = .marker(points: [localStart])
        case .blur:
            kind = .blur(Geometry.normalizedRect(from: localStart, to: localEnd))
        case .text, .number, .eraser, .move, .mosaic:
            return nil
        }
        return Annotation(
            kind: kind,
            color: currentColor,
            lineWidth: currentLineWidth
        )
    }

    func updateCurrentAnnotation(to point: CGPoint, shift: Bool) {
        if strokePoints != nil {
            appendStrokePoint(point)
            return
        }
        guard let selection, case let .drawing(start) = dragState, var annotation = currentAnnotation else { return }
        let localStart = clampLocalPoint(start, in: selection)
        var localEnd = clampLocalPoint(localPoint(point), in: selection)

        switch tool {
        case .rectangle, .ellipse, .blur:
            if shift {
                localEnd = Geometry.constrainedEnd(from: localStart, to: localEnd, square: true, angleSnap: false)
            }
            let rect = Geometry.normalizedRect(from: localStart, to: localEnd)
            switch tool {
            case .rectangle: annotation.kind = .rectangle(rect)
            case .ellipse: annotation.kind = .ellipse(rect)
            case .blur: annotation.kind = .blur(rect)
            default: break
            }
        case .arrow:
            let end = shift
                ? Geometry.constrainedEnd(from: localStart, to: localEnd, square: false, angleSnap: true)
                : localEnd
            annotation.kind = .arrow(from: localStart, to: end)
        case .pen, .marker:
            break
        default:
            break
        }
        currentAnnotation = annotation
        // 脏区由调用方（mouseDragged）按旧 / 新预览范围标脏，这里不再整屏重绘
    }

    func appendStrokePoint(_ point: CGPoint) {
        guard let selection else { return }
        let localEnd = clampLocalPoint(localPoint(point), in: selection)
        guard strokePoints != nil else { return }
        if let last = strokePoints?.last {
            let distance = hypot(localEnd.x - last.x, localEnd.y - last.y)
            if distance < 1.2 { return }
        }
        strokePoints?.append(localEnd)
    }

    func finishCurrentAnnotation() {
        let annotation: Annotation
        if let stroke = makeStrokeAnnotation() {
            strokePoints = nil
            strokeTool = nil
            strokePathCache.reset()
            annotation = stroke
        } else if let current = currentAnnotation {
            currentAnnotation = nil
            annotation = current
        } else {
            return
        }
        guard isAnnotationValid(annotation) else {
            needsDisplay = true
            return
        }
        pushUndoSnapshot()
        annotations.append(annotation)
        selectedAnnotationID = annotation.id
        switch annotation.kind {
        case .rectangle, .ellipse:
            tool = .move
        default:
            break
        }
        updateToolbarState()
        updateCursor(at: pointerLocation())
        needsDisplay = true
    }

    func makeStrokeAnnotation() -> Annotation? {
        guard let points = strokePoints, !points.isEmpty else { return nil }
        if strokeTool == .mosaic {
            return Annotation(
                kind: .mosaic(points: points),
                color: currentColor,
                lineWidth: currentMosaicLineWidth,
                mosaicMode: currentMosaicMode
            )
        }
        let kind: AnnotationKind
        switch strokeTool {
        case .marker: kind = .marker(points: points)
        default: kind = .pen(points: points)
        }
        return Annotation(
            kind: kind,
            color: currentColor,
            lineWidth: currentLineWidth
        )
    }

    /// 绘制中的预览：矩形等走 currentAnnotation；笔画只在预览时包一层 Annotation
    var previewAnnotation: Annotation? {
        currentAnnotation ?? makeStrokeAnnotation()
    }

    func isAnnotationValid(_ annotation: Annotation) -> Bool {
        switch annotation.kind {
        case let .rectangle(rect), let .ellipse(rect), let .blur(rect):
            return rect.width >= 3 && rect.height >= 3
        case let .arrow(from, to):
            return hypot(to.x - from.x, to.y - from.y) >= 4
        case let .pen(points), let .marker(points), let .mosaic(points):
            return !points.isEmpty
        case let .text(_, string, _, _):
            return !string.isEmpty
        case .number:
            return true
        }
    }

    func addNumber(at localPoint: CGPoint) {
        let next = (annotations.compactMap { annotation -> Int? in
            if case let .number(_, value) = annotation.kind { return value }
            return nil
        }.max() ?? 0) + 1
        pushUndoSnapshot()
        let annotation = Annotation(
            kind: .number(center: localPoint, value: next),
            color: currentColor,
            lineWidth: currentLineWidth
        )
        annotations.append(annotation)
        selectedAnnotationID = annotation.id
        updateToolbarState()
        needsDisplay = true
    }

    func erase(at localPoint: CGPoint) {
        // 与选中同一套命中：未填充的框只有描边处可擦，内部标注优先被擦掉
        guard let index = annotations.lastIndex(where: { $0.hitTestForSelection(localPoint) }) else { return }
        pushUndoSnapshot()
        if annotations[index].id == selectedAnnotationID {
            selectedAnnotationID = nil
        }
        annotations.remove(at: index)
        updateToolbarState()
        needsDisplay = true
    }

    func undoLastAnnotation() {
        guard let previous = undoStack.popLast() else { return }
        nudgingSelectedAnnotation = false
        redoStack.append(AnnotationSnapshot(annotations: annotations, selectedAnnotationID: selectedAnnotationID))
        annotations = previous.annotations
        // 恢复当时的选中项：删除标注后撤销要能接着改样式，工具栏也要同步
        selectedAnnotationID = previous.selectedAnnotationID
        clearMissingAnnotationSelection()
        syncStyleFromSelection()
        updateToolbarState()
        needsDisplay = true
    }

    func redoLastAnnotation() {
        guard let next = redoStack.popLast() else { return }
        nudgingSelectedAnnotation = false
        undoStack.append(AnnotationSnapshot(annotations: annotations, selectedAnnotationID: selectedAnnotationID))
        annotations = next.annotations
        selectedAnnotationID = next.selectedAnnotationID
        clearMissingAnnotationSelection()
        syncStyleFromSelection()
        updateToolbarState()
        needsDisplay = true
    }

    func syncStyleFromSelection() {
        guard let selected = selectedAnnotation else { return }
        currentColor = selected.color
        if case .mosaic = selected.kind {
            // 马赛克线宽是笔刷档位，不覆盖画笔 / 箭头等工具的 currentLineWidth
            currentMosaicMode = selected.mosaicMode
            currentMosaicLineWidth = selected.lineWidth
        } else {
            currentLineWidth = selected.lineWidth
        }
        if case let .text(_, _, fontSize, _) = selected.kind {
            currentFontSize = fontSize
        }
    }

    func clearMissingAnnotationSelection() {
        guard let selectedAnnotationID else { return }
        if !annotations.contains(where: { $0.id == selectedAnnotationID }) {
            self.selectedAnnotationID = nil
        }
    }

    func pushUndoSnapshot() {
        pushUndoSnapshot(annotations)
    }

    func pushUndoSnapshot(_ snapshot: [Annotation]) {
        undoStack.append(AnnotationSnapshot(annotations: snapshot, selectedAnnotationID: selectedAnnotationID))
        if undoStack.count > 50 { undoStack.removeFirst() }
        redoStack.removeAll()
        nudgingSelectedAnnotation = false
        updateToolbarState()
    }


    func requestCopy() {
        guard hasUsableSelection else {
            showToast("请先选择区域")
            return
        }
        session?.canvasRequestCopy(self)
    }

    func requestCopyOnly() {
        guard hasUsableSelection else {
            showToast("请先选择区域")
            return
        }
        session?.canvasRequestCopyOnly(self)
    }

    func requestSave() {
        guard hasUsableSelection else {
            showToast("请先选择区域")
            return
        }
        session?.canvasRequestSave(self)
    }

    func requestPin() {
        guard hasUsableSelection else {
            showToast("请先选择区域")
            return
        }
        session?.canvasRequestPin(self)
    }

    func requestExtractText() {
        guard hasUsableSelection else {
            showToast("请先选择区域")
            return
        }
        session?.canvasRequestExtractText(self)
    }
}
