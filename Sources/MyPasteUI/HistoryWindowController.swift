import AppKit
import CoreGraphics
import ImageIO
import MyPasteCore
import UniformTypeIdentifiers

final class HistoryCardView: NSView {
    let entry: HistoryEntry
    /// 卡片在网格中的序号：增量更新时序号会变（前面的记录被删），所以要可写
    var index: Int
    var isSelectedState = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isSelectedState)
        }
    }
    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onContextMenu: ((Int, NSEvent, NSView) -> Void)?
    private var isHovering = false
    private var trackingAreaRef: NSTrackingArea?
    var thumbnail: NSImage? {
        didSet { needsDisplay = true }
    }
    private let dateText: String
    private let detailText: String

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    init(entry: HistoryEntry, index: Int, thumbnail: NSImage?) {
        self.entry = entry
        self.index = index
        self.thumbnail = thumbnail
        self.dateText = Self.dateFormatter.string(from: entry.createdAt)
        if let size = entry.pixelSize {
            self.detailText = "\(Int(size.width)) × \(Int(size.height))"
        } else {
            self.detailText = ByteCountFormatter.string(fromByteCount: entry.fileSize, countStyle: .file)
        }
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityRole(.button)
        setAccessibilityLabel("历史截图 \(dateText)，\(detailText)")
        setAccessibilityHelp("双击或按回车贴图；右键打开操作菜单")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        trackingAreaRef = HoverTracking.install(on: self)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(superview)
        if event.clickCount >= 2 {
            onActivate?(index)
        } else {
            onSelect?(index)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(index, event, self)
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?(index)
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let backgroundRect = bounds.insetBy(dx: 1, dy: 1)
        let background = NSBezierPath(roundedRect: backgroundRect, xRadius: UITheme.historyCardCornerRadius, yRadius: UITheme.historyCardCornerRadius)
        if isSelectedState {
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        } else if isHovering {
            NSColor.controlBackgroundColor.blended(withFraction: 0.06, of: .labelColor)?.setFill()
                ?? NSColor.controlBackgroundColor.setFill()
        } else {
            NSColor.controlBackgroundColor.withAlphaComponent(0.55).setFill()
        }
        background.fill()

        let imageRect = CGRect(x: 7, y: 7, width: bounds.width - 14, height: bounds.height - 48)
        let imagePath = NSBezierPath(roundedRect: imageRect, xRadius: UITheme.historyImageSlotCornerRadius, yRadius: UITheme.historyImageSlotCornerRadius)
        UITheme.historyImageSlotFill.setFill()
        imagePath.fill()
        if let thumbnail {
            NSGraphicsContext.saveGraphicsState()
            imagePath.addClip()
            let fitted = Self.aspectFitRect(imageSize: thumbnail.size, in: imageRect.insetBy(dx: 1, dy: 1))
            thumbnail.draw(
                in: fitted,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high]
            )
            NSGraphicsContext.restoreGraphicsState()
        } else {
            let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            symbol?.isTemplate = true
            NSColor.white.withAlphaComponent(0.2).set()
            let side: CGFloat = 26
            symbol?.draw(
                in: CGRect(x: imageRect.midX - side / 2, y: imageRect.midY - side / 2, width: side, height: side)
            )
        }

        NSColor.separatorColor.withAlphaComponent(0.5).setStroke()
        let imageBorder = NSBezierPath(roundedRect: imageRect, xRadius: UITheme.historyImageSlotCornerRadius, yRadius: UITheme.historyImageSlotCornerRadius)
        imageBorder.lineWidth = 1
        imageBorder.stroke()

        let dateAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ]
        (dateText as NSString).draw(at: CGPoint(x: 8, y: bounds.height - 36), withAttributes: dateAttributes)

        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let detailSize = (detailText as NSString).size(withAttributes: detailAttributes)
        (detailText as NSString).draw(
            at: CGPoint(x: bounds.width - detailSize.width - 8, y: bounds.height - 35),
            withAttributes: detailAttributes
        )

        let border = NSBezierPath(roundedRect: backgroundRect, xRadius: UITheme.historyCardCornerRadius, yRadius: UITheme.historyCardCornerRadius)
        border.lineWidth = isSelectedState ? 2 : 1
        (isSelectedState ? NSColor.controlAccentColor : NSColor.separatorColor.withAlphaComponent(0.55)).setStroke()
        border.stroke()
    }

    private static func aspectFitRect(imageSize: CGSize, in rect: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return rect }
        let scale = min(rect.width / imageSize.width, rect.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}

