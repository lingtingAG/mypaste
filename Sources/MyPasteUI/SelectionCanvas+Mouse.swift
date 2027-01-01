import AppKit
import MyPasteCore

extension SelectionCanvasView {
    // MARK: - Mouse

    public override func mouseEntered(with event: NSEvent) {
        session?.activate(canvas: self)
        let previous = cursorPoint
        let point = convert(event.locationInWindow, from: nil)
        cursorPoint = point
        updateCursor(at: point)
        // 进入画布：旧位置（可能为 nil）到新位置的区域需要重绘
        invalidateCursor(from: previous, to: point)
    }

    public override func mouseExited(with event: NSEvent) {
        let previous = cursorPoint
        let oldHighlightRect = hoveredWindow.map { conservativeWindowHighlightRect($0) }
        cursorPoint = nil
        hoveredWindow = nil
        updateCursor(at: nil)
        // 离开画布：清掉旧十字线与放大镜
        if let previous {
            invalidateCursor(from: previous, to: previous)
        }
        // 窗口高亮不在十字线那一横一竖里。不标脏旧矩形（含标题胶囊）的话，高亮会留在画面上
        if let oldHighlightRect, !oldHighlightRect.isNull {
            invalidateRects([oldHighlightRect])
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        let previous = cursorPoint
        let point = convert(event.locationInWindow, from: nil)
        cursorPoint = point
        if mode == .colorPicker {
            invalidateCursor(from: previous, to: point)
            return
        }
        if selection == nil {
            // 窗口高亮按旧 / 新窗口矩形局部标脏；十字线与放大镜始终按光标标脏
            refreshHoveredWindow(at: point)
            invalidateCursor(from: previous, to: point)
        } else if case .drawing = dragState {
            // 绘制中 AppKit 通常发 mouseDragged。这条若走到，十字线与放大镜也要跟着光标走
            invalidateCursor(from: previous, to: point)
            invalidateAnnotationPreviewChange(old: previewAnnotation, new: previewAnnotation, selection: selection ?? .zero)
        } else if shouldDrawMosaicCursorRing {
            invalidateCursor(from: previous, to: point)
        }
        updateCursor(at: point)
    }

    func invalidateCursor(from old: CGPoint?, to new: CGPoint) {
        let rects = cursorDirtyRects(old: old, new: new)
        lastCursorInvalidationRects = rects
        for rect in rects {
            setNeedsDisplay(rect)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        guard mode == .edit else {
            pickColor(at: convert(event.locationInWindow, from: nil))
            return
        }
        if textEditingBox != nil {
            commitTextEditing()
            return
        }
        window?.makeFirstResponder(self)
        nudgingSelectedAnnotation = false
        guard let window else { return }
        session?.activate(canvas: self)
        window.acceptsMouseMovedEvents = true
        let point = clampPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = point

        if selection == nil {
            pendingWindowSelection = hoveredWindow
            dragState = .creating(start: point)
            selection = CGRect(origin: point, size: .zero)
            hoveredWindow = nil
            needsDisplay = true
            return
        }

        guard let currentSelection = selection else { return }
        // 小选区不绘制手柄（见 drawSelectionChrome），也不应响应手柄热区，否则内部点击会变成缩放
        if currentSelection.width > 18, currentSelection.height > 18,
           let handle = Geometry.handleHit(at: point, in: currentSelection, tolerance: 8) {
            dragState = .resizing(handle: handle, initial: currentSelection)
            updateCursor(at: point)
            return
        }

        guard currentSelection.contains(point) else {
            // 已有标注或撤销/重做记录时，不能靠点选区外静默丢掉工作；换选区请按 Esc 重来
            if !annotations.isEmpty || !undoStack.isEmpty || !redoStack.isEmpty {
                showToast(Self.cannotChangeSelectionMessage)
                return
            }
            if !AppSettings.shared.clickOutsideSelectionSelectsFullScreen {
                // 选项关闭：按下先只记位置，单击全程无反应；拖过阈值才在 mouseDragged 里重选
                dragState = .pendingOutsidePress(start: point)
                return
            }
            resetSelection()
            pendingWindowSelection = nil
            dragState = .creating(start: point)
            selection = CGRect(origin: point, size: .zero)
            hoveredWindow = nil
            needsDisplay = true
            return
        }

        if tool == .move {
            handleMoveToolMouseDown(at: point, event: event)
            return
        }

        let local = localPoint(point)
        switch tool {
        case .move:
            break
        case .text:
            beginTextEditing(at: local)
        case .number:
            addNumber(at: local)
        case .eraser:
            erase(at: local)
        case .pen, .marker, .mosaic:
            dragState = .drawing(start: local)
            strokePoints = [local]
            strokeTool = tool
            strokePathCache.reset()
            currentAnnotation = nil
            needsDisplay = true
        case .rectangle, .ellipse, .arrow, .blur:
            dragState = .drawing(start: local)
            currentAnnotation = makeAnnotation(tool: tool, localStart: local, localEnd: local)
            needsDisplay = true
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard mode == .edit else {
            let previous = cursorPoint
            let point = convert(event.locationInWindow, from: nil)
            cursorPoint = point
            invalidateCursor(from: previous, to: point)
            return
        }
        let previousCursor = cursorPoint
        let point = clampPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = point
        let shift = event.modifierFlags.contains(.shift)

        switch dragState {
        case let .creating(start):
            var end = point
            if shift {
                end = Geometry.constrainedEnd(from: start, to: end, square: true, angleSnap: false)
            }
            let old = selection
            let new = Geometry.selectionRect(from: start, to: end, in: bounds)
            selection = new
            hoveredWindow = nil
            invalidateSelectionChange(old: old, new: new, oldCursor: previousCursor, newCursor: point)

        case let .pendingOutsidePress(start):
            // 拖过阈值才算「选区外重选」：此时才丢旧选区，与首次拖选同一条路径
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { break }
            resetSelection()
            pendingWindowSelection = nil
            hoveredWindow = nil
            dragState = .creating(start: start)
            var end = point
            if shift {
                end = Geometry.constrainedEnd(from: start, to: end, square: true, angleSnap: false)
            }
            let new = Geometry.selectionRect(from: start, to: end, in: bounds)
            selection = new
            invalidateSelectionChange(old: nil, new: new, oldCursor: previousCursor, newCursor: point)

        case let .moving(start, initial):
            let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
            let old = selection
            let new = Geometry.movedRect(initial, by: delta, in: bounds)
            selection = new
            layoutToolbar()
            invalidateSelectionChange(old: old, new: new, oldCursor: previousCursor, newCursor: point)

        case let .resizing(handle, initial):
            let old = selection
            let new = Geometry.resizedRect(initial, handle: handle, to: point, in: bounds)
            selection = new
            layoutToolbar()
            invalidateSelectionChange(old: old, new: new, oldCursor: previousCursor, newCursor: point)

        case let .movingAnnotation(_, start, initial):
            let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
            var overlay = initial.translated(by: delta)
            if let selection {
                overlay = overlay.clamped(to: selection.size)
            }
            // 首个事件前覆盖层为空：此时画布上还是已提交位置，必须一起标脏
            let old = movingAnnotationOverlay ?? initial
            movingAnnotationOverlay = overlay
            if hypot(delta.x, delta.y) > 0.5 {
                movingAnnotationDidChange = true
            }
            if let selection {
                invalidateAnnotationOverlayChange(old: old, new: overlay, selection: selection)
            }

        case let .resizingAnnotation(_, handle, initial, initialBounds):
            guard let selection else { break }
            let local = localPoint(point)
            let resized = Geometry.resizedRect(initialBounds, handle: handle, to: local, in: CGRect(origin: .zero, size: selection.size))
            let mapped = initial.mapped(from: initialBounds, to: resized).clamped(to: selection.size)
            let old = movingAnnotationOverlay ?? initial
            movingAnnotationOverlay = mapped
            if mapped != initial {
                movingAnnotationDidChange = true
            }
            invalidateAnnotationOverlayChange(old: old, new: mapped, selection: selection)

        case .drawing:
            guard let selection else { break }
            if let previousCount = self.strokePoints?.count, previousCount > 0 {
                // 笔画预览：二次贝塞尔尾部只受最后 4 个点影响；按局部段标脏，避免每帧 O(N) 扫描整条笔画并整块重绘
                // 不要用 `if let strokePoints` 跨越 updateCurrentAnnotation，否则会额外持有引用导致每次 append 触发 O(N) 写时复制
                let tailStart = max(0, previousCount - 3)
                var dirtyPoints = self.strokePoints.map { Array($0[tailStart...]) } ?? []
                updateCurrentAnnotation(to: point, shift: shift)
                if let updatedCount = self.strokePoints?.count, updatedCount > previousCount, let newest = self.strokePoints?.last {
                    dirtyPoints.append(newest)
                }
                let kind: AnnotationKind
                switch strokeTool {
                case .marker: kind = .marker(points: dirtyPoints)
                case .mosaic: kind = .mosaic(points: dirtyPoints)
                default: kind = .pen(points: dirtyPoints)
                }
                let strokeWidth = strokeTool == .mosaic ? currentMosaicLineWidth : currentLineWidth
                let dirtyRect = Annotation.geometry(for: kind, lineWidth: strokeWidth)
                    .painted
                    .offsetBy(dx: selection.minX, dy: selection.minY)
                var rects = [dirtyRect]
                if shouldDrawMosaicCursorRing {
                    for cursor in [previousCursor, point].compactMap({ $0 }) {
                        rects.append(mosaicCursorRingRect(at: cursor))
                    }
                }
                invalidateRects(rects)
            } else {
                let oldRect = currentAnnotation.map { annotationRectInView($0, selection: selection) }
                updateCurrentAnnotation(to: point, shift: shift)
                let newRect = currentAnnotation.map { annotationRectInView($0, selection: selection) }
                invalidateRects([oldRect, newRect].compactMap { $0 })
            }

        case .none:
            break
        }
        updateCursor(at: point)
    }

    public override func mouseUp(with event: NSEvent) {
        guard mode == .edit else { return }
        let point = clampPoint(convert(event.locationInWindow, from: nil))
        cursorPoint = point

        switch dragState {
        case let .creating(start):
            var finalRect = selection ?? .zero
            let traveled = hypot(point.x - start.x, point.y - start.y)
            if traveled < 3 {
                if let pendingWindowSelection {
                    finalRect = pendingWindowSelection.localRect
                } else {
                    finalRect = bounds
                }
                finalRect = Geometry.clampedRect(finalRect, to: bounds)
                if finalRect.width < 8 || finalRect.height < 8 {
                    finalRect = bounds
                }
            } else {
                // 有意的细长拖选尊重用户尺寸，只钳位到最小可编辑尺寸，不替换为全屏
                finalRect = Geometry.clampedRect(finalRect, to: bounds)
                finalRect.size.width = max(finalRect.width, min(8, bounds.width))
                finalRect.size.height = max(finalRect.height, min(8, bounds.height))
                finalRect = Geometry.clampedRect(finalRect, to: bounds)
            }
            selection = finalRect
            annotations.removeAll()
            undoStack.removeAll()
            redoStack.removeAll()
            selectedAnnotationID = nil
            tool = initialTool
            pendingWindowSelection = nil
            hoveredWindow = nil
            showToolbar()
            showTextInputHintIfNeeded()
            window?.makeFirstResponder(self)

        case .moving, .resizing:
            if let currentSelection = selection {
                selection = Geometry.clampedRect(currentSelection, to: bounds)
            }
            layoutToolbar()
            updateToolbarState()

        case .movingAnnotation, .resizingAnnotation:
            // 拖动结束才落到已提交集合：整场拖动只重建一次标注位图
            commitMovingAnnotationIfNeeded()

        case .drawing:
            finishCurrentAnnotation()

        case .pendingOutsidePress:
            // 单击选区外且选项关闭：不改选区
            break

        case .none:
            break
        }

        dragState = .none
        updateCursor(at: point)
        needsDisplay = true
    }

    public override func rightMouseDown(with event: NSEvent) {
        if textEditingBox != nil {
            cancelTextEditing()
            return
        }
        // 绘制中右键只取消当前笔画，不退出整个截图会话
        if case .drawing = dragState {
            dragState = .none
            currentAnnotation = nil
            strokePoints = nil
            strokeTool = nil
            strokePathCache.reset()
            needsDisplay = true
            return
        }
        session?.cancel()
    }


    func handleMoveToolMouseDown(at point: CGPoint, event: NSEvent) {
        let local = localPoint(point)
        if let selected = selectedAnnotation,
           let handle = annotationResizeHandle(at: local, for: selected) {
            dragState = .resizingAnnotation(
                id: selected.id,
                handle: handle,
                initial: selected,
                initialBounds: selected.contentBounds
            )
            movingAnnotationSnapshot = annotations
            movingAnnotationDidChange = false
            updateCursor(at: point)
            return
        }
        if let hit = annotation(at: point) {
            selectAnnotation(hit)
            if event.clickCount >= 2, hit.isText {
                beginTextEditing(at: local, existing: hit)
            } else {
                dragState = .movingAnnotation(id: hit.id, start: point, initial: hit)
                movingAnnotationSnapshot = annotations
                // 真正的拖动才挂覆盖层：mouseDown 就挂会让每次点击都丢弃整张标注位图并重建
                movingAnnotationDidChange = false
                updateCursor(at: point)
            }
            needsDisplay = true
            return
        }
        if selectedAnnotationID != nil {
            selectedAnnotationID = nil
            updateToolbarState()
            needsDisplay = true
        }
        if event.clickCount >= 2 {
            session?.canvasRequestCopy(self)
            return
        }
        guard let currentSelection = selection else { return }
        dragState = .moving(start: point, initial: currentSelection)
        updateCursor(at: point)
    }

    func annotation(at point: CGPoint) -> Annotation? {
        let local = localPoint(point)
        if let overlay = movingAnnotationOverlay, overlay.hitTestForSelection(local) {
            return overlay
        }
        // 选中用命中：未填充的矩形 / 椭圆只有描边处才算命中，
        // 否则后画的透明框会抢走框内标注的点击（框内的箭头永远选不中）
        return annotations.last { $0.hitTestForSelection(local) }
    }

    func selectAnnotation(_ annotation: Annotation) {
        currentColor = annotation.color
        if case .mosaic = annotation.kind {
            // 马赛克线宽是笔刷档位（5/8/12/16），不污染画笔的 6 档 currentLineWidth
            currentMosaicMode = annotation.mosaicMode
            currentMosaicLineWidth = annotation.lineWidth
        } else {
            currentLineWidth = annotation.lineWidth
        }
        if case let .text(_, _, fontSize, _) = annotation.kind {
            currentFontSize = fontSize
        }
        selectedAnnotationID = annotation.id
        updateToolbarState()
    }

}
