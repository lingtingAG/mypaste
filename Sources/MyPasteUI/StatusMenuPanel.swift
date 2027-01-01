import AppKit
import MyPasteCore

/// 自绘菜单栏下拉面板的数据项（用于方案 A 与方案 C）。
struct StatusMenuItemModel {
    let id: String
    let title: String
    let symbol: String
    var shortcut: String?
    var isEnabled: Bool
    var isChecked: Bool
    var submenuKey: String?
    var isSubItem: Bool
    var isWarning: Bool
    var tooltip: String?
    var onSelect: (() -> Void)?

    init(
        id: String,
        title: String,
        symbol: String,
        shortcut: String? = nil,
        isEnabled: Bool = true,
        isChecked: Bool = false,
        submenuKey: String? = nil,
        isSubItem: Bool = false,
        isWarning: Bool = false,
        tooltip: String? = nil,
        onSelect: (() -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.submenuKey = submenuKey
        self.isSubItem = isSubItem
        self.isWarning = isWarning
        self.tooltip = tooltip
        self.onSelect = onSelect
    }
}

struct StatusMenuSectionModel {
    let title: String
    let items: [StatusMenuItemModel]
}

final class StatusMenuRowView: NSView {
    let itemModel: StatusMenuItemModel
    private let isStatus: Bool
    var isExpanded: Bool = false
    var isHighlighted = false {
        didSet {
            guard isHighlighted != oldValue else { return }
            needsDisplay = true
        }
    }
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
        }
    }
    var onClick: ((StatusMenuItemModel) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    var selectableByKeyboard: Bool { itemModel.isEnabled }

    override var isFlipped: Bool { true }

    init(item: StatusMenuItemModel, isStatus: Bool) {
        self.itemModel = item
        self.isStatus = isStatus
        super.init(frame: .zero)
        setAccessibilityLabel(item.title)
        toolTip = item.tooltip
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var activeFill: Bool {
        itemModel.isEnabled && (isHighlighted || isHovered)
    }

    override func draw(_ dirtyRect: NSRect) {
        let fg: NSColor
        let iconColor: NSColor
        if activeFill {
            UITheme.brandAccent.setFill()
            NSBezierPath(
                roundedRect: bounds,
                xRadius: UITheme.menuRowCornerRadius,
                yRadius: UITheme.menuRowCornerRadius
            ).fill()
            fg = NSColor.white
            iconColor = NSColor.white
        } else if itemModel.isWarning {
            fg = UITheme.menuWarningTextColor
            iconColor = UITheme.menuWarningTextColor
        } else {
            if !itemModel.isEnabled {
                fg = UITheme.menuDisabledTextColor
            } else {
                fg = UITheme.menuPrimaryTextColor
            }
            iconColor = itemModel.isEnabled ? UITheme.brandAccent : UITheme.menuDisabledTextColor
        }

        // 左侧图标：子项或状态行只在有勾选 / 符号时绘制，其余保留相同缩进
        let iconRect = NSRect(x: 10, y: (bounds.height - 15) / 2, width: 15, height: 15)
        if itemModel.isSubItem, itemModel.isChecked {
            if let image = Self.tintedSymbol("checkmark", color: activeFill ? .white : UITheme.brandAccent) {
                image.draw(in: iconRect)
            }
        } else if !itemModel.symbol.isEmpty, let image = Self.tintedSymbol(itemModel.symbol, color: iconColor) {
            image.draw(in: iconRect)
        }

        // 右侧元素先算宽度，标题留出右边界（过长时截断尾部，不与快捷键键帽重叠）
        let keyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: fg,
        ]
        var rightLimit = bounds.width - 12
        if let shortcut = itemModel.shortcut {
            let kw = max(28, ceil((shortcut as NSString).size(withAttributes: keyAttrs).width) + 14)
            rightLimit = bounds.width - kw - 16
        } else if itemModel.submenuKey != nil {
            rightLimit = bounds.width - 30
        }

        // 标题
        let font = NSFont.systemFont(ofSize: isStatus ? 12 : 13, weight: isHighlighted ? .medium : .regular)
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let titleSize = (itemModel.title as NSString).size(withAttributes: titleAttrs)
        let maxTitleWidth = max(40, rightLimit - 32)
        if titleSize.width <= maxTitleWidth {
            (itemModel.title as NSString).draw(
                at: CGPoint(x: 32, y: (bounds.height - titleSize.height) / 2),
                withAttributes: titleAttrs
            )
        } else {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            var attrs = titleAttrs
            attrs[.paragraphStyle] = paragraph
            (itemModel.title as NSString).draw(
                with: NSRect(x: 32, y: (bounds.height - titleSize.height) / 2, width: maxTitleWidth, height: titleSize.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attrs
            )
        }

        // 右侧快捷键键帽（选中行上改为纯文字）或子菜单箭头
        if let shortcut = itemModel.shortcut {
            let kw = max(28, ceil((shortcut as NSString).size(withAttributes: keyAttrs).width) + 14)
            let kh: CGFloat = 20
            let kRect = NSRect(x: bounds.width - kw - 10, y: (bounds.height - kh) / 2, width: kw, height: kh)
            if activeFill {
                (shortcut as NSString).draw(
                    at: CGPoint(x: kRect.midX - (shortcut as NSString).size(withAttributes: keyAttrs).width / 2, y: kRect.midY - 7.5),
                    withAttributes: [.font: keyAttrs[.font]!, .foregroundColor: UITheme.menuActiveShortcutColor]
                )
            } else {
                UITheme.keycapFill.setFill()
                NSBezierPath(
                    roundedRect: kRect,
                    xRadius: UITheme.keycapCornerRadius,
                    yRadius: UITheme.keycapCornerRadius
                ).fill()
                UITheme.keycapStroke.setStroke()
                let border = NSBezierPath(
                    roundedRect: kRect.insetBy(dx: 0.5, dy: 0.5),
                    xRadius: UITheme.keycapCornerRadius,
                    yRadius: UITheme.keycapCornerRadius
                )
                border.lineWidth = 1
                border.stroke()
                (shortcut as NSString).draw(
                    at: CGPoint(x: kRect.midX - (shortcut as NSString).size(withAttributes: keyAttrs).width / 2, y: kRect.midY - 7.5),
                    withAttributes: keyAttrs
                )
            }
        } else if itemModel.submenuKey != nil {
            let cx = bounds.width - 18
            let cy = bounds.midY
            let chevron = NSBezierPath()
            if isExpanded {
                chevron.move(to: CGPoint(x: cx - 4, y: cy - 2))
                chevron.line(to: CGPoint(x: cx, y: cy + 2))
                chevron.line(to: CGPoint(x: cx + 4, y: cy - 2))
            } else {
                chevron.move(to: CGPoint(x: cx - 2, y: cy - 4))
                chevron.line(to: CGPoint(x: cx + 2, y: cy))
                chevron.line(to: CGPoint(x: cx - 2, y: cy + 4))
            }
            chevron.lineWidth = 1.4
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            (activeFill ? NSColor.white : UITheme.menuChevronColor).setStroke()
            chevron.stroke()
        }
    }

    static func tintedSymbol(_ name: String, color: NSColor) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
        let size = base.size
        let tinted = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }

    func performClickRow() {
        guard itemModel.isEnabled else { return }
        onClick?(itemModel)
    }

    override func mouseUp(with event: NSEvent) {
        performClickRow()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: itemModel.isEnabled ? .pointingHand : .arrow) }
}