final class HistoryGridView: NSView {
    // 卡片布局参数的唯一来源，控制器与自身 layout 共用，避免两处硬编码漂移
    static let cardSize = CGSize(width: 210, height: 176)
    static let gap: CGFloat = 14
    static let inset: CGFloat = 18

    var cards: [HistoryCardView] = []
    var onSelect: ((Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onKeyAction: ((HistoryGridKeyAction) -> Void)?
    var onContextMenu: ((Int, NSEvent, NSView) -> Void)?
    private(set) var columnCount = 1

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.group)
        setAccessibilityLabel("历史截图网格")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), (event.charactersIgnoringModifiers ?? "").lowercased() == "c" {
            onKeyAction?(.copy)
            return
        }
        switch Int(event.keyCode) {
        case 123: onKeyAction?(.left)
        case 124: onKeyAction?(.right)
        case 125: onKeyAction?(.down)
        case 126: onKeyAction?(.up)
        case 115: onKeyAction?(.first)
        case 119: onKeyAction?(.last)
        case 36, 76, 49: onKeyAction?(.activate)
        case 51, 117: onKeyAction?(.delete)
        default: super.keyDown(with: event)
        }
    }

    /// 增量更新网格：**复用**已有卡片视图，只新建新增的、移除删除的。
    ///
    /// 之前每次刷新都销毁并新建全部 N 个卡片（每个重建 tracking area、跑 DateFormatter），
    /// 历史窗口开着时每截一张图就会重建 50 个视图。复用后单次刷新的开销与**变化量**成正比。
    func rebuild(entries: [HistoryEntry], thumbnailProvider: (HistoryEntry) -> NSImage?) {
        var existingByID: [String: HistoryCardView] = [:]
        for card in cards {
            existingByID[card.entry.id] = card
        }
        var rebuilt: [HistoryCardView] = []
        rebuilt.reserveCapacity(entries.count)
        for (index, entry) in entries.enumerated() {
            if let reused = existingByID.removeValue(forKey: entry.id) {
                // 复用的卡片：序号可能变了（前面的记录被删），更新即可；缩略图未变化时不触发重绘
                reused.index = index
                if reused.thumbnail == nil, let thumbnail = thumbnailProvider(entry) {
                    reused.thumbnail = thumbnail
                }
                rebuilt.append(reused)
            } else {
                let card = HistoryCardView(entry: entry, index: index, thumbnail: thumbnailProvider(entry))
                card.onSelect = { [weak self] index in self?.onSelect?(index) }
                card.onActivate = { [weak self] index in self?.onActivate?(index) }
                card.onContextMenu = { [weak self] index, event, view in
                    self?.onContextMenu?(index, event, view)
                }
                addSubview(card)
                rebuilt.append(card)
            }
        }
        // 不在新集合里的旧卡片：移出视图树
        for stale in existingByID.values {
            stale.removeFromSuperview()
        }
        cards = rebuilt
        needsLayout = true
    }

    func setSelectedIndex(_ index: Int?) {
        for (cardIndex, card) in cards.enumerated() {
            card.isSelectedState = cardIndex == index
        }
    }

    func layoutCards(width: CGFloat, cardSize: CGSize, gap: CGFloat, inset: CGFloat) -> CGFloat {
        guard !cards.isEmpty else { return 0 }
        let available = max(cardSize.width, width - inset * 2)
        let columns = max(1, Int((available + gap) / (cardSize.width + gap)))
        columnCount = columns
        for (index, card) in cards.enumerated() {
            let column = index % columns
            let row = index / columns
            card.frame = CGRect(
                x: inset + CGFloat(column) * (cardSize.width + gap),
                y: inset + CGFloat(row) * (cardSize.height + gap),
                width: cardSize.width,
                height: cardSize.height
            )
        }
        let rows = (cards.count + columns - 1) / columns
        return inset * 2 + CGFloat(rows) * cardSize.height + CGFloat(max(0, rows - 1)) * gap
    }

    override func layout() {
        super.layout()
        _ = layoutCards(width: bounds.width, cardSize: Self.cardSize, gap: Self.gap, inset: Self.inset)
    }
}

private final class HistoryBrowserRootView: NSView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

private final class HistoryWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }
}

enum HistoryGridKeyAction {
    case left, right, up, down, first, last, activate, copy, delete
}

@MainActor
public final class HistoryWindowController: NSObject, NSWindowDelegate {
    private let store: HistoryStore
    private let pinBoard: PinBoard
    private var window: HistoryWindow?
    private var rootView: HistoryBrowserRootView?
    private var scrollView: NSScrollView?
    private var gridView: HistoryGridView?
    private var emptyLabel: NSTextField?
    private var countLabel: NSTextField?
    private var buttons: [NSButton] = []
    private var entries: [HistoryEntry] = []
    private var allEntries: [HistoryEntry] = []
    private var selectedIndex: Int?
    // 选中项按 id 记录：reload 后 entries 会重排，下标会指向另一张图
    private var selectedEntryID: String?
    private var searchField: NSSearchField?
    private var toolbarSlot: NSView?
    private var toolbarContentHost: NSView?
    private var toolbarPanel: NSView?
    private var toolbarMaterialMounted: Bool?
    private var historySettingsObserver: NSObjectProtocol?
    private var historyAccessibilityObserver: NSObjectProtocol?
    private var historySearchObserver: NSObjectProtocol?
    private var reloadGeneration = 0
    private var thumbnails: [String: NSImage] = [:]
    private var thumbnailOrder: [String] = []
    private var thumbnailLoadGeneration = 0
    private var pendingThumbnails: [HistoryCardView] = []
    private var loadingThumbnailID: String?
    private var historyObserver: NSObjectProtocol?
    private var scrollObserver: NSObjectProtocol?
    private var lastGridWidth: CGFloat = 0
    /// 缩略图按解码字节限额，避免 200 张卡片把缓存和离屏图片一起撑满。
    private let thumbnailCacheByteLimit = 32 * 1024 * 1024
    private var thumbnailCacheBytes = 0
    /// 测试用：后台缩略图解码次数（关窗后不应继续增加）。
    private(set) var testingThumbnailDecodeCount = 0
    /// 测试用：延迟列表扫描，便于关窗后观察晚到结果。
    static var testingReloadDelay: TimeInterval = 0
    /// 测试用：当前列表条数。
    var testingEntryCount: Int { entries.count }
    /// 测试用：缩略图缓存条数。
    var testingThumbnailCount: Int { thumbnails.count }
    /// 删除前的确认入口：返回 true 才真正删除。默认弹确认框，测试可注入结果。
    var confirmDelete: () -> Bool = HistoryWindowController.askDeleteConfirmation

    private var cardSize: CGSize { HistoryGridView.cardSize }
    private var gridGap: CGFloat { HistoryGridView.gap }
    private var gridInset: CGFloat { HistoryGridView.inset }

    public init(store: HistoryStore = .shared, pinBoard: PinBoard) {
        self.store = store
        self.pinBoard = pinBoard
        super.init()
    }