/// 冷石浅色自绘菜单面板：支持分组、键帽快捷键、内联展开子菜单与键盘上下选择。
final class StatusMenuPanelView: NSView {
    static let panelWidth: CGFloat = 320

    var onClose: (() -> Void)?
    var onSizeChange: ((CGSize) -> Void)?

    private let tokens: UITheme.ThemeTokens
    private let sections: [StatusMenuSectionModel]
    private let submenus: [String: [StatusMenuItemModel]]
    private let footerStatusTitle: String
    private let footerStatusOK: Bool
    private let footerStatusAction: (() -> Void)?
    private let warningTitle: String?
    private let warningAction: (() -> Void)?
    private let headerShortcutText: String

    private var expandedKeys: Set<String> = []
    private var rows: [StatusMenuRowView] = []
    private var sectionTitleFrames: [(text: String, frame: CGRect)] = []
    private var cardFrames: [CGRect] = []
    private var separatorYValues: [CGFloat] = []
    private var highlightedIndex = -1

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        theme: InterfaceTheme,
        sections: [StatusMenuSectionModel],
        submenus: [String: [StatusMenuItemModel]],
        footerStatusTitle: String,
        footerStatusOK: Bool,
        footerStatusAction: (() -> Void)?,
        warningTitle: String? = nil,
        warningAction: (() -> Void)? = nil,
        headerShortcutText: String
    ) {
        self.tokens = UITheme.tokens(for: theme)
        self.sections = sections
        self.submenus = submenus
        self.footerStatusTitle = footerStatusTitle
        self.footerStatusOK = footerStatusOK
        self.footerStatusAction = footerStatusAction
        self.warningTitle = warningTitle
        self.warningAction = warningAction
        self.headerShortcutText = headerShortcutText
        super.init(frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 400))
        wantsLayer = true
        layer?.backgroundColor = tokens.menuPanelFill.cgColor
        rebuildRows(notifySize: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func rebuildRows(notifySize: Bool) {
        // 记录鼠标悬停行与键盘高亮行的 id：展开/收起子菜单重建视图后原样恢复，避免高亮闪断像整窗抖了一下
        let hoveredIDs = Set(rows.filter { $0.isHovered }.map { $0.itemModel.id })
        let highlightedID = rows.first(where: { $0.isHighlighted })?.itemModel.id

        for row in rows { row.removeFromSuperview() }
        rows = []
        sectionTitleFrames = []
        cardFrames = []
        separatorYValues = []

        let usesCards = tokens.menuUsesCards
        var y: CGFloat = tokens.menuTopInset
        let pitch: CGFloat = tokens.menuRowPitch

        for (sectionIndex, section) in sections.enumerated() {
            if usesCards {
                let cardStart = y
                sectionTitleFrames.append((section.title, CGRect(
                    x: tokens.menuTitleX,
                    y: cardStart + tokens.menuTitleTopOffset,
                    width: tokens.menuTitleWidth,
                    height: UITheme.menuTitleHeight
                )))
                var rowY = cardStart + tokens.menuFirstRowTopOffset
                for item in section.items {
                    rowY = appendItem(
                        item, atY: rowY, x: tokens.menuRowX,
                        width: Self.panelWidth - tokens.menuRowWidthInset,
                        height: tokens.menuRowHeight, step: pitch
                    )
                }
                let cardBottom = rowY + UITheme.menuCardBottomPadding
                cardFrames.append(CGRect(
                    x: UITheme.menuCardX, y: cardStart,
                    width: Self.panelWidth - UITheme.menuCardWidthInset,
                    height: cardBottom - cardStart
                ))
                y = cardBottom + UITheme.menuCardGap
            } else {
                sectionTitleFrames.append((section.title, CGRect(
                    x: tokens.menuTitleX,
                    y: y + tokens.menuTitleTopOffset,
                    width: tokens.menuTitleWidth,
                    height: UITheme.menuTitleHeight
                )))
                y += tokens.menuFirstRowTopOffset
                for item in section.items {
                    y = appendItem(
                        item, atY: y, x: tokens.menuRowX,
                        width: Self.panelWidth - tokens.menuRowWidthInset,
                        height: tokens.menuRowHeight, step: pitch
                    )
                }
                if sectionIndex < sections.count - 1 {
                    y += UITheme.menuSectionSeparatorTopGap
                    separatorYValues.append(y)
                    y += UITheme.menuSectionSeparatorBottomGap
                }
            }
        }

        // 快捷键注册失败提示（与原生菜单一致放在底栏前，橙色警示，点击打开设置）
        if let warningTitle, !warningTitle.isEmpty {
            let warningItem = StatusMenuItemModel(
                id: "__hotkey_warning__",
                title: warningTitle,
                symbol: "exclamationmark.triangle",
                isWarning: true,
                // 多个热键同时注册失败时标题尾部会截断，悬停显示完整清单
                tooltip: warningTitle,
                onSelect: warningAction
            )
            if usesCards {
                // 方案 C 内容区全部收进白卡容器：告警行单独成卡，不裸落在卡片外的底板上
                let cardStart = y
                let nextRowY = appendItem(
                    warningItem,
                    atY: cardStart + UITheme.menuWarningCardTopOffset,
                    x: tokens.menuRowX,
                    width: Self.panelWidth - tokens.menuRowWidthInset,
                    height: UITheme.menuWarningRowHeight,
                    step: UITheme.menuWarningRowStep
                )
                let cardBottom = nextRowY + UITheme.menuCardBottomPadding
                cardFrames.append(CGRect(
                    x: UITheme.menuCardX,
                    y: cardStart,
                    width: Self.panelWidth - UITheme.menuCardWidthInset,
                    height: cardBottom - cardStart
                ))
                y = cardBottom + UITheme.menuCardGap
            } else {
                separatorYValues.append(y + UITheme.menuWarningSeparatorOffset)
                y += UITheme.menuWarningTopGap
                y = appendItem(
                    warningItem, atY: y, x: tokens.menuRowX,
                    width: Self.panelWidth - tokens.menuRowWidthInset,
                    height: UITheme.menuWarningRowHeight, step: UITheme.menuWarningRowStep
                )
            }
        }

        // 底栏：权限状态 + 退出
        separatorYValues.append(y + 2)
        y += 10
        let statusItem = StatusMenuItemModel(
            id: "__status__",
            title: footerStatusTitle,
            symbol: footerStatusOK ? "checkmark.shield" : "exclamationmark.shield",
            onSelect: footerStatusAction
        )
        let statusRow = StatusMenuRowView(item: statusItem, isStatus: true)
        statusRow.onClick = { [weak self] item in self?.activate(item) }
        statusRow.frame = CGRect(x: 10, y: y, width: Self.panelWidth - 20, height: 27)
        addSubview(statusRow)
        rows.append(statusRow)
        y += 28

        let quitItem = StatusMenuItemModel(
            id: "__quit__",
            title: "退出 MyPaste",
            symbol: "power",
            shortcut: "⌘Q",
            onSelect: { [weak self] in self?.requestQuit() }
        )
        _ = appendItem(quitItem, atY: y, x: 8, width: Self.panelWidth - 16, height: 31, step: 32)
        y += 32 + 8

        for row in rows where hoveredIDs.contains(row.itemModel.id) {
            row.isHovered = true
        }
        frame = NSRect(origin: frame.origin, size: CGSize(width: Self.panelWidth, height: ceil(y)))
        highlightedIndex = -1
        if let highlightedID, let idx = rows.filter({ $0.selectableByKeyboard }).firstIndex(where: { $0.itemModel.id == highlightedID }) {
            highlightedIndex = idx
        }
        refreshHighlights()
        needsDisplay = true
        if notifySize {
            onSizeChange?(frame.size)
        }
    }

    /// 追加一个条目（以及展开时的内联子项），返回下一个条目的起始 y。
    private func appendItem(_ item: StatusMenuItemModel, atY y: CGFloat, x: CGFloat, width: CGFloat, height: CGFloat, step: CGFloat) -> CGFloat {
        let row = StatusMenuRowView(item: item, isStatus: false)
        row.isExpanded = item.submenuKey.map { expandedKeys.contains($0) } ?? false
        row.onClick = { [weak self] item in self?.activate(item) }
        row.frame = CGRect(x: x, y: y, width: width, height: height)
        addSubview(row)
        rows.append(row)

        var nextY = y + step
        if let key = item.submenuKey, expandedKeys.contains(key), let children = submenus[key] {
            for child in children {
                let childView = StatusMenuRowView(item: child, isStatus: false)
                childView.onClick = { [weak self] item in self?.activate(item) }
                childView.frame = CGRect(x: x + 10, y: nextY, width: width - 20, height: 27)
                addSubview(childView)
                rows.append(childView)
                nextY += 29
            }
            nextY += 3
        }
        return nextY
    }

    private func requestQuit() {
        NSApp.terminate(nil)
    }

    private func activate(_ item: StatusMenuItemModel) {
        if let key = item.submenuKey {
            toggleSubmenu(key)
            return
        }
        guard item.isEnabled else { return }
        onClose?()
        item.onSelect?()
    }

    private func toggleSubmenu(_ key: String) {
        if expandedKeys.contains(key) {
            expandedKeys.remove(key)
        } else {
            expandedKeys.insert(key)
        }
        rebuildRows(notifySize: true)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if tokens.menuUsesCards {
            drawStackHeader()
            NSColor.white.setFill()
            UITheme.menuCardStroke.setStroke()
            for rect in cardFrames {
                let path = NSBezierPath(
                    roundedRect: rect,
                    xRadius: UITheme.menuCardCornerRadius,
                    yRadius: UITheme.menuCardCornerRadius
                )
                path.fill()
                path.lineWidth = 1
                path.stroke()
            }
        }

        for (text, rect) in sectionTitleFrames {
            (text as NSString).draw(
                at: CGPoint(x: rect.minX, y: rect.midY - 7),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                    .foregroundColor: UITheme.menuSectionTitleColor,
                ]
            )
        }

        UITheme.menuSeparatorColor.setFill()
        for y in separatorYValues {
            NSRect(x: 14, y: y, width: Self.panelWidth - 28, height: 1).fill()
        }
    }

    private func drawStackHeader() {
        let headerRect = NSRect(x: 0, y: 0, width: bounds.width, height: 56)
        NSGradient(colors: [
            UITheme.menuHeaderGradientStart,
            UITheme.menuHeaderGradientEnd,
        ])?.draw(in: headerRect, angle: -50)

        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: 16, y: 19)
            NSColor.white.set()
            MenuBarIcon.draw(in: context, theme: .stack)
            context.restoreGState()
        }
        ("MyPaste" as NSString).draw(
            at: CGPoint(x: 42, y: 17),
            withAttributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .bold), .foregroundColor: NSColor.white]
        )
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .regular)]
        let textWidth = (headerShortcutText as NSString).size(withAttributes: attrs).width
        (headerShortcutText as NSString).draw(
            at: CGPoint(x: Self.panelWidth - textWidth - 16, y: 21),
            withAttributes: [.font: attrs[.font]!, .foregroundColor: UITheme.menuHeaderShortcutColor]
        )
    }

    // MARK: - 键盘导航

    private func refreshHighlights() {
        let list = rows.filter { $0.selectableByKeyboard }
        for row in rows {
            row.isHighlighted = false
        }
        if highlightedIndex >= 0, highlightedIndex < list.count {
            list[highlightedIndex].isHighlighted = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let list = rows.filter { $0.selectableByKeyboard }
        guard !list.isEmpty else { return }
        switch event.keyCode {
        case 125: // Down
            highlightedIndex = (highlightedIndex + 1) % list.count
            refreshHighlights()
        case 126: // Up
            highlightedIndex = highlightedIndex <= 0 ? list.count - 1 : highlightedIndex - 1
            refreshHighlights()
        case 36: // Return
            guard highlightedIndex >= 0, highlightedIndex < list.count else { return }
            list[highlightedIndex].performClickRow()
        case 53: // Esc
            onClose?()
        case 124: // Right：展开子菜单
            guard highlightedIndex >= 0, highlightedIndex < list.count,
                  let key = list[highlightedIndex].itemModel.submenuKey,
                  !expandedKeys.contains(key) else { return }
            toggleSubmenu(key)
        case 123: // Left：收起子菜单
            guard highlightedIndex >= 0, highlightedIndex < list.count,
                  let key = list[highlightedIndex].itemModel.submenuKey,
                  expandedKeys.contains(key) else { return }
            toggleSubmenu(key)
        default:
            super.keyDown(with: event)
        }
    }

    /// 高亮指定标题的可选行（如第一项「截图」），供离屏快照展示键盘选中态
    func highlightRow(matchingTitle title: String) {
        let list = rows.filter { $0.selectableByKeyboard }
        if let idx = list.firstIndex(where: { $0.itemModel.title == title }) {
            highlightedIndex = idx
            refreshHighlights()
        }
    }
}