    deinit {
        if let historyObserver {
            NotificationCenter.default.removeObserver(historyObserver)
        }
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
        }
        if let historySettingsObserver {
            NotificationCenter.default.removeObserver(historySettingsObserver)
        }
        if let historyAccessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(historyAccessibilityObserver)
        }
        if let historySearchObserver {
            NotificationCenter.default.removeObserver(historySearchObserver)
        }
    }

    public func showWindow() {
        ensureWindow()
        reload()
        NSApp.activate()
        // 已可见时保留用户摆放的位置，只在重新打开时居中（与设置窗口一致）
        if window?.isVisible != true { window?.center() }
        window?.makeKeyAndOrderFront(nil)
        if let gridView { window?.makeFirstResponder(gridView) }
    }

    func makeSnapshotContentView() -> NSView? {
        ensureWindow()
        reload(synchronously: true)
        if entries.count > 1 {
            select(index: 1)
        }
        lastGridWidth = 0
        layoutSubtreeAndGrid(force: true)
        guard let window, let root = window.contentView else { return nil }
        let dark = NSAppearance(named: .darkAqua)
        window.appearance = dark
        root.appearance = dark
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.105, alpha: 1).cgColor
        root.layoutSubtreeIfNeeded()
        layoutSubtreeAndGrid(force: true)
        return root
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let window = HistoryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "历史记录"
        window.minSize = NSSize(width: 560, height: 380)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()

        let root = HistoryBrowserRootView()
        root.wantsLayer = true
        root.onLayout = { [weak self] in self?.relayoutGrid() }
        window.contentView = root
        rootView = root

        let slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(slot)
        toolbarSlot = slot

        let contentHost = NSView()
        contentHost.translatesAutoresizingMaskIntoConstraints = true
        toolbarContentHost = contentHost

        let toolbar = NSStackView()
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        toolbar.translatesAutoresizingMaskIntoConstraints = false

        let searchField = NSSearchField()
        searchField.placeholderString = "搜索日期、分辨率或文件名"
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true
        searchField.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        searchField.toolTip = "按日期（如 01-02 或 19:30）、分辨率（如 1920）或文件名筛选"
        searchField.setAccessibilityLabel("搜索历史截图")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let preferredSearchWidth = searchField.widthAnchor.constraint(equalToConstant: 180)
        preferredSearchWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            preferredSearchWidth,
            searchField.heightAnchor.constraint(equalToConstant: 24),
        ])
        toolbar.addArrangedSubview(searchField)
        self.searchField = searchField
        historySearchObserver = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification,
            object: searchField,
            queue: .main
        ) { [weak self] _ in
            self?.searchTextChanged()
        }

        let copyButton = makeButton(title: "复制", symbol: "doc.on.doc", action: #selector(copySelected))
        let pinButton = makeButton(title: "贴图", symbol: "pin", action: #selector(pinSelected))
        let saveButton = makeButton(title: "保存…", symbol: "square.and.arrow.down", action: #selector(saveSelected))
        let finderButton = makeButton(title: "Finder", symbol: "folder", action: #selector(revealSelected))
        let deleteButton = makeButton(title: "删除", symbol: "trash", action: #selector(deleteSelected))
        buttons = [copyButton, pinButton, saveButton, finderButton, deleteButton]
        for button in buttons {
            toolbar.addArrangedSubview(button)
        }

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toolbar.addArrangedSubview(spacer)

        let countLabel = NSTextField(labelWithString: "")
        countLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        self.countLabel = countLabel
        toolbar.addArrangedSubview(countLabel)

        let clearButton = makeButton(title: "清空", symbol: "trash.slash", action: #selector(clearHistory))
        clearButton.setAccessibilityLabel("清空全部历史记录")
        toolbar.addArrangedSubview(clearButton)

        contentHost.addSubview(toolbar)
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor, constant: 8),
            toolbar.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor, constant: -8),
            toolbar.topAnchor.constraint(equalTo: contentHost.topAnchor, constant: 8),
            toolbar.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor, constant: -8),
        ])
        mountToolbarContent(useMaterial: Material.usesGlass)

        historySettingsObserver = NotificationCenter.default.addObserver(
            forName: .myPasteSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHistoryToolbarMaterial()
        }
        historyAccessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshHistoryToolbarMaterial()
        }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)
        scrollView = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshVisibleThumbnails()
            }
        }

        let grid = HistoryGridView()
        grid.onSelect = { [weak self] index in self?.select(index: index) }
        grid.onActivate = { [weak self] index in
            self?.select(index: index)
            self?.pinSelected()
        }
        grid.onKeyAction = { [weak self] action in
            self?.handleGridKeyAction(action)
        }
        grid.onContextMenu = { [weak self] index, event, view in
            self?.showContextMenu(index: index, event: event, in: view)
        }
        gridView = grid
        scroll.documentView = grid

        let empty = NSTextField(labelWithString: Self.emptyStateMessage())
        empty.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        empty.textColor = .tertiaryLabelColor
        empty.alignment = .center
        empty.maximumNumberOfLines = 2
        empty.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(empty)
        emptyLabel = empty

        NSLayoutConstraint.activate([
            slot.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            slot.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            slot.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            slot.heightAnchor.constraint(equalToConstant: 42),

            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: slot.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])

        self.window = window
        if historyObserver == nil {
            historyObserver = NotificationCenter.default.addObserver(
                forName: .myPasteHistoryDidChange,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.window?.isVisible == true else { return }
                    self.reload()
                }
            }
        }
    }

    private func makeButton(title: String, symbol: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.imageScaling = .scaleProportionallyDown
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        button.setAccessibilityLabel(title)
        return button
    }

    private func reload(synchronously: Bool = false) {
        if synchronously {
            // 使在途异步结果失效，避免旧扫描覆盖本次同步结果
            reloadGeneration += 1
            apply(entries: store.entries(), loadThumbnailsSynchronously: true)
            return
        }
        // 目录扫描与图片头解析都在后台，避免主线程同步等待历史写盘队列
        let store = self.store
        reloadGeneration += 1
        let generation = reloadGeneration
        let delay = Self.testingReloadDelay
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let entries = store.entries()
            DispatchQueue.main.async {
                guard let self, self.reloadGeneration == generation, self.window != nil else { return }
                self.apply(entries: entries, loadThumbnailsSynchronously: false)
            }
        }
    }

    private func cancelThumbnailLoads() {
        thumbnailLoadGeneration += 1
        pendingThumbnails.removeAll()
        loadingThumbnailID = nil
    }

    private func mountToolbarContent(useMaterial: Bool) {
        guard let slot = toolbarSlot, let host = toolbarContentHost else { return }
        toolbarPanel?.removeFromSuperview()
        // VibrantLight 材质会把 secondaryLabelColor 解析得更浅（实测 11.5pt 计数仅 4.39:1），开材质时改用 0.82 labelColor
        countLabel?.textColor = useMaterial ? NSColor.labelColor.withAlphaComponent(0.82) : NSColor.secondaryLabelColor
        let panel = Material.panel(
            content: host,
            cornerRadius: UITheme.historyToolbarCornerRadius,
            usesMaterial: useMaterial,
            material: .popover,
            blendingMode: .withinWindow,
            appearanceName: nil,
            drawsShadow: false
        )
        panel.translatesAutoresizingMaskIntoConstraints = true
        panel.frame = slot.bounds
        panel.autoresizingMask = [.width, .height]
        toolbarPanel = panel
        toolbarMaterialMounted = useMaterial
        slot.addSubview(panel)
    }

    private func refreshHistoryToolbarMaterial() {
        let useMaterial = Material.usesGlass
        if toolbarMaterialMounted != useMaterial {
            mountToolbarContent(useMaterial: useMaterial)
        }
    }

    private func apply(entries newEntries: [HistoryEntry], loadThumbnailsSynchronously: Bool) {
        allEntries = newEntries
        cancelThumbnailLoads()
        applyFilter(loadThumbnailsSynchronously: loadThumbnailsSynchronously, announceResult: false)
    }

    private func applyFilter(loadThumbnailsSynchronously: Bool = false, announceResult: Bool = false) {
        let query = searchField?.stringValue ?? ""
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = HistoryFilter.filtered(allEntries, query: query)
        self.entries = entries

        if let selectedEntryID {
            selectedIndex = entries.firstIndex { $0.id == selectedEntryID }
            if selectedIndex == nil { self.selectedEntryID = nil }
        } else {
            selectedIndex = nil
        }
        gridView?.rebuild(entries: entries) { [weak self] entry in
            loadThumbnailsSynchronously ? self?.cachedThumbnail(for: entry) : nil
        }
        gridView?.setSelectedIndex(selectedIndex)

        if let emptyLabel {
            if allEntries.isEmpty {
                emptyLabel.stringValue = Self.emptyStateMessage()
                emptyLabel.textColor = .tertiaryLabelColor
                emptyLabel.isHidden = false
            } else if entries.isEmpty {
                emptyLabel.stringValue = "没有匹配「\(trimmedQuery)」的历史截图\n换个关键词或清空搜索框"
                emptyLabel.textColor = .secondaryLabelColor
                emptyLabel.isHidden = false
            } else {
                emptyLabel.isHidden = true
            }
        }
        if let countLabel {
            if trimmedQuery.isEmpty {
                countLabel.stringValue = allEntries.isEmpty ? "" : "共 \(allEntries.count) 张 · 上限 \(AppSettings.shared.historyLimit) 张"
            } else {
                countLabel.stringValue = "筛选 \(entries.count) / 共 \(allEntries.count) 张"
            }
            countLabel.setAccessibilityLabel(countLabel.stringValue)
            if announceResult {
                let message = trimmedQuery.isEmpty ? "显示全部 \(allEntries.count) 张历史截图" : "找到 \(entries.count) 张匹配的历史截图"
                let info: [NSAccessibility.NotificationUserInfoKey: Any] = [
                    .announcement: message,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue as NSNumber,
                ]
                NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: info)
            }
        }
        refreshButtons()
        layoutSubtreeAndGrid(force: true)
        if loadThumbnailsSynchronously {
            for (index, entry) in entries.enumerated() where thumbnails[entry.id] == nil {
                if let image = Self.loadThumbnailImage(entry) {
                    storeThumbnail(image, for: entry.id)
                    if let cards = gridView?.cards, cards.indices.contains(index) {
                        cards[index].thumbnail = image
                    }
                }
            }
        } else {
            refreshVisibleThumbnails()
        }
    }

    private func searchTextChanged() {
        applyFilter(loadThumbnailsSynchronously: false, announceResult: true)
    }

    private func handleGridKeyAction(_ action: HistoryGridKeyAction) {
        switch action {
        case .activate:
            pinSelected()
        case .copy:
            copySelected()
        case .delete:
            deleteSelected()
        case .left, .right, .up, .down, .first, .last:
            guard !entries.isEmpty else { return }
            let columns = max(1, gridView?.columnCount ?? 1)
            let current = selectedIndex ?? -1
            let target: Int
            switch action {
            case .left: target = current < 0 ? 0 : max(0, current - 1)
            case .right: target = current < 0 ? 0 : min(entries.count - 1, current + 1)
            case .up: target = current < 0 ? 0 : max(0, current - columns)
            case .down: target = current < 0 ? 0 : min(entries.count - 1, current + columns)
            case .first: target = 0
            case .last: target = entries.count - 1
            default: return
            }
            select(index: target)
            if let cards = gridView?.cards, cards.indices.contains(target) {
                let card = cards[target]
                card.scrollToVisible(card.bounds)
            }
        }
    }

    private func showContextMenu(index: Int, event: NSEvent, in view: NSView) {
        select(index: index)
        guard selectedEntry != nil else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func addItem(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = []) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = modifiers
            item.isEnabled = true
            menu.addItem(item)
        }
        addItem("复制", #selector(copySelected), key: "c", modifiers: [.command])
        addItem("贴图", #selector(pinSelected))
        addItem("保存…", #selector(saveSelected))
        addItem("在 Finder 中显示", #selector(revealSelected))
        menu.addItem(.separator())
        addItem("删除", #selector(deleteSelected))
        let local = view.convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: local, in: view)
    }

    private static func emptyStateMessage() -> String {
        "还没有截图历史\n按 \(AppSettings.shared.captureShortcut.displayString) 截图，结果会自动保存在这里"
    }

    private func cachedThumbnail(for entry: HistoryEntry) -> NSImage? {
        guard let image = thumbnails[entry.id] else { return nil }
        if thumbnailOrder.last != entry.id {
            thumbnailOrder.removeAll { $0 == entry.id }
            thumbnailOrder.append(entry.id)
        }
        return image
    }

    private func storeThumbnail(_ image: NSImage, for id: String) {
        if let previous = thumbnails[id] {
            thumbnailCacheBytes = max(0, thumbnailCacheBytes - Self.decodedByteCount(previous))
        }
        thumbnails[id] = image
        thumbnailCacheBytes += Self.decodedByteCount(image)
        if thumbnailOrder.last != id {
            thumbnailOrder.removeAll { $0 == id }
            thumbnailOrder.append(id)
        }
        while thumbnailCacheBytes > thumbnailCacheByteLimit, let oldest = thumbnailOrder.first {
            thumbnailOrder.removeFirst()
            if let removed = thumbnails.removeValue(forKey: oldest) {
                thumbnailCacheBytes = max(0, thumbnailCacheBytes - Self.decodedByteCount(removed))
            }
        }
    }

    private static func decodedByteCount(_ image: NSImage) -> Int {
        var rect = CGRect(origin: .zero, size: image.size)
        if let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            return cgImage.bytesPerRow * cgImage.height
        }
        return Int(image.size.width * image.size.height * 4)
    }

    /// 首屏加前后各一屏：只给可见范围解码，离屏卡片释放图片，缓存仍按字节限额保留。
    private func refreshVisibleThumbnails() {
        guard window != nil, let gridView, let scrollView else { return }
        let visible = scrollView.contentView.bounds
        let prefetch = visible.insetBy(dx: 0, dy: -visible.height)
        var visibleCards: [HistoryCardView] = []
        pendingThumbnails.removeAll(keepingCapacity: true)
        for card in gridView.cards {
            if card.frame.intersects(prefetch) {
                guard card.thumbnail == nil, card.entry.id != loadingThumbnailID else { continue }
                if let cached = cachedThumbnail(for: card.entry) {
                    card.thumbnail = cached
                } else if card.frame.intersects(visible) {
                    visibleCards.append(card)
                } else {
                    pendingThumbnails.append(card)
                }
            } else if card.thumbnail != nil {
                card.thumbnail = nil
            }
        }
        pendingThumbnails.append(contentsOf: visibleCards.reversed())
        loadNextThumbnail()
    }

    /// 滚动时只替换等待列表。在途任务返回后按最新视口决定是否挂图，再派发下一张。
    private func loadNextThumbnail() {
        guard loadingThumbnailID == nil, let card = pendingThumbnails.popLast() else { return }
        let generation = thumbnailLoadGeneration
        let entry = card.entry
        loadingThumbnailID = entry.id
        testingThumbnailDecodeCount += 1
        DispatchQueue.global(qos: .utility).async { [weak self, weak card] in
            let image = Self.loadThumbnailImage(entry)
            DispatchQueue.main.async {
                guard let self, self.thumbnailLoadGeneration == generation,
                      let visible = self.scrollView?.contentView.bounds else { return }
                self.loadingThumbnailID = nil
                if let image {
                    self.storeThumbnail(image, for: entry.id)
                    if let card, card.frame.intersects(visible.insetBy(dx: 0, dy: -visible.height)) {
                        card.thumbnail = image
                    }
                }
                self.loadNextThumbnail()
            }
        }
    }

    private nonisolated static func loadThumbnailImage(_ entry: HistoryEntry) -> NSImage? {
        let candidates = [entry.thumbnailURL, entry.url]
        for url in candidates {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(HistoryStore.thumbnailMaxPixel),
                kCGImageSourceCreateThumbnailWithTransform: true,
                // 在后台立即完成解码，避免把 JPEG/PNG 解码推迟到主线程首次 draw
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
            }
        }
        return nil
    }

    func select(index: Int) {
        selectedIndex = index
        selectedEntryID = entries.indices.contains(index) ? entries[index].id : nil
        gridView?.setSelectedIndex(index)
        refreshButtons()
    }

    private var selectedEntry: HistoryEntry? {
        guard let selectedIndex, entries.indices.contains(selectedIndex) else { return nil }
        return entries[selectedIndex]
    }

    private func refreshButtons() {
        let enabled = selectedEntry != nil
        for button in buttons {
            button.isEnabled = enabled
        }
    }

    @objc private func copySelected() {
        guard let entry = selectedEntry else { return }
        let token = ExportGeneration.shared.claim()
        let url = entry.url
        DispatchQueue.global(qos: .userInitiated).async {
            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
            DispatchQueue.main.async {
                guard ExportGeneration.shared.isCurrent(token) else { return }
                guard let data, !data.isEmpty else {
                    AppNotice.show(
                        title: "复制失败",
                        detail: "历史原图已缺失或无法读取。",
                        duration: 2.5,
                        dedupe: false
                    )
                    return
                }
                // 历史库始终存 PNG：复制时持有这份字节，随后删除原文件也不影响粘贴。
                guard PasteboardWriter.writePNGData(data) else {
                    AppNotice.show(
                        title: "复制失败",
                        detail: "历史原图无法解码。",
                        duration: 2.5,
                        dedupe: false
                    )
                    return
                }
                if AppSettings.shared.playSound {
                    NSSound(named: "Tink")?.play()
                }
            }
        }
    }

    @objc private func pinSelected() {
        guard let entry = selectedEntry else { return }
        ConfirmedWriteTracker.shared.begin()
        loadImage(entry) { image in
            defer { ConfirmedWriteTracker.shared.end(failed: image == nil) }
            guard let image else {
                AppNotice.show(title: "贴图失败", detail: "历史原图已缺失或无法读取。", duration: 2.5, dedupe: false)
                return
            }
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(mouse) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            else { return }
            self.pinBoard.present(
                image: image,
                at: nil,
                screen: screen,
                scale: max(1, screen.backingScaleFactor),
                originalFileURL: entry.url
            )
        }
    }

    @objc private func saveSelected() {
        guard let entry = selectedEntry, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = entry.url.lastPathComponent
        panel.canCreateDirectories = true
        let directory = AppSettings.shared.saveDirectory
        // 仅作为面板起点，与截图/贴图保存面板一致；创建失败不阻断打开面板，
        // 真正写盘时 ImageExporter.write 会严格建目录并检查权限
        try? SecureFileWriter.ensureDirectory(at: directory)
        panel.directoryURL = directory
        // panel 必须被闭包强持有：sheet 结束后 AppKit 可能释放面板，weak 会让保存静默丢失
        panel.beginSheetModal(for: window) { [weak window] response in
            guard response == .OK, let url = panel.url else { return }
            guard let window else {
                AppNotice.show(title: "保存未完成", detail: "窗口已关闭，请重试。", duration: 2.5, dedupe: false)
                return
            }
            // 解码与编码都在后台执行，避免大图阻塞主线程
            ConfirmedWriteTracker.shared.begin()
            DispatchQueue.global(qos: .userInitiated).async {
                var failure: Error?
                do {
                    guard let image = Self.decodeImage(at: entry.url) else {
                        throw ImageExporter.ExportError.decodeFailed
                    }
                    try ImageExporter.write(image, to: url, jpegQuality: AppSettings.shared.jpegQuality)
                } catch {
                    failure = error
                }
                DispatchQueue.main.async {
                    ConfirmedWriteTracker.shared.end(failed: failure != nil)
                    guard let failure else { return }
                    Self.presentSaveError(failure, window: window)
                }
            }
        }
    }

    @objc private func revealSelected() {
        guard let entry = selectedEntry else { return }
        NSWorkspace.shared.activateFileViewerSelecting([entry.url])
    }

    @objc func deleteSelected() {
        guard let entry = selectedEntry else { return }
        // 确认不通过就什么都不删：选中项、列表、磁盘文件都保持原样
        guard confirmDelete() else { return }
        let fallbackID: String?
        if let idx = selectedIndex, entries.count > 1 {
            fallbackID = entries.indices.contains(idx + 1) ? entries[idx + 1].id : entries[idx - 1].id
        } else {
            fallbackID = nil
        }
        selectedEntryID = fallbackID
        if let fallbackID, let nextIndex = entries.firstIndex(where: { $0.id == fallbackID }) {
            selectedIndex = nextIndex
        } else {
            selectedIndex = nil
        }
        gridView?.setSelectedIndex(selectedIndex)
        refreshButtons()
        if let gridView { window?.makeFirstResponder(gridView) }
        // 删除在 store 队列异步执行，完成后由 didChange 通知触发 reload
        store.delete(entry, onError: { [weak self] error in self?.presentHistoryError(error) })
    }

    /// 默认删除确认
    private static func askDeleteConfirmation() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "删除这条历史记录？"
        alert.informativeText = "截图文件会从历史目录中彻底移除，无法恢复。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func clearHistory() {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "清空所有历史记录？"
        alert.informativeText = "此操作会删除历史目录中的所有截图，且无法撤销。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.selectedIndex = nil
            self?.selectedEntryID = nil
            self?.thumbnails.removeAll()
            self?.thumbnailOrder.removeAll()
            self?.thumbnailCacheBytes = 0
            self?.store.clear(onError: { [weak self] error in self?.presentHistoryError(error) })
        }
    }

    private func presentHistoryError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "历史记录操作失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // 写盘期间窗口可能已被关闭：挂不可见窗口的 sheet 等于静默失败，退回独立弹窗
    private static func presentSaveError(_ error: Error, window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "保存失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        if let window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            NSApp.activate()
            alert.runModal()
        }
    }

    /// 后台解码全尺寸原图，完成后回主线程（大图解码不应阻塞主线程）
    private func loadImage(_ entry: HistoryEntry, completion: @escaping (CGImage?) -> Void) {
        let url = entry.url
        DispatchQueue.global(qos: .userInitiated).async {
            let image = Self.decodeImage(at: url)
            DispatchQueue.main.async { completion(image) }
        }
    }

    // ImageIO 解码线程安全，标 nonisolated 便于后台队列直接调用
    private nonisolated static func decodeImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func layoutSubtreeAndGrid(force: Bool = false) {
        guard let rootView, let scrollView, let gridView else { return }
        rootView.layoutSubtreeIfNeeded()
        let width = scrollView.contentSize.width
        guard width > 0 else { return }
        if !force, abs(width - lastGridWidth) < 0.5 { return }
        lastGridWidth = width
        let height = gridView.layoutCards(width: width, cardSize: cardSize, gap: gridGap, inset: gridInset)
        gridView.frame = CGRect(
            x: 0,
            y: 0,
            width: width,
            height: max(height, scrollView.contentSize.height)
        )
        gridView.setSelectedIndex(selectedIndex)
        scrollView.documentView = gridView
    }

    private func relayoutGrid() {
        guard let scrollView, let gridView else { return }
        let width = scrollView.contentSize.width
        guard width > 0 else { return }
        if abs(width - lastGridWidth) < 0.5 { return }
        lastGridWidth = width
        let height = gridView.layoutCards(width: width, cardSize: cardSize, gap: gridGap, inset: gridInset)
        gridView.frame = CGRect(
            x: 0,
            y: 0,
            width: width,
            height: max(height, scrollView.contentSize.height)
        )
    }

    public func windowDidResize(_ notification: Notification) {
        layoutSubtreeAndGrid(force: true)
        refreshVisibleThumbnails()
    }

    public func windowWillClose(_ notification: Notification) {
        entries.removeAll()
        allEntries.removeAll()
        thumbnails.removeAll()
        thumbnailOrder.removeAll()
        thumbnailCacheBytes = 0
        reloadGeneration += 1
        cancelThumbnailLoads()
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        if let grid = gridView {
            grid.cards.forEach { $0.removeFromSuperview() }
            grid.cards.removeAll()
        }
        gridView = nil
        scrollView = nil
        rootView = nil
        emptyLabel = nil
        countLabel = nil
        searchField = nil
        if let historySearchObserver {
            NotificationCenter.default.removeObserver(historySearchObserver)
            self.historySearchObserver = nil
        }
        toolbarPanel = nil
        toolbarSlot = nil
        toolbarContentHost = nil
        buttons.removeAll()
        selectedIndex = nil
        selectedEntryID = nil
        lastGridWidth = 0
        // 同步置空，避免关闭后立即重开时复用已清空的旧窗口
        window = nil
    }
}