/// 自绘菜单 Popover 组装：所有反向引用（popover / panel / contentVC）一律 weak 捕获，杜绝闭包环。
@MainActor
enum StatusMenuPopoverFactory {
    static func makePopover(
        theme: InterfaceTheme,
        sections: [StatusMenuSectionModel],
        submenus: [String: [StatusMenuItemModel]],
        footerStatusTitle: String,
        footerStatusOK: Bool,
        footerStatusAction: (() -> Void)?,
        warningTitle: String? = nil,
        warningAction: (() -> Void)? = nil,
        headerShortcutText: String
    ) -> (popover: NSPopover, panel: StatusMenuPanelView) {
        let panel = StatusMenuPanelView(
            theme: theme,
            sections: sections,
            submenus: submenus,
            footerStatusTitle: footerStatusTitle,
            footerStatusOK: footerStatusOK,
            footerStatusAction: footerStatusAction,
            warningTitle: warningTitle,
            warningAction: warningAction,
            headerShortcutText: headerShortcutText
        )
        let popover = NSPopover()
        popover.appearance = NSAppearance(named: .aqua)
        popover.behavior = .transient
        // 展开子菜单高度变化时不做窗口滑动/缩放动画，避免整个菜单被带着弹动
        popover.animates = false
        let contentVC = NSViewController()
        contentVC.view = panel
        popover.contentViewController = contentVC
        popover.contentSize = panel.frame.size

        panel.onClose = { [weak popover] in
            popover?.close()
        }
        // 尺寸只写一处：popover.contentSize（由系统同步 contentView 尺寸），避免三路写 frame 互相拉扯抖动。
        // 不需要强捕获 panel / contentVC，仅靠闭包参数回传尺寸即可。
        panel.onSizeChange = { [weak popover] size in
            popover?.contentSize = size
        }
        return (popover, panel)
    }
}
